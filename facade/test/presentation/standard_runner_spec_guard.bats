#!/usr/bin/env bats
# UC 43850d68 × tier-facade: 標準の slot runner の保存フェーズが、解釈できない入力を保存しないことの単体テスト
# (attempt 2 の回帰テスト。runner を実プロセスとして起動し、実ファイルで確かめる)。
# 仕様: spec.md「execution-spec.json スキーマ(canonical C1)」(rapid_crosscheck_mode は foreground / background / off)/
#       tier-facade.md「コマンド契約」(環境変数)「UC ロジック」(バリデーション: run_id が --run-id と一致しない既存 JSON は 6)/
#       cli-command-contract.yaml commands「$BLUE_RUNNER / $GREEN_RUNNER」exit_codes(設定検証エラーは exitcode.txt=2)。
# RAPID_CROSSCHECK_MODE の未設定・空・列挙外の扱い(設定検証エラー 2)は tier-facade.md コマンド契約の環境変数の検査と
# CLI 契約 runner IF の environment。エスケープを含む既存 JSON の扱い(解析の失敗 6)は前提。
# 既存の execution-spec.json は、バイト列が変わらないことを確かめる。
# 時間を確かめるテスト、大きな入力のテストは書かない。書くのは BATS_TEST_TMPDIR だけ。管理 DB は使わない。

bats_require_minimum_version 1.5.0

RUN_ID="20260830T113000-JOB001-3f9a1c2e"
HEADER_9="job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version"
ROW_GREEN_9="JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60,ssh-key-green,map-v3"
BLUE_SLOT='{"mode": "foreground", "host": "host-blue-01", "user": "batch", "script": "/opt/legacy/bin/job001.sh", "work_dir": "/var/legacy/work", "fixed_params": [], "hang_detect_limit_minutes": 0, "credential_ref": "ssh-key-blue", "map_version": "map-v3", "impl_version": "blue-2.9.1", "finalized_at": "2026-08-30T11:30:01Z"}'
GREEN_SLOT='{"mode": "background", "host": "host-old", "user": "batch", "script": "/opt/app/bin/job001.sh", "work_dir": "/var/app/work", "fixed_params": [], "hang_detect_limit_minutes": 60, "credential_ref": "ssh-key-green", "map_version": "map-v3", "impl_version": "green-1.4.0", "finalized_at": "2026-08-30T11:30:00Z"}'

setup() {
	# 仕様の例示のホスト名へ実際に接続しない(PATH の先頭に ssh のスタブを置く)
	load runner_stubs
	install_ssh_stub
	HOME_DIR="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
	RUNNER="$HOME_DIR/runners/standard-runner.sh"
	CONFIG_DIR="$BATS_TEST_TMPDIR/config"
	ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts"
	LOG_DIR="$BATS_TEST_TMPDIR/logs"
	RUN_DIR="$ARTIFACT_ROOT/facade/$RUN_ID"
	SPEC_FILE="$RUN_DIR/execution-spec.json"
	mkdir -p "$CONFIG_DIR" "$LOG_DIR" "$RUN_DIR/green"
	printf '%s\n' "$HEADER_9" "$ROW_GREEN_9" >"$CONFIG_DIR/green-job-map.csv"
}

# green runner を起動する。引数は RAPID_CROSSCHECK_MODE の値(unset = 渡さない)
run_green_runner() {
	local mode="$1"
	local -a env_args=(PATH="$PATH" RELAY_GATE_CONFIG_DIR="$CONFIG_DIR" RELAY_GATE_ARTIFACT_ROOT="$ARTIFACT_ROOT"
		RELAY_GATE_LOG_DIR="$LOG_DIR" GREEN_IMPL=green-1.4.0)
	if [ "$mode" != unset ]; then
		env_args+=(RAPID_CROSSCHECK_MODE="$mode")
	fi
	run --separate-stderr env -i "${env_args[@]}" "$RUNNER" --run-id "$RUN_ID" --job-id JOB001 --role green --mode background
}

# 既存の execution-spec.json を置き、そのバイト列の控えを取る
write_existing_spec() {
	printf '%s\n' "$1" >"$SPEC_FILE"
	cp "$SPEC_FILE" "$BATS_TEST_TMPDIR/before.json"
}

# 既存の execution-spec.json が解析できないとして、書き換えずに終了コード 6 と Runner Result を揃えたこと
assert_invalid_and_unchanged() {
	[ "$status" -eq 6 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "6" ]
	grep -qxF "error: execution-spec invalid path=$SPEC_FILE run_id=$RUN_ID" "$RUN_DIR/green/stderr.log"
	cmp -s "$SPEC_FILE" "$BATS_TEST_TMPDIR/before.json"
	flock -n "$RUN_DIR/execution-spec.lock" true
	[ ! -e "$SPEC_FILE.tmp" ]
}

# 設定検証エラー 2 で、execution-spec.json を作らずに Runner Result を揃えたこと
assert_config_error_without_spec() {
	local line="$1"
	[ "$status" -eq 2 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "2" ]
	grep -qxF "$line" "$RUN_DIR/green/stderr.log"
	[ ! -e "$SPEC_FILE" ]
	flock -n "$RUN_DIR/execution-spec.lock" true
}

@test "保存フェーズ_RAPID_CROSSCHECK_MODEが未設定の場合_nullを保存せず終了コード2でoption requiredを書くこと" {
	# Act
	run_green_runner unset

	# Assert
	assert_config_error_without_spec "error: option required option=RAPID_CROSSCHECK_MODE"
}

@test "保存フェーズ_RAPID_CROSSCHECK_MODEが空の場合_nullを保存せず終了コード2でoption requiredを書くこと" {
	# Act
	run_green_runner ""

	# Assert
	assert_config_error_without_spec "error: option required option=RAPID_CROSSCHECK_MODE"
}

@test "保存フェーズ_RAPID_CROSSCHECK_MODEが列挙外の場合_値を保存せず終了コード2でinvalid valueを書くこと" {
	# Act
	run_green_runner maybe

	# Assert
	assert_config_error_without_spec "error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe"
}

@test "保存フェーズ_RAPID_CROSSCHECK_MODEが列挙外で他slotの節が既にある場合_既存のexecution-spec_jsonを変えずに終了コード2にすること" {
	# Arrange
	write_existing_spec "{\"schema_version\": \"1\", \"run_id\": \"$RUN_ID\", \"parent_run_id\": null, \"job_id\": \"JOB001\", \"params\": [], \"rapid_crosscheck_mode\": \"off\", \"slots\": {\"blue\": $BLUE_SLOT}}"

	# Act
	run_green_runner Off

	# Assert
	[ "$status" -eq 2 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "2" ]
	grep -qxF "error: invalid value env=RAPID_CROSSCHECK_MODE value=Off" "$RUN_DIR/green/stderr.log"
	cmp -s "$SPEC_FILE" "$BATS_TEST_TMPDIR/before.json"
}

@test "保存フェーズ_既存のrun_idが期待値を要素に持つ配列の場合_書き換えずに終了コード6でexecution-spec invalidを出すこと" {
	# Arrange
	write_existing_spec "{\"schema_version\": \"1\", \"run_id\": [\"$RUN_ID\"], \"slots\": {\"blue\": $BLUE_SLOT}}"

	# Act
	run_green_runner off

	# Assert
	assert_invalid_and_unchanged
}

@test "保存フェーズ_既存のrun_idが期待値を値に持つオブジェクトの場合_書き換えずに終了コード6でexecution-spec invalidを出すこと" {
	# Arrange
	write_existing_spec "{\"schema_version\": \"1\", \"run_id\": {\"value\": \"$RUN_ID\"}, \"slots\": {\"blue\": $BLUE_SLOT}}"

	# Act
	run_green_runner off

	# Assert
	assert_invalid_and_unchanged
}

@test "保存フェーズ_既存のslotsのキーがエスケープで書かれている場合_同じ節を足さず終了コード6でexecution-spec invalidを出すこと" {
	# Arrange(green を gr\u0065en と書いた節。デコードすれば green と同じキー)
	write_existing_spec "{\"schema_version\": \"1\", \"run_id\": \"$RUN_ID\", \"slots\": {\"gr\\u0065en\": $GREEN_SLOT}}"

	# Act
	run_green_runner off

	# Assert
	assert_invalid_and_unchanged
}

@test "保存フェーズ_既存のrun_idがエスケープで書かれている場合_書き換えずに終了コード6でexecution-spec invalidを出すこと" {
	# Arrange(run_id の先頭の 2 を \u0032 と書いた値)
	write_existing_spec "{\"schema_version\": \"1\", \"run_id\": \"\\u0032${RUN_ID:1}\", \"slots\": {\"blue\": $BLUE_SLOT}}"

	# Act
	run_green_runner off

	# Assert
	assert_invalid_and_unchanged
}

@test "保存フェーズ_既存のJSONの後ろにNULと壊れた文字列が続く場合_green節を足さず終了コード6でexecution-spec invalidを出すこと" {
	# Arrange(blue の節だけの正しい JSON の後ろに、NUL と壊れた文字列を足す)
	printf '%s\n' "{\"schema_version\": \"1\", \"run_id\": \"$RUN_ID\", \"slots\": {\"blue\": $BLUE_SLOT}}" >"$SPEC_FILE"
	printf '\000broken-json-suffix' >>"$SPEC_FILE"
	cp "$SPEC_FILE" "$BATS_TEST_TMPDIR/before.json"

	# Act
	run_green_runner off

	# Assert
	assert_invalid_and_unchanged
}
