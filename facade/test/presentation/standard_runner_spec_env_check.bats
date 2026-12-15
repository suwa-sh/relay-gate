#!/usr/bin/env bats
# UC 43850d68 × tier-facade: 保存前の環境変数の検査の単体テスト(2026-12-15 の仕様の反映で追加。S2 scoped 再実行)。
# 標準の slot runner を facade.sh を介さずに実プロセスとして起動し、実ファイルで確かめる。
# 仕様: tier-facade.md「コマンド契約」の環境変数の検査の表(検査の順 1: 自 slot の *_IMPL → 2: RAPID_CROSSCHECK_MODE。
#       最初に当たった 1 つだけを stderr.log に出し、hint の行は付けない。lock を取って既存の execution-spec.json を読むより先に行う)/
#       spec.md「分岐条件一覧」保存前の環境変数の検査。
# 既存の standard_runner_spec_guard.bats が見ていない点(両方欠けたときの順、hint の行が無いこと、自 slot の節がある再起動)だけを書く。
# 時間を確かめるテスト、大きな入力のテストは書かない。書くのは BATS_TEST_TMPDIR だけ。管理 DB は使わない。

bats_require_minimum_version 1.5.0

RUN_ID="20260830T113000-JOB001-3f9a1c2e"
HEADER_9="job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version"
ROW_GREEN_9="JOB001,host-green-02,batch,/var/app/work,/opt/app/bin/job001.sh,[],60,ssh-key-green,map-v4"
GREEN_SLOT='{"mode": "background", "host": "host-green-01", "user": "batch", "script": "/opt/app/bin/job001.sh", "work_dir": "/var/app/work", "fixed_params": [], "hang_detect_limit_minutes": 60, "credential_ref": "ssh-key-green", "map_version": "map-v3", "impl_version": "green-1.4.0", "finalized_at": "2026-08-30T11:30:00Z"}'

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

# green runner を起動する。引数は GREEN_IMPL と RAPID_CROSSCHECK_MODE の値(unset = 渡さない)
run_green_runner() {
	local impl="$1" mode="$2"
	local -a env_args=(PATH="$PATH" RELAY_GATE_CONFIG_DIR="$CONFIG_DIR" RELAY_GATE_ARTIFACT_ROOT="$ARTIFACT_ROOT"
		RELAY_GATE_LOG_DIR="$LOG_DIR")
	if [ "$impl" != unset ]; then
		env_args+=(GREEN_IMPL="$impl")
	fi
	if [ "$mode" != unset ]; then
		env_args+=(RAPID_CROSSCHECK_MODE="$mode")
	fi
	run --separate-stderr env -i "${env_args[@]}" "$RUNNER" --run-id "$RUN_ID" --job-id JOB001 --role green --mode background
}

@test "保存フェーズ_GREEN_IMPLとRAPID_CROSSCHECK_MODEが両方未設定の場合_GREEN_IMPLの1行だけを書いて終了コード2にすること" {
	# Act
	run_green_runner unset unset

	# Assert
	[ "$status" -eq 2 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "2" ]
	[ "$(cat "$RUN_DIR/green/stderr.log")" = "error: option required option=GREEN_IMPL" ]
	[ ! -e "$SPEC_FILE" ]
}

@test "保存フェーズ_RAPID_CROSSCHECK_MODEが未設定の場合_stderr_logはoption requiredの1行だけでhintの行が無いこと" {
	# Act
	run_green_runner green-1.4.0 unset

	# Assert
	[ "$status" -eq 2 ]
	[ "$(cat "$RUN_DIR/green/stderr.log")" = "error: option required option=RAPID_CROSSCHECK_MODE" ]
	[ -f "$RUN_DIR/green/stdout.log" ]
	[ ! -e "$SPEC_FILE" ]
}

@test "保存フェーズ_RAPID_CROSSCHECK_MODEが列挙外の場合_stderr_logはinvalid valueの1行だけでhintの行が無いこと" {
	# Act
	run_green_runner green-1.4.0 maybe

	# Assert
	[ "$status" -eq 2 ]
	[ "$(cat "$RUN_DIR/green/stderr.log")" = "error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe" ]
	[ ! -e "$SPEC_FILE" ]
}

@test "保存フェーズ_自slotの節が既にありexitcode_txtが無い再起動でRAPID_CROSSCHECK_MODEが列挙外の場合_ファイルを変えず節の既存も記録せずに終了コード2にすること" {
	# Arrange
	printf '%s\n' "{\"schema_version\": \"1\", \"run_id\": \"$RUN_ID\", \"parent_run_id\": null, \"job_id\": \"JOB001\", \"params\": [], \"rapid_crosscheck_mode\": \"off\", \"slots\": {\"green\": $GREEN_SLOT}}" >"$SPEC_FILE"
	cp "$SPEC_FILE" "$BATS_TEST_TMPDIR/before.json"

	# Act
	run_green_runner green-1.4.0 maybe

	# Assert
	[ "$status" -eq 2 ]
	[ "$(cat "$RUN_DIR/green/exitcode.txt")" = "2" ]
	[ "$(cat "$RUN_DIR/green/stderr.log")" = "error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe" ]
	cmp -s "$SPEC_FILE" "$BATS_TEST_TMPDIR/before.json"
	run ! grep -rqF "execution-spec slot already exists" "$LOG_DIR"
}
