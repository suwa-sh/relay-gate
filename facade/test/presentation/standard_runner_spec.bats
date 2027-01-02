#!/usr/bin/env bats
# UC 43850d68 × tier-facade: 標準の slot runner(runners/standard-runner.sh)の保存フェーズの単体テスト(入口から見える振る舞い)。
# 仕様: tier-facade.md「コマンド契約」(環境変数 BLUE_IMPL / GREEN_IMPL)「出力契約」「UC ロジック」(save_slot_spec_once の書き込み手順)
#       「データモデル変更」(execution-spec.json の run 単位キーと slots.<role>)。
# 判定するのは、runner を runner IF の引数で起動したときに外から見える結果だけ(execution-spec.json・stderr.log・実行ログ・終了コード)。
# ここでは共通ライブラリ lib/runner-spec.sh の関数を直接呼ばない(呼び方は cli-command-contract.yaml standard_runner.runner_spec_library。
# 関数を直接呼ぶ単体テストは test/usecase/runner_spec_library*.bats)。
# 保存に成功した後の段(実装の実行・Runner Result の公開)は後続の機能の担当のため、保存に成功する回の終了コードは判定しない。
# JSON の整形(空白の入れ方)は仕様に無いため、キーと値の対応は空白の有無によらない形で確かめる。
# role ディレクトリは facade が作るもの(runner を直接起動するこのテストでは、起動前に用意する)。
# 時間を確かめるテスト、大きな入力を作るテストは書かない。リポジトリの中にファイルを書かない(書くのは BATS_TEST_TMPDIR だけ)。
# 管理 DB は使わない(RAPID_CROSSCHECK_MODE=off)。

bats_require_minimum_version 1.5.0

RUN_ID="20260830T113000-JOB001-3f9a1c2e"
HEADER_9="job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version"
ROW_GREEN_9="JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60,ssh-key-green,map-v3"
HEADER_LOCAL_5="job_id,work_dir,script,fixed_params,hang_detect_limit_minutes"
ROW_BLUE_LOCAL_5="JOB001,/var/legacy/work,/opt/legacy/bin/job001.sh,[],0"

setup() {
	# 仕様の例示のホスト名へ実際に接続しない(PATH の先頭に ssh のスタブを置く)
	load runner_stubs
	install_ssh_stub
	HOME_DIR="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
	RUNNER="$HOME_DIR/runners/standard-runner.sh"
	CONFIG_DIR="$BATS_TEST_TMPDIR/config"
	ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts"
	LOG_DIR="$BATS_TEST_TMPDIR/logs"
	RUNNER_LOG="$LOG_DIR/standard-runner.sh.log"
	RUN_DIR="$ARTIFACT_ROOT/facade/$RUN_ID"
	SPEC_FILE="$RUN_DIR/execution-spec.json"
	mkdir -p "$CONFIG_DIR" "$ARTIFACT_ROOT" "$LOG_DIR"
}

# ジョブマップを置く(1 行目ヘッダー、2 行目以降は引数の行)
write_job_map() {
	local file="$1"
	shift
	mkdir -p "$(dirname "$file")"
	printf '%s\n' "$@" >"$file"
}

# facade が runner へ渡す環境変数で、role の runner を runner IF の引数で起動する。
# 第 1 引数は role、第 2 引数は自 slot の *_IMPL の値(unset = 渡さない)。role ディレクトリは facade の代わりに用意する
run_slot_runner() {
	local role="$1" impl="$2"
	shift 2
	mkdir -p "$RUN_DIR/$role"
	local -a env_args=(
		PATH="$PATH"
		RELAY_GATE_CONFIG_DIR="$CONFIG_DIR"
		RELAY_GATE_ARTIFACT_ROOT="$ARTIFACT_ROOT"
		RELAY_GATE_LOG_DIR="$LOG_DIR"
		RAPID_CROSSCHECK_MODE=off
		BLUE_JOB_MAP_CSV="$CONFIG_DIR/blue-job-map.csv"
		GREEN_JOB_MAP_CSV="$CONFIG_DIR/green-job-map.csv"
	)
	if [ "$impl" != unset ]; then
		case "$role" in
		blue) env_args+=(BLUE_IMPL="$impl") ;;
		green) env_args+=(GREEN_IMPL="$impl") ;;
		esac
	fi
	run --separate-stderr env -i "${env_args[@]}" "$RUNNER" --run-id "$RUN_ID" --role "$role" "$@"
}

# 保存フェーズが無かった頃の標準の slot runner は、解決に成功すると終了コード 6 を返し、execution-spec.json に自 slot の節を書かなかった。
# その状態を「未実装」として明示する
require_save_phase() {
	local role="$1"
	if [ "$status" -eq 6 ] && [ ! -e "$RUN_DIR/$role/exitcode.txt" ] &&
		{ [ ! -f "$SPEC_FILE" ] || ! grep -qE "\"$role\"[[:space:]]*:" "$SPEC_FILE"; }; then
		echo "not implemented: $RUNNER answers the placeholder exit code 6 without saving slots.$role to execution-spec.json"
		return 1
	fi
}

# 正規表現の特殊文字を逃がす
regex_escape() {
	printf '%s' "$1" | sed 's/[][\.*^$+?(){}|]/\\&/g'
}

# execution-spec.json に「"key": 値」があるか(値は JSON の字面。文字列なら二重引用符を含めて渡す。空白の有無は問わない)
spec_has() {
	local key="$1" value="$2"
	grep -qE "\"$(regex_escape "$key")\"[[:space:]]*:[[:space:]]*$(regex_escape "$value")([[:space:]]*[,}])" "$SPEC_FILE"
}

@test "保存フェーズ_execution-spec_jsonが無い場合_run単位キーと自slotの節で新規作成し一時ファイルを残さずlockが外れていること" {
	# Arrange
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_9" "$ROW_GREEN_9"

	# Act
	run_slot_runner green green-1.4.0 --job-id JOB001 --mode background -- 20260830

	# Assert(runner はプロセスの stdout / stderr に出さない)
	require_save_phase green
	[ -z "$output" ]
	[ -z "$stderr" ]
	[ -f "$SPEC_FILE" ]
	[ ! -e "$RUN_DIR/execution-spec.json.tmp" ]
	flock -n "$RUN_DIR/execution-spec.lock" true
	spec_has schema_version '"1"'
	spec_has run_id "\"$RUN_ID\""
	spec_has parent_run_id null
	spec_has job_id '"JOB001"'
	grep -qE '"params"[[:space:]]*:[[:space:]]*\[[[:space:]]*"20260830"[[:space:]]*\]' "$SPEC_FILE"
	spec_has rapid_crosscheck_mode '"off"'
	spec_has mode '"background"'
	spec_has host '"host-green-01"'
	spec_has user '"batch"'
	spec_has script '"/opt/app/bin/job001.sh"'
	spec_has work_dir '"/var/app/work"'
	spec_has hang_detect_limit_minutes 60
	spec_has credential_ref '"ssh-key-green"'
	spec_has map_version '"map-v3"'
	spec_has impl_version '"green-1.4.0"'
	grep -qE '"finalized_at"[[:space:]]*:[[:space:]]*"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z"' "$SPEC_FILE"
	run ! grep -qE '"blue"[[:space:]]*:' "$SPEC_FILE"
}

@test "保存フェーズ_ローカル実行で任意列の無いジョブマップの場合_hostとuserとcredential_refとmap_versionをnullで保存すること" {
	# Arrange
	write_job_map "$CONFIG_DIR/blue-job-map.csv" "$HEADER_LOCAL_5" "$ROW_BLUE_LOCAL_5"

	# Act
	run_slot_runner blue blue-2.9.1 --job-id JOB001 --mode foreground

	# Assert
	require_save_phase blue
	[ -f "$SPEC_FILE" ]
	spec_has host null
	spec_has user null
	spec_has credential_ref null
	spec_has map_version null
	spec_has impl_version '"blue-2.9.1"'
	spec_has hang_detect_limit_minutes 0
	grep -qE '"params"[[:space:]]*:[[:space:]]*\[[[:space:]]*\]' "$SPEC_FILE"
}

@test "保存フェーズ_他slotの節だけがある場合_他slotの節とrun単位キーを変えずに自slotの節を追加すること" {
	# Arrange(blue runner が先に保存した状態。green のジョブマップには JOB001 の行がある)
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_9" "$ROW_GREEN_9"
	mkdir -p "$RUN_DIR"
	printf '%s\n' "{\"schema_version\": \"1\", \"run_id\": \"$RUN_ID\", \"parent_run_id\": null, \"job_id\": \"JOB001\", \"params\": [\"20260830\"], \"rapid_crosscheck_mode\": \"off\", \"slots\": {\"blue\": {\"mode\": \"foreground\", \"host\": \"host-blue-01\", \"user\": \"batch\", \"script\": \"/opt/legacy/bin/job001.sh\", \"work_dir\": \"/var/legacy/work\", \"fixed_params\": [], \"hang_detect_limit_minutes\": 0, \"credential_ref\": \"ssh-key-blue\", \"map_version\": \"map-v3\", \"impl_version\": \"blue-2.9.1\", \"finalized_at\": \"2026-08-30T11:30:01Z\"}}}" >"$SPEC_FILE"

	# Act(PARAM は先に保存した run 単位キーと違う値を渡す。run 単位キーは最初の runner が書いたまま変わらない)
	run_slot_runner green green-1.4.0 --job-id JOB001 --mode background -- 20991231

	# Assert
	require_save_phase green
	spec_has host '"host-blue-01"'
	spec_has impl_version '"blue-2.9.1"'
	spec_has host '"host-green-01"'
	spec_has impl_version '"green-1.4.0"'
	grep -qE '"params"[[:space:]]*:[[:space:]]*\[[[:space:]]*"20260830"[[:space:]]*\]' "$SPEC_FILE"
	run ! grep -qF '20991231' "$SPEC_FILE"
	[ "$(grep -oE '"run_id"[[:space:]]*:' "$SPEC_FILE" | wc -l | tr -d ' ')" = "1" ]
	flock -n "$RUN_DIR/execution-spec.lock" true
}

@test "保存フェーズ_自slotの節が既にある場合_内容を変えずに実行ログへslot already existsを出すこと" {
	# Arrange(green の節は host-green-01 で保存済み。その後ジョブマップの host を host-green-02 に変えた)
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_9" "JOB001,host-green-02,batch,/var/app/work,/opt/app/bin/job001.sh,[],60,ssh-key-green,map-v4"
	mkdir -p "$RUN_DIR"
	printf '%s\n' "{\"schema_version\": \"1\", \"run_id\": \"$RUN_ID\", \"parent_run_id\": null, \"job_id\": \"JOB001\", \"params\": [], \"rapid_crosscheck_mode\": \"off\", \"slots\": {\"green\": {\"mode\": \"background\", \"host\": \"host-green-01\", \"user\": \"batch\", \"script\": \"/opt/app/bin/job001.sh\", \"work_dir\": \"/var/app/work\", \"fixed_params\": [], \"hang_detect_limit_minutes\": 60, \"credential_ref\": \"ssh-key-green\", \"map_version\": \"map-v3\", \"impl_version\": \"green-1.4.0\", \"finalized_at\": \"2026-08-30T11:30:00Z\"}}}" >"$SPEC_FILE"
	local before
	before="$(cat "$SPEC_FILE")"

	# Act
	run_slot_runner green green-1.4.0 --job-id JOB001 --mode background

	# Assert(実行ログの行形式: {script} {run_id} {ローカル日時} {LEVEL} {message})
	if [ "$status" -eq 6 ] && ! grep -qF "execution-spec slot already exists" "$RUNNER_LOG" 2>/dev/null; then
		echo "not implemented: $RUNNER answers the placeholder exit code 6 without checking slots.green in execution-spec.json"
		return 1
	fi
	[ "$(cat "$SPEC_FILE")" = "$before" ]
	grep -qE "^standard-runner\.sh $RUN_ID [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2} INFO execution-spec slot already exists run_id=$RUN_ID role=green\$" "$RUNNER_LOG"
}

@test "保存フェーズ_節が保存済みでstarted-at_txtだけがある再起動の場合_保存済みの節を使わずそのときのジョブマップの実行先でSSH実行し節を変えないこと" {
	# Arrange(前回の runner は保存の後・公開の前に止まった: 節は host-green-01、started-at.txt だけがある。その後ジョブマップを host-green-02 に変えた)
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_9" "JOB001,host-green-02,batch,/var/app/work,/opt/app/bin/job001.sh,[],60,ssh-key-green,map-v4"
	mkdir -p "$RUN_DIR/green"
	printf '%s\n' "{\"schema_version\": \"1\", \"run_id\": \"$RUN_ID\", \"parent_run_id\": null, \"job_id\": \"JOB001\", \"params\": [], \"rapid_crosscheck_mode\": \"off\", \"slots\": {\"green\": {\"mode\": \"background\", \"host\": \"host-green-01\", \"user\": \"batch\", \"script\": \"/opt/app/bin/job001.sh\", \"work_dir\": \"/var/app/work\", \"fixed_params\": [], \"hang_detect_limit_minutes\": 60, \"credential_ref\": \"ssh-key-green\", \"map_version\": \"map-v3\", \"impl_version\": \"green-1.4.0\", \"finalized_at\": \"2026-08-30T11:30:00Z\"}}}" >"$SPEC_FILE"
	printf '%s\n' "2026-08-30T11:30:05Z" >"$RUN_DIR/green/started-at.txt"
	local before
	before="$(cat "$SPEC_FILE")"

	# Act
	run_slot_runner green green-1.4.0 --job-id JOB001 --mode background

	# Assert(契約 runner IF の idempotency: 実行先はそのときのジョブマップから解決したもの。保存済みの節は読まず変えない)
	[ "$status" -eq 0 ]
	[ "$(grep -c '^call$' "$RUNNER_STUB_SSH_RECORD")" = "1" ]
	grep -qxF "arg=batch@host-green-02" "$RUNNER_STUB_SSH_RECORD"
	run ! grep -qF "host-green-01" "$RUNNER_STUB_SSH_RECORD"
	[ "$(cat "$SPEC_FILE")" = "$before" ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "0" ]
	grep -qE " INFO ssh exec started run_id=$RUN_ID role=green host=host-green-02 user=batch " "$RUNNER_LOG"
}

@test "保存フェーズ_自slotのGREEN_IMPLが未設定の場合_stderr_logにoption requiredを書いて終了コード2で節を書かないこと" {
	# Arrange
	write_job_map "$CONFIG_DIR/green-job-map.csv" "$HEADER_9" "$ROW_GREEN_9"

	# Act
	run_slot_runner green unset --job-id JOB001 --mode background

	# Assert(exitcode.txt は runner の終了コードと一致する)
	if [ "$status" -eq 6 ] && [ ! -e "$RUN_DIR/green/exitcode.txt" ]; then
		echo "not implemented: $RUNNER answers the placeholder exit code 6 without checking GREEN_IMPL"
		return 1
	fi
	[ "$status" -eq 2 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "2" ]
	grep -qxF "error: option required option=GREEN_IMPL" "$RUN_DIR/green/stderr.log"
	[ ! -f "$SPEC_FILE" ] || ! grep -qE '"green"[[:space:]]*:' "$SPEC_FILE"
}
