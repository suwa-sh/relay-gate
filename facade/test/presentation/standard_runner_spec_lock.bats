#!/usr/bin/env bats
# UC 43850d68 × tier-facade: 標準の slot runner(runners/standard-runner.sh)の保存フェーズの排他・失敗・公開の単体テスト
# (入口から見える振る舞い。runner を実プロセスとして起動し、実ファイルで確かめる)。
# 仕様: tier-facade.md「出力契約」(成果物のパーミッション 0640 / 終了コード 6 と stderr.log の文言)「UC ロジック」
#       (書き込み手順 1〜5: mkdir lock、0.5 秒待って再試行、mtime が 60 秒より古い lock の強制取得、.tmp → mv、lock の解放 /
#       エラーハンドリング: 実行ログに ERROR を 1 回、Runner Result を揃えて 6 / 冪等性: blue と green の同時保存で両節が揃う)。
# 保存に成功した回は、続けて実装を実行する(UC「実装スクリプトを実行して Runner Result を出力する」)。ジョブマップの行は SSH 実行で、
# PATH の先頭の ssh のスタブ(runner_stubs.bash。終了コード 0)が受けるため、runner の終了コードと exitcode.txt は 0 になる。
# 保存の成否は execution-spec.json・lock・一時ファイル・実行ログ・Runner Result で判定する。
# 残留 lock の経過秒数は RELAY_GATE_NOW で現在時刻を固定して作る(sleep しない)。時間を確かめるテスト、大きな入力のテストは書かない。
# 管理 DB は使わない(RAPID_CROSSCHECK_MODE=off)。書くのは BATS_TEST_TMPDIR だけ。

bats_require_minimum_version 1.5.0

RUN_ID="20260830T113000-JOB001-3f9a1c2e"
HEADER_9="job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version"
ROW_GREEN_9="JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60,ssh-key-green,map-v3"
ROW_BLUE_9="JOB001,host-blue-01,batch,/var/legacy/work,/opt/legacy/bin/job001.sh,[],0,ssh-key-blue,map-v3"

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
	mkdir -p "$CONFIG_DIR" "$LOG_DIR" "$RUN_DIR/blue" "$RUN_DIR/green"
	printf '%s\n' "$HEADER_9" "$ROW_GREEN_9" >"$CONFIG_DIR/green-job-map.csv"
	printf '%s\n' "$HEADER_9" "$ROW_BLUE_9" >"$CONFIG_DIR/blue-job-map.csv"
}

teardown() {
	chmod 0755 "$RUN_DIR" 2>/dev/null || true
}

# runner へ渡す環境変数(facade と同じ。自 slot の *_IMPL を渡す)。追加の環境変数は引数で渡す
runner_env() {
	local role="$1"
	shift
	local impl_name
	impl_name="$(printf '%s' "$role" | tr '[:lower:]' '[:upper:]')_IMPL"
	printf '%s\n' PATH="$PATH" RELAY_GATE_CONFIG_DIR="$CONFIG_DIR" RELAY_GATE_ARTIFACT_ROOT="$ARTIFACT_ROOT" \
		RELAY_GATE_LOG_DIR="$LOG_DIR" RAPID_CROSSCHECK_MODE=off "$impl_name=$role-1.0.0" "$@"
}

# role の runner を起動する(第 2 引数以降は追加の環境変数)
run_slot_runner() {
	local role="$1" mode=foreground
	shift
	[ "$role" = green ] && mode=background
	local -a env_args
	mapfile -t env_args < <(runner_env "$role" "$@")
	run --separate-stderr env -i "${env_args[@]}" "$RUNNER" --run-id "$RUN_ID" --job-id JOB001 --role "$role" --mode "$mode"
}

# 実行ログの行(行形式 {script} {run_id} {ローカル日時} {LEVEL} {message})があるか
log_has() {
	grep -qE "^standard-runner\.sh $RUN_ID [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2} $1\$" "$RUNNER_LOG"
}

@test "保存フェーズ_blueとgreenのrunnerを同時に起動した場合_lockで逐次化されて両方の節が揃いlockが残らないこと" {
	# Arrange
	local -a blue_env green_env
	mapfile -t blue_env < <(runner_env blue)
	mapfile -t green_env < <(runner_env green)

	# Act(2 つの runner を同時に起動し、両方の終わりを待つ)
	env -i "${blue_env[@]}" "$RUNNER" --run-id "$RUN_ID" --job-id JOB001 --role blue --mode foreground &
	local blue_pid=$!
	env -i "${green_env[@]}" "$RUNNER" --run-id "$RUN_ID" --job-id JOB001 --role green --mode background &
	local green_pid=$!
	local blue_status=0 green_status=0
	wait "$blue_pid" || blue_status=$?
	wait "$green_pid" || green_status=$?

	# Assert(保存に失敗していれば終了コード 6 と exitcode.txt=6 と ERROR が残る。ここでは両方とも保存の段を通り、実装(ssh のスタブ)の終了コード 0 で終わる)
	[ "$blue_status" -eq 0 ]
	[ "$green_status" -eq 0 ]
	[ "$(cat "$RUN_DIR/blue/exitcode.txt")" = "0" ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "0" ]
	[ "$(grep -c ' ERROR ' "$RUNNER_LOG")" = "0" ]
	[ "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(sorted(d["slots"]), d["slots"]["blue"]["mode"], d["slots"]["green"]["mode"])' "$SPEC_FILE")" = "['blue', 'green'] foreground background" ]
	[ ! -e "$RUN_DIR/execution-spec.lock" ]
	[ ! -e "$RUN_DIR/execution-spec.lock.reclaim" ]
	[ ! -e "$SPEC_FILE.tmp" ]
}

@test "保存フェーズ_mtimeが60秒より古いlockが残っている場合_強制取得して保存し実行ログにWARNを出すこと" {
	# Arrange(現在時刻を 2026-08-30T11:30:00Z に固定し、lock の mtime をその 120 秒前にする)
	mkdir "$RUN_DIR/execution-spec.lock"
	TZ=UTC touch -t 202608301128.00 "$RUN_DIR/execution-spec.lock"

	# Act
	run_slot_runner green RELAY_GATE_NOW=2026-08-30T11:30:00Z

	# Assert
	[ "$status" -eq 0 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "0" ]
	log_has "WARN stale execution-spec lock reclaimed run_id=$RUN_ID age_seconds=120"
	grep -qE '"finalized_at": "2026-08-30T11:30:00Z"' "$SPEC_FILE"
	[ ! -e "$RUN_DIR/execution-spec.lock" ]
	[ ! -e "$RUN_DIR/execution-spec.lock.reclaim" ]
}

@test "保存フェーズ_落ちたrunnerの回収のガードと古いlockが残っている場合_両方を片付けて保存し実行ログに2つのWARNを出すこと" {
	# Arrange(回収のガードを持ったまま落ちた runner の残り。現在時刻を固定し、lock は 120 秒前、ガードは 90 秒前の mtime)
	mkdir "$RUN_DIR/execution-spec.lock" "$RUN_DIR/execution-spec.lock.reclaim"
	TZ=UTC touch -t 202608301128.00 "$RUN_DIR/execution-spec.lock"
	TZ=UTC touch -t 202608301128.30 "$RUN_DIR/execution-spec.lock.reclaim"

	# Act
	run_slot_runner green RELAY_GATE_NOW=2026-08-30T11:30:00Z

	# Assert(保存の段を通り、lock もガードも残らない)
	[ "$status" -eq 0 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "0" ]
	log_has "WARN stale execution-spec lock reclaim guard removed run_id=$RUN_ID age_seconds=90"
	log_has "WARN stale execution-spec lock reclaimed run_id=$RUN_ID age_seconds=120"
	grep -qE '"green"[[:space:]]*:' "$SPEC_FILE"
	[ ! -e "$RUN_DIR/execution-spec.lock" ]
	[ ! -e "$RUN_DIR/execution-spec.lock.reclaim" ]
}

@test "保存フェーズ_mtimeが60秒以内のlockを持つ他のrunnerがいる場合_解放を待ってから保存すること" {
	# Arrange(現在時刻の 30 秒前に取られた lock。別のプロセスが少し後に解放する)
	mkdir "$RUN_DIR/execution-spec.lock"
	TZ=UTC touch -t 202608301129.30 "$RUN_DIR/execution-spec.lock"
	(
		sleep 1
		rmdir "$RUN_DIR/execution-spec.lock"
	) &
	local releaser=$!

	# Act
	run_slot_runner green RELAY_GATE_NOW=2026-08-30T11:30:00Z
	wait "$releaser"

	# Assert(残留とみなさず、解放されてから取得した)
	[ "$status" -eq 0 ]
	run ! grep -qF "stale execution-spec lock reclaimed" "$RUNNER_LOG"
	grep -qE '"green"[[:space:]]*:' "$SPEC_FILE"
	[ ! -e "$RUN_DIR/execution-spec.lock" ]
}

@test "保存フェーズ_runディレクトリが読み取り専用の場合_待たずに終了コード6とstderr_logとexitcode_txtを揃えること" {
	# Arrange
	chmod 0555 "$RUN_DIR"

	# Act
	run_slot_runner green

	# Assert
	[ "$status" -eq 6 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "6" ]
	grep -qxF "error: execution-spec write failed run_id=$RUN_ID role=green path=$SPEC_FILE" "$RUN_DIR/green/stderr.log"
	[ "$(wc -l <"$RUN_DIR/green/stderr.log" | tr -d ' ')" = "1" ]
	[ ! -e "$RUN_DIR/green/started-at.txt" ]
	[ -f "$RUN_DIR/green/stdout.log" ]
	log_has "ERROR execution-spec write failed run_id=$RUN_ID role=green path=$SPEC_FILE"
	[ "$(grep -c ' ERROR ' "$RUNNER_LOG")" = "1" ]
	[ ! -e "$SPEC_FILE" ]
}

@test "保存フェーズ_既存のexecution-spec_jsonがJSONとして不正な場合_書き換えずに終了コード6でexecution-spec invalidを出すこと" {
	# Arrange
	printf '%s\n' '{"run_id": "20260830T113000-JOB001-3f9a1c2e", "slots": {' >"$SPEC_FILE"
	local before
	before="$(cat "$SPEC_FILE")"

	# Act
	run_slot_runner green

	# Assert
	[ "$status" -eq 6 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "6" ]
	grep -qxF "error: execution-spec invalid path=$SPEC_FILE run_id=$RUN_ID" "$RUN_DIR/green/stderr.log"
	[ "$(cat "$SPEC_FILE")" = "$before" ]
	[ ! -e "$RUN_DIR/execution-spec.lock" ]
}

@test "保存フェーズ_既存のexecution-spec_jsonのrun_idが違う場合_書き換えずに終了コード6でexecution-spec invalidを出すこと" {
	# Arrange
	printf '%s\n' '{"schema_version": "1", "run_id": "20260830T113000-JOB001-00000000", "slots": {}}' >"$SPEC_FILE"

	# Act
	run_slot_runner green

	# Assert
	[ "$status" -eq 6 ]
	grep -qxF "error: execution-spec invalid path=$SPEC_FILE run_id=$RUN_ID" "$RUN_DIR/green/stderr.log"
	run ! grep -qE '"green"[[:space:]]*:' "$SPEC_FILE"
}

@test "保存フェーズ_既存のexecution-spec_jsonにslotsが無い場合_終了コード6でexecution-spec invalidを出すこと" {
	# Arrange
	printf '%s\n' "{\"schema_version\": \"1\", \"run_id\": \"$RUN_ID\"}" >"$SPEC_FILE"

	# Act
	run_slot_runner green

	# Assert
	[ "$status" -eq 6 ]
	grep -qxF "error: execution-spec invalid path=$SPEC_FILE run_id=$RUN_ID" "$RUN_DIR/green/stderr.log"
}

@test "保存フェーズ_一時ファイルの名前にディレクトリがある場合_中へ移さず終了コード6でwrite failedを出すこと" {
	# Arrange(mv は移動先がディレクトリだとその中へ移して成功を返す)
	mkdir "$SPEC_FILE.tmp"

	# Act
	run_slot_runner green

	# Assert
	[ "$status" -eq 6 ]
	grep -qxF "error: execution-spec write failed run_id=$RUN_ID role=green path=$SPEC_FILE" "$RUN_DIR/green/stderr.log"
	[ -z "$(ls -A "$SPEC_FILE.tmp")" ]
	[ ! -e "$SPEC_FILE" ]
	[ ! -e "$RUN_DIR/execution-spec.lock" ]
}

@test "保存フェーズ_確定名にディレクトリがある場合_中へ移さず終了コード6で節を書かないこと" {
	# Arrange
	mkdir "$SPEC_FILE"

	# Act
	run_slot_runner green

	# Assert(既存の execution-spec.json を JSON として読めない扱い)
	[ "$status" -eq 6 ]
	grep -qxF "error: execution-spec invalid path=$SPEC_FILE run_id=$RUN_ID" "$RUN_DIR/green/stderr.log"
	[ -z "$(ls -A "$SPEC_FILE")" ]
	[ ! -e "$SPEC_FILE.tmp" ]
	[ ! -e "$RUN_DIR/execution-spec.lock" ]
}

@test "保存フェーズ_前回の途中の一時ファイルが残っている場合_上書きして保存し一時ファイルを残さないこと" {
	# Arrange(lock 取得後・mv 前に落ちた前回の runner の残り)
	printf '%s\n' '{"partial": ' >"$SPEC_FILE.tmp"

	# Act
	run_slot_runner green

	# Assert
	[ "$status" -eq 0 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "0" ]
	grep -qE '"green"[[:space:]]*:' "$SPEC_FILE"
	[ ! -e "$SPEC_FILE.tmp" ]
}

@test "保存フェーズ_新しく保存した場合_execution-spec_jsonのパーミッションが0640で末尾が改行であること" {
	# Act
	run_slot_runner green

	# Assert
	[ "$status" -eq 0 ]
	# shellcheck disable=SC2012  # パーミッションの表記を GNU と BSD で同じ形で読むため ls を使う
	[ "$(ls -l "$SPEC_FILE" | cut -c1-10)" = "-rw-r-----" ]
	[ "$(tail -c 1 "$SPEC_FILE" | od -An -c | tr -d ' ')" = '\n' ]
	python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$SPEC_FILE"
}

@test "保存フェーズ_PARAMとfixed_paramsに空白や引用符を含む場合_JSONの配列として要素と順序を保つこと" {
	# Arrange
	printf '%s\n' "$HEADER_9" 'JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,"[""--mode"",""a \""b""]",60,ssh-key-green,map-v3' >"$CONFIG_DIR/green-job-map.csv"
	local -a env_args
	mapfile -t env_args < <(runner_env green)

	# Act
	run --separate-stderr env -i "${env_args[@]}" "$RUNNER" --run-id "$RUN_ID" --job-id JOB001 --role green --mode background -- "x y" 'q"r' 20260830

	# Assert
	[ "$status" -eq 0 ]
	[ "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps([d["params"], d["slots"]["green"]["fixed_params"]]))' "$SPEC_FILE")" = '[["x y", "q\"r", "20260830"], ["--mode", "a \"b"]]' ]
}
