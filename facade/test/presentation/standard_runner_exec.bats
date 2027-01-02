#!/usr/bin/env bats
# shellcheck disable=SC2016,SC2030,SC2031  # 実装スクリプトの本文は展開させずに渡す。EXTRA_ENV / RAPID_MODE はテストごとの設定
# UC 5ebe8db7 × tier-facade: 標準の slot runner(runners/standard-runner.sh)の実行フェーズの単体テスト(入口から見える振る舞い)。
# 仕様: UC「実装スクリプトを実行して Runner Result を出力する」tier-facade.md「コマンド契約」「出力契約」「UC ロジック」「設定契約」/
#       spec.md「計算ルール一覧」(SSH コマンド・started_at・runner 終了コード)「分岐条件一覧」(Runner Result 完備条件・成果物公開判定・
#       引数連結規則・リランの実行設定復元・速報クロスチェック有効判定)。
# 判定するのは、runner を runner IF の引数で起動したときに外から見える結果だけ(成果物ファイル・実行ログ・終了コード・ssh / psql の呼び出し)。
# 共通ライブラリ lib/runner-result.sh の関数の呼び方は契約に無い(cli-command-contract.yaml standard_runner.custom_runner の
# 「まだ定めていない」)ため、ここでは関数を直接呼ばない(層ごとの単体テストは S4 の TDD で足す)。
# SSH 実行は実ホストへ接続しない: PATH の先頭に置いた ssh のスタブ(起動引数を記録する)で確かめる(tier-facade.md の tier BDD と同じ方法)。
# 管理 DB への書き込み(slot_executions / parallel_runs)は tier BDD が一時 PostgreSQL で確かめる。ここでは DB を使わない経路だけを扱う。
# role ディレクトリは facade が作るもの(runner を直接起動するこのテストでは、起動前に用意する)。
# 時間を確かめるテスト、大きな入力を作るテストは書かない。リポジトリの中にファイルを書かない(書くのは BATS_TEST_TMPDIR だけ)。

bats_require_minimum_version 1.5.0

RUN_ID="20260830T113000-JOB001-3f9a1c2e"
RESTORE_RUN_ID="20260830T150000-JOB001-9b8c7d6e"
HEADER_LOCAL_5="job_id,work_dir,script,fixed_params,hang_detect_limit_minutes"
HEADER_7="job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes"
# tier-facade.md「ティア完了条件」の SSH 実行の行
ROW_SSH_7="JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60"
# fixed_params=["p2 p3"] のセル(カンマは無いが、二重引用符を含むため囲んで二重化する)
CELL_FIXED_P2_P3='"[""p2 p3""]"'

setup() {
	HOME_DIR="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
	RUNNER="$HOME_DIR/runners/standard-runner.sh"
	CONFIG_DIR="$BATS_TEST_TMPDIR/config"
	ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts"
	LOG_DIR="$BATS_TEST_TMPDIR/logs"
	RUNNER_LOG="$LOG_DIR/standard-runner.sh.log"
	WORK_DIR="$BATS_TEST_TMPDIR/work"
	IMPL="$BATS_TEST_TMPDIR/impl/job001.sh"
	IMPL_MARK="$BATS_TEST_TMPDIR/impl/executed"
	FAKE_BIN="$BATS_TEST_TMPDIR/bin"
	SSH_RECORD="$BATS_TEST_TMPDIR/ssh-calls"
	PSQL_RECORD="$BATS_TEST_TMPDIR/psql-calls"
	mkdir -p "$CONFIG_DIR" "$ARTIFACT_ROOT" "$LOG_DIR" "$WORK_DIR" "$(dirname "$IMPL")" "$FAKE_BIN"
	RUNNER_PATH="$FAKE_BIN:$PATH"
	RAPID_MODE=off
	EXTRA_ENV=()
}

# 実装スクリプト(job001.sh)を置く。実行されたことの印を書いてから、引数の本文を実行する
write_impl() {
	{
		printf '%s\n' '#!/usr/bin/env bash'
		printf ': >%q\n' "$IMPL_MARK"
		printf '%s\n' "$@"
	} >"$IMPL"
	chmod +x "$IMPL"
}

# PATH の先頭に置く ssh のスタブ。呼び出しごとに「call」の行と起動引数(1 行 1 引数)を記録し、引数の本文を実行する
write_ssh_stub() {
	{
		printf '%s\n' '#!/usr/bin/env bash'
		printf '{ echo call; printf "arg=%%s\\n" "$@"; } >>%q\n' "$SSH_RECORD"
		printf '%s\n' "$@"
	} >"$FAKE_BIN/ssh"
	chmod +x "$FAKE_BIN/ssh"
}

# 記録の置き場を確かめる接続に「残せる」と答え、片づけには何もせず成功する(スタブの本文)
ANSWER_RECORD='case "${*: -1}" in *relay-gate-record=*) echo relay-gate-record=yes; exit 0 ;; *"rm -f"*) exit 0 ;; esac'

# 接続先のシェルの代わりに、最後の引数を sh で実行するスタブ。引数の本文はその前に行う($cmd = 最後の引数)
write_remote_stub() {
	REMOTE_HOME="$BATS_TEST_TMPDIR/remote-home"
	mkdir -p "$REMOTE_HOME"
	write_ssh_stub 'cmd="${*: -1}"' "$@" "HOME='$REMOTE_HOME' exec sh -c \"\$cmd\""
}

# 記録した ssh の用事の並び
ssh_purposes() {
	awk '
		/^call$/ { if (seen) print purpose; seen = 1; purpose = "launch" }
		/relay-gate-record=/ { purpose = "prepare" }
		/relay-gate-stop=/ { purpose = "stop" }
		/rm -f "\$d\/pid"/ { purpose = "cleanup" }
		END { print purpose }
	' "$SSH_RECORD" | tr '\n' ' ' | sed 's/ $//'
}

# PATH の先頭に置く RDB クライアント CLI(psql)のスタブ。呼び出しを記録して失敗する
write_psql_stub() {
	{
		printf '%s\n' '#!/usr/bin/env bash'
		printf 'echo call >>%q\n' "$PSQL_RECORD"
		printf '%s\n' 'exit 2'
	} >"$FAKE_BIN/psql"
	chmod +x "$FAKE_BIN/psql"
}

write_job_map() {
	local file="$1"
	shift
	printf '%s\n' "$@" >"$file"
}

# ローカル実行の行(host / user の列が無い)で、実装スクリプトを指すジョブマップを置く。第 2 引数は fixed_params のセル
write_local_job_map() {
	local role="$1" fixed="${2:-[]}"
	write_job_map "$CONFIG_DIR/$role-job-map.csv" "$HEADER_LOCAL_5" "JOB001,$WORK_DIR,$IMPL,$fixed,0"
}

# facade が runner へ渡す環境変数で、role の runner を runner IF の引数で起動する(テストのプロセスの環境は引き継がない)。
# 速報クロスチェックモードは RAPID_MODE、足す環境変数は EXTRA_ENV。role ディレクトリは facade の代わりに用意する
run_slot_runner() {
	local run_id="$1" role="$2"
	shift 2
	mkdir -p "$ARTIFACT_ROOT/facade/$run_id/$role"
	local -a env_args=(
		PATH="$RUNNER_PATH"
		RELAY_GATE_CONFIG_DIR="$CONFIG_DIR"
		RELAY_GATE_ARTIFACT_ROOT="$ARTIFACT_ROOT"
		RELAY_GATE_LOG_DIR="$LOG_DIR"
		RAPID_CROSSCHECK_MODE="$RAPID_MODE"
	)
	run --separate-stderr env -i "${env_args[@]}" ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$RUNNER" --run-id "$run_id" --role "$role" "$@"
}

# 通常起動(自 slot の *_IMPL を渡す)
run_normal() {
	local role="$1"
	shift
	case "$role" in
	blue) EXTRA_ENV+=(BLUE_IMPL=v1) ;;
	green) EXTRA_ENV+=(GREEN_IMPL=v2) ;;
	esac
	run_slot_runner "$RUN_ID" "$role" --job-id JOB001 "$@"
}

role_dir() {
	printf '%s' "$ARTIFACT_ROOT/facade/${2:-$RUN_ID}/$1"
}

# 実行フェーズがまだ無い標準の slot runner は、解決と保存に成功しても(復元起動では何も読まずに)Runner Result を公開せずに終わる。
# その状態を「未実装」として明示する
require_exec_phase() {
	local dir="$1"
	if [ ! -e "$dir/exitcode.txt" ]; then
		echo "not implemented: $RUNNER ends with exit code $status without the execution phase (no exitcode.txt published in $dir)"
		return 1
	fi
}

# ファイルが「値 + 改行 1 つ」の 1 行だけであること
assert_single_line() {
	local file="$1" expected="$2"
	[ "$(cat "$file")" = "$expected" ]
	[ "$(wc -l <"$file" | tr -d ' ')" = "1" ]
}

assert_no_tmp() {
	local dir="$1"
	[ -z "$(find "$dir" -name '*.tmp')" ]
}

# 復元起動で読む execution-spec.json を置く(run 単位キーと slots.green。host / user は JSON の字面で渡す)。
# 第 1 引数 = host、第 2 引数 = user(null または "..." の字面)、第 3 引数 = run 単位の params の字面
write_restored_spec() {
	local host="$1" user="$2" params="$3"
	RESTORED_SPEC="$ARTIFACT_ROOT/facade/$RESTORE_RUN_ID/execution-spec.json"
	mkdir -p "$(dirname "$RESTORED_SPEC")"
	cat >"$RESTORED_SPEC" <<EOF
{
  "schema_version": "1",
  "run_id": "$RESTORE_RUN_ID",
  "parent_run_id": "$RUN_ID",
  "restored_at": "2026-08-30T15:00:00Z",
  "job_id": "JOB001",
  "params": $params,
  "rapid_crosscheck_mode": "off",
  "slots": {
    "green": {
      "mode": "background",
      "host": $host,
      "user": $user,
      "script": "$IMPL",
      "work_dir": "$WORK_DIR",
      "fixed_params": [],
      "hang_detect_limit_minutes": 60,
      "credential_ref": null,
      "map_version": null,
      "impl_version": "v2",
      "finalized_at": "2026-08-30T11:30:00Z"
    }
  }
}
EOF
}

# ---- ローカル実行 ----

@test "実行フェーズ_ローカル実行の実装が終了コード0で終わった場合_started-at_txtと3ファイルを揃え一時ファイルを残さず終了コード0であること" {
	# Arrange
	write_impl 'echo done' 'echo warned >&2' 'exit 0'
	write_local_job_map blue

	# Act
	run_normal blue --mode foreground

	# Assert(runner はプロセスの stdout / stderr に出さない。実装の出力は成果物へ)
	local dir
	dir="$(role_dir blue)"
	require_exec_phase "$dir"
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	[ -z "$stderr" ]
	[ "$(cat "$dir/stdout.log")" = "done" ]
	[ "$(cat "$dir/stderr.log")" = "warned" ]
	assert_single_line "$dir/exitcode.txt" 0
	grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$dir/started-at.txt"
	assert_no_tmp "$dir"
}

@test "実行フェーズ_実装が終了コード4で終わった場合_exitcode_txtが4でrunnerの終了コードも4であること" {
	# Arrange
	write_impl 'echo partial' 'exit 4'
	write_local_job_map green

	# Act
	run_normal green --mode background

	# Assert
	local dir
	dir="$(role_dir green)"
	require_exec_phase "$dir"
	[ "$status" -eq 4 ]
	assert_single_line "$dir/exitcode.txt" 4
	[ "$(cat "$dir/stdout.log")" = "partial" ]
	[ -f "$dir/stderr.log" ]
	assert_no_tmp "$dir"
}

@test "実行フェーズ_RELAY_GATE_NOWが設定されている場合_started-at_txtはそのUTCの値の1行であること" {
	# Arrange(ローカルへ変換しない。TZ が UTC でなくても Z 付きの値のまま)
	write_impl 'exit 0'
	write_local_job_map green
	EXTRA_ENV+=(RELAY_GATE_NOW=2026-08-30T11:30:05Z TZ=Asia/Tokyo)

	# Act
	run_normal green --mode background

	# Assert
	local dir
	dir="$(role_dir green)"
	require_exec_phase "$dir"
	assert_single_line "$dir/started-at.txt" 2026-08-30T11:30:05Z
}

@test "実行フェーズ_ローカル実行の場合_sshを呼ばず作業ディレクトリで実装を起動し標準入力を閉じること" {
	# Arrange(実装は作業ディレクトリと、標準入力から 1 行読めたかを出す。runner の標準入力には文字を流しておく)
	write_impl 'pwd -P' 'if IFS= read -r line; then echo "stdin=$line"; else echo "stdin=closed"; fi'
	write_local_job_map blue
	write_ssh_stub 'exit 0'
	printf 'from-test\n' >"$BATS_TEST_TMPDIR/stdin.txt"

	# Act
	run_normal blue --mode foreground <"$BATS_TEST_TMPDIR/stdin.txt"

	# Assert
	local dir
	dir="$(role_dir blue)"
	require_exec_phase "$dir"
	[ "$status" -eq 0 ]
	[ ! -e "$SSH_RECORD" ]
	grep -qxF "$(cd "$WORK_DIR" && pwd -P)" "$dir/stdout.log"
	grep -qxF "stdin=closed" "$dir/stdout.log"
}

@test "実行フェーズ_固定引数に空白を含む要素がある場合_固定引数とPARAMの順で1引数ずつ実装へ渡すこと" {
	# Arrange(fixed_params=["p2 p3"]、PARAM は a)
	write_impl 'echo "argc=$#"' 'for a in "$@"; do echo "arg=[$a]"; done'
	write_local_job_map green "$CELL_FIXED_P2_P3"

	# Act
	run_normal green --mode background -- a

	# Assert
	local dir
	dir="$(role_dir green)"
	require_exec_phase "$dir"
	[ "$status" -eq 0 ]
	[ "$(cat "$dir/stdout.log")" = "argc=2
arg=[p2 p3]
arg=[a]" ]
}

@test "実行フェーズ_ローカル実行が終わった場合_実行ログにlocal exec startedとfinishedとrunner result publishedをこの順で出すこと" {
	# Arrange
	write_impl 'exit 0'
	write_local_job_map blue

	# Act
	run_normal blue --mode foreground

	# Assert(行形式: {script} {run_id} {ローカル日時} {LEVEL} {message})
	require_exec_phase "$(role_dir blue)"
	local prefix="^standard-runner\.sh $RUN_ID [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2} INFO "
	local started finished published
	started="$(grep -nE "${prefix}local exec started run_id=$RUN_ID role=blue work_dir=$WORK_DIR script=$IMPL\$" "$RUNNER_LOG" | cut -d: -f1)"
	finished="$(grep -nE "${prefix}local exec finished run_id=$RUN_ID role=blue exit_code=0\$" "$RUNNER_LOG" | cut -d: -f1)"
	published="$(grep -nE "${prefix}runner result published run_id=$RUN_ID role=blue exit_code=0 status=SUCCEEDED\$" "$RUNNER_LOG" | cut -d: -f1)"
	[ -n "$started" ]
	[ -n "$finished" ]
	[ -n "$published" ]
	[ "$started" -lt "$finished" ]
	[ "$finished" -lt "$published" ]
}

# ---- SSH 実行(ssh は PATH の先頭のスタブ。実ホストへ接続しない) ----

@test "実行フェーズ_SSH実行の行の場合_記録を確かめてから契約の起動引数で1回だけ起動し出力と終了コードを成果物にすること" {
	# Arrange
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_7" "$ROW_SSH_7"
	write_ssh_stub "$ANSWER_RECORD" 'echo done' 'exit 0'

	# Act
	run_normal green --mode background

	# Assert(起動形は契約 standard_runner.ssh_launch)
	local dir
	dir="$(role_dir green)"
	require_exec_phase "$dir"
	[ "$status" -eq 0 ]
	[ "$(ssh_purposes)" = "prepare launch cleanup" ]
	# どの接続も、接続先の前に付ける起動引数は同じで、ほかにオプションは無い
	[ "$(grep -cxF 'arg=batch@host-green-01' "$SSH_RECORD")" = 3 ]
	[ "$(grep -A 10 '^call$' "$SSH_RECORD" | grep '^arg=' | sort | uniq -c | awk '{ print $1 $2 }' | tr '\n' ' ')" = \
		"3arg=-n 12arg=-o 3arg=BatchMode=yes 3arg=ConnectTimeout=30 3arg=ServerAliveCountMax=4 3arg=ServerAliveInterval=15 3arg=batch@host-green-01 " ]
	grep -q '^arg=.*; cd /var/app/work && exec setsid -w sh -c ' "$SSH_RECORD"
	grep -q ' "$d" /opt/app/bin/job001.sh$' "$SSH_RECORD"
	[ "$(cat "$dir/stdout.log")" = "done" ]
	assert_single_line "$dir/exitcode.txt" 0
	[ -f "$dir/started-at.txt" ]
	assert_no_tmp "$dir"
	grep -qE " INFO ssh exec started run_id=$RUN_ID role=green host=host-green-01 user=batch work_dir=/var/app/work script=/opt/app/bin/job001\.sh\$" "$RUNNER_LOG"
	grep -qE " INFO ssh exec finished run_id=$RUN_ID role=green exit_code=0\$" "$RUNNER_LOG"
}

@test "実行フェーズ_SSH実行で引数に空白と単一引用符がある場合_接続先のシェルが解釈しても1引数ずつ実装へ届くこと" {
	# Arrange(スタブは接続先のシェルの代わりに、最後の引数を sh -c で実行する)
	write_impl 'echo "argc=$#"' 'for a in "$@"; do echo "arg=[$a]"; done'
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_7" "JOB001,host-green-01,batch,$WORK_DIR,$IMPL,$CELL_FIXED_P2_P3,60"
	write_remote_stub

	# Act
	run_normal green --mode background -- "it's" 'a;b'

	# Assert
	local dir
	dir="$(role_dir green)"
	require_exec_phase "$dir"
	[ "$status" -eq 0 ]
	[ "$(cat "$dir/stdout.log")" = "argc=3
arg=[p2 p3]
arg=[it's]
arg=[a;b]" ]
}

@test "実行フェーズ_sshが接続に失敗して255で終わった場合_3ファイルを揃えexitcode_txtと終了コードが6でstderr_logの末尾に原因を足すこと" {
	# Arrange
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_7" "$ROW_SSH_7"
	write_ssh_stub 'echo "ssh: connect to host host-green-01 port 22: Connection refused" >&2' 'exit 255'

	# Act
	run_normal green --mode background

	# Assert(ssh の 255 は 6 に読み替える。実装を起動する前なので started-at.txt は無い)
	local dir
	dir="$(role_dir green)"
	require_exec_phase "$dir"
	[ "$status" -eq 6 ]
	assert_single_line "$dir/exitcode.txt" 6
	[ -f "$dir/stdout.log" ]
	[ ! -s "$dir/stdout.log" ]
	[ "$(tail -n 1 "$dir/stderr.log")" = "error: ssh failed host=host-green-01 user=batch exit_code=6" ]
	grep -qF "Connection refused" "$dir/stderr.log"
	assert_no_tmp "$dir"
	[ ! -e "$dir/started-at.txt" ]
	[ ! -e "$dir/outcome.txt" ]
	[ "$(ssh_purposes)" = "prepare" ]
}

@test "実行フェーズ_sshがPATHに無い場合_起動前の失敗として6であること" {
	# Arrange(ssh 以外のコマンドだけを置いた PATH)
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_7" "$ROW_SSH_7"
	local file
	for file in /usr/bin/* /bin/*; do
		[ "${file##*/}" = ssh ] || ln -sf "$file" "$FAKE_BIN/"
	done
	RUNNER_PATH="$FAKE_BIN"

	# Act
	run_normal green --mode background

	# Assert
	[ "$status" -eq 6 ]
	[ "$(cat "$(role_dir green)/stderr.log")" = "error: ssh failed host=host-green-01 user=batch exit_code=6" ]
	[ ! -e "$(role_dir green)/started-at.txt" ]
}

@test "実行フェーズ_起動のsshが255で終わった場合_実装自身の255でも結果不明とし接続先の記録を残すこと" {
	# Arrange
	write_impl 'echo part' 'exit 255'
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_7" "JOB001,host-green-01,batch,$WORK_DIR,$IMPL,[],60"
	write_remote_stub

	# Act
	run_normal green --mode background

	# Assert
	local dir
	dir="$(role_dir green)"
	[ "$status" -eq 6 ]
	assert_single_line "$dir/outcome.txt" result-unknown
	assert_single_line "$dir/exitcode.txt" 6
	[ "$(cat "$dir/stdout.log")" = part ]
	[ "$(tail -n 1 "$dir/stderr.log")" = "warn: output may be incomplete after ssh disconnect" ]
	assert_single_line "$REMOTE_HOME/.relay-gate/$RUN_ID/green/exitcode" 255
	[[ "$(cat "$REMOTE_HOME/.relay-gate/$RUN_ID/green/pid")" =~ ^[0-9]+\ [0-9]+\ [0-9a-f-]+$ ]]
	[ "$(ssh_purposes)" = "prepare launch" ]
	grep -qF " WARN ssh disconnected; result unknown run_id=$RUN_ID role=green host=host-green-01 user=batch" "$RUNNER_LOG"
}

@test "実行フェーズ_SSH先の終了コードを受け取れた場合_接続先の記録を消しほかの記録は残すこと" {
	# Arrange
	write_impl 'exit 3'
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_7" "JOB001,host-green-01,batch,$WORK_DIR,$IMPL,[],60"
	write_remote_stub
	mkdir -p "$REMOTE_HOME/.relay-gate/$RUN_ID/blue"

	# Act
	run_normal green --mode background

	# Assert
	[ "$status" -eq 3 ]
	[ "$(ls "$REMOTE_HOME/.relay-gate/$RUN_ID")" = blue ]
	[ "$(grep -c ' WARN ' "$RUNNER_LOG")" = 0 ]
}

@test "実行フェーズ_接続先の記録を消せない場合_終了コードを変えずWARNを残すこと" {
	# Arrange
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_7" "$ROW_SSH_7"
	write_ssh_stub 'case "${*: -1}" in *"rm -f"*) exit 255 ;; esac' "$ANSWER_RECORD" 'exit 4'

	# Act
	run_normal green --mode background

	# Assert
	[ "$status" -eq 4 ]
	assert_single_line "$(role_dir green)/exitcode.txt" 4
	grep -qF " WARN remote implementation record is not removed run_id=$RUN_ID role=green" "$RUNNER_LOG"
}

@test "実行フェーズ_記録なしの実行でSSHが切れた場合_記録を確かめず警告と結果不明の状態行を標準エラーに出すこと" {
	# Arrange
	write_job_map "$CONFIG_DIR/blue-job-map.csv" "$HEADER_7" "$ROW_SSH_7"
	write_ssh_stub 'echo part' 'exit 255'
	EXTRA_ENV+=(RELAY_GATE_RECORD=off)

	# Act
	run_normal blue --mode foreground

	# Assert
	[ "$status" -eq 6 ]
	[ "$output" = part ]
	[ "$stderr" = "warn: output may be incomplete after ssh disconnect
relay-gate: status=result-unknown rerun=check run_id=$RUN_ID next: list-anomalies.sh" ]
	[ "$(ssh_purposes)" = launch ]
}

# 停止の要求を実装の実行中に置いて、runner の終わりを待つ
stop_remote_run() {
	write_impl "trap '' TERM" 'echo "$$" >"$0.pid"' 'while :; do sleep 0.1; done'
	write_job_map "$CONFIG_DIR/blue-job-map.csv" "$HEADER_7" "JOB001,host-blue-01,batch,$WORK_DIR,$IMPL,[],60"
	echo STOP_TIMEOUT_SEC=1 >"$CONFIG_DIR/job-runtime.env"
	(
		while [ ! -s "$IMPL.pid" ]; do sleep 0.1; done
		: >"$(role_dir blue)/stop-requested.txt"
	) 3>&- &
	run_normal blue --mode foreground
}

@test "実行フェーズ_SSH先の実装の停止を求められた場合_別の接続からTERMとKILLで止めaborted_txtを公開すること" {
	# Arrange
	write_remote_stub

	# Act
	stop_remote_run

	# Assert
	[ "$status" -eq 6 ]
	[ -e "$(role_dir blue)/aborted.txt" ]
	[ ! -e "$(role_dir blue)/exitcode.txt" ]
	[ "$(ssh_purposes)" = "prepare launch stop" ]
	[ -z "$(ps -o stat= -p "$(cat "$IMPL.pid")" | grep -v Z)" ]
}

@test "実行フェーズ_SSH先へつながらず停止を確かめられない場合_停止未確認とし実装を止めたことにしないこと" {
	# Arrange
	write_remote_stub 'case "$cmd" in *relay-gate-stop=*) exit 255 ;; esac'

	# Act
	stop_remote_run

	# Assert
	kill -KILL -- "-$(cut -d ' ' -f 1 "$REMOTE_HOME/.relay-gate/$RUN_ID/blue/pid")"
	[ "$status" -eq 6 ]
	assert_single_line "$(role_dir blue)/outcome.txt" stop-unconfirmed
	assert_single_line "$(role_dir blue)/exitcode.txt" 6
	[ ! -e "$(role_dir blue)/aborted.txt" ]
}

# ---- 速報クロスチェック有効判定 ----

@test "実行フェーズ_RAPID_CROSSCHECK_MODEがoffの場合_管理DBの接続設定が無くてもRDBクライアントを呼ばず3ファイルを揃えること" {
	# Arrange(rapid-crosscheck.env は置かない。RAPID_CROSSCHECK_RUNNER も渡さない)
	write_impl 'echo done'
	write_local_job_map green
	write_psql_stub

	# Act
	run_normal green --mode background

	# Assert
	local dir
	dir="$(role_dir green)"
	require_exec_phase "$dir"
	[ "$status" -eq 0 ]
	[ ! -e "$PSQL_RECORD" ]
	[ -f "$dir/stdout.log" ]
	[ -f "$dir/stderr.log" ]
	assert_single_line "$dir/exitcode.txt" 0
}

@test "実行フェーズ_RAPID_CROSSCHECK_MODEがbackgroundでrapid-crosscheck_envが無い場合_実装を起動せずexitcode_txtと終了コードが2であること" {
	# Arrange(完了通知の送信先は実行できる実体にしておく)
	write_impl 'echo done'
	write_local_job_map green
	local notice="$BATS_TEST_TMPDIR/rapid-crosscheck-runner.sh"
	printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >"$notice"
	chmod +x "$notice"
	RAPID_MODE=background
	EXTRA_ENV+=(RAPID_CROSSCHECK_RUNNER="$notice")

	# Act
	run_normal green --mode background

	# Assert
	local dir
	dir="$(role_dir green)"
	require_exec_phase "$dir"
	[ "$status" -eq 2 ]
	assert_single_line "$dir/exitcode.txt" 2
	grep -qxF "error: config file not found path: $CONFIG_DIR/rapid-crosscheck.env" "$dir/stderr.log"
	[ -f "$dir/stdout.log" ]
	[ ! -e "$IMPL_MARK" ]
}

@test "実行フェーズ_RAPID_CROSSCHECK_MODEがbackgroundでRAPID_CROSSCHECK_RUNNERが未設定の場合_実装を起動せずexitcode_txtと終了コードが2であること" {
	# Arrange
	write_impl 'echo done'
	write_local_job_map green
	printf '%s\n' 'RAPID_DB_CONN_REF=mgmt-db' >"$CONFIG_DIR/rapid-crosscheck.env"
	write_psql_stub
	RAPID_MODE=background

	# Act
	run_normal green --mode background

	# Assert
	local dir
	dir="$(role_dir green)"
	require_exec_phase "$dir"
	[ "$status" -eq 2 ]
	assert_single_line "$dir/exitcode.txt" 2
	grep -qxF "error: option required option=RAPID_CROSSCHECK_RUNNER" "$dir/stderr.log"
	[ ! -e "$IMPL_MARK" ]
}

# ---- 復元起動(--execution-spec) ----

@test "実行フェーズ_--execution-specを付けた場合_ジョブマップが無くてもspecの実行先とrun単位のparamsで実装を起動すること" {
	# Arrange(ジョブマップは置かない。slots.green は host / user が null のローカル実行)
	write_impl 'echo "argc=$#"' 'for a in "$@"; do echo "arg=[$a]"; done'
	write_restored_spec null null '["x"]'

	# Act
	run_slot_runner "$RESTORE_RUN_ID" green --job-id JOB001 --mode background --execution-spec "$RESTORED_SPEC"

	# Assert
	local dir
	dir="$(role_dir green "$RESTORE_RUN_ID")"
	require_exec_phase "$dir"
	[ "$status" -eq 0 ]
	[ "$(cat "$dir/stdout.log")" = "argc=1
arg=[x]" ]
	assert_single_line "$dir/exitcode.txt" 0
	[ "$(grep -c 'job map' "$RUNNER_LOG")" = "0" ]
}

@test "実行フェーズ_--execution-specとPARAMを併用した場合_実装を起動せずexitcode_txtが2でstderr_logに理由を出すこと" {
	# Arrange
	write_impl 'echo done'
	write_restored_spec null null '["20260830"]'

	# Act
	run_slot_runner "$RESTORE_RUN_ID" green --job-id JOB001 --mode background --execution-spec "$RESTORED_SPEC" -- 20260831

	# Assert
	local dir
	dir="$(role_dir green "$RESTORE_RUN_ID")"
	require_exec_phase "$dir"
	[ "$status" -eq 2 ]
	assert_single_line "$dir/exitcode.txt" 2
	grep -qxF "error: params are not allowed with --execution-spec run_id=$RESTORE_RUN_ID role=green" "$dir/stderr.log"
	[ ! -e "$IMPL_MARK" ]
}

@test "実行フェーズ_--execution-specのslotsの節でhostだけがnullの場合_実装を起動せずexitcode_txtが2であること" {
	# Arrange(host / user は片方だけ null にできない)
	write_impl 'echo done'
	write_restored_spec null '"batch"' '[]'
	write_ssh_stub 'exit 0'

	# Act
	run_slot_runner "$RESTORE_RUN_ID" green --job-id JOB001 --mode background --execution-spec "$RESTORED_SPEC"

	# Assert
	local dir
	dir="$(role_dir green "$RESTORE_RUN_ID")"
	require_exec_phase "$dir"
	[ "$status" -eq 2 ]
	assert_single_line "$dir/exitcode.txt" 2
	grep -qE "^error: execution-spec invalid path=.*execution-spec\.json role=green " "$dir/stderr.log"
	[ ! -e "$IMPL_MARK" ]
	[ ! -e "$SSH_RECORD" ]
}
