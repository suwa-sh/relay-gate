#!/usr/bin/env bats
# shellcheck disable=SC2016  # 呼び出しの断片は、別の bash プロセスで展開する文字列として書く
# UC 43850d68 × tier-facade: 共通ライブラリ lib/runner-spec.sh の保存の入口 finalize_execution_spec が、保存しなかったとき
# RUNNER_SPEC_EXIT_CODE で終える値を知らせることの単体テスト(2026-12-15 の仕様の反映で追加。S2 scoped 再実行)。
# 仕様: CLI 契約 runner IF の standard_runner.runner_spec_library / tier-facade.md「共通ライブラリ lib/runner-spec.sh の呼び方」と
#       ティア完了条件「保存の入口は保存しなかったとき RUNNER_SPEC_EXIT_CODE で終える値を知らせる」(GREEN_IMPL が未設定)。
# 既存の runner_spec_library.bats は GREEN_IMPL が空の場合を見ている。ここでは未設定と、RAPID_CROSSCHECK_MODE の欠落を書く。
# 管理 DB は使わない。書くのは BATS_TEST_TMPDIR だけ。

bats_require_minimum_version 1.5.0

RUN_ID="20260830T113000-JOB001-3f9a1c2e"

setup() {
	LIB_DIR="$(cd "$BATS_TEST_DIRNAME/../../lib" && pwd)"
	export RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR/config"
	export RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts"
	export RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/logs"
	export RAPID_CROSSCHECK_MODE=off
	export GREEN_JOB_MAP_CSV="$RELAY_GATE_CONFIG_DIR/green-job-map.csv"
	unset GREEN_IMPL BLUE_IMPL RELAY_GATE_NOW
	mkdir -p "$RELAY_GATE_CONFIG_DIR" "$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID/green"
	printf '%s\n' "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" \
		"JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60" >"$GREEN_JOB_MAP_CSV"
	SPEC_FILE="$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID/execution-spec.json"
	# 呼び出しの断片(自作の runner の形)。結果を `名前=値` の行で出す
	CALL_SCRIPT="$BATS_TEST_TMPDIR/call.sh"
	printf '%s\n' \
		'set -u' \
		'source "$1/runner-resolve.sh"' \
		'source "$1/runner-spec.sh"' \
		'resolve_execution_target my-runner.sh "$2" JOB001 green 20260830 || { echo "resolve=$RUNNER_RESOLVE_EXIT_CODE"; exit 0; }' \
		'runner_resolve_guard_existing_result "$2" green || { echo "guard=$RUNNER_RESOLVE_EXIT_CODE"; exit 0; }' \
		'status=0' \
		'finalize_execution_spec my-runner.sh "$2" JOB001 green background 20260830 || status=$?' \
		'echo "status=$status exit_code=$RUNNER_SPEC_EXIT_CODE uri=$RUNNER_SPEC_URI"' >"$CALL_SCRIPT"
}

@test "finalize_execution_spec_自slotのGREEN_IMPLが未設定の場合_非0を返してRUNNER_SPEC_EXIT_CODEが2でexecution-spec_jsonを作らないこと" {
	# Act
	run --separate-stderr bash "$CALL_SCRIPT" "$LIB_DIR" "$RUN_ID"

	# Assert
	[ -z "$stderr" ]
	[[ "$output" =~ ^status=[1-9][0-9]*\ exit_code=2\ uri=$ ]]
	[ "$(cat "$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID/green/exitcode.txt")" = "2" ]
	[ ! -e "$SPEC_FILE" ]
}

@test "finalize_execution_spec_RAPID_CROSSCHECK_MODEが未設定の場合_非0を返してRUNNER_SPEC_EXIT_CODEが2でexecution-spec_jsonを作らないこと" {
	# Arrange
	unset RAPID_CROSSCHECK_MODE

	# Act
	GREEN_IMPL=green-1.4.0 run --separate-stderr bash "$CALL_SCRIPT" "$LIB_DIR" "$RUN_ID"

	# Assert
	[ -z "$stderr" ]
	[[ "$output" =~ ^status=[1-9][0-9]*\ exit_code=2\ uri=$ ]]
	[ "$(cat "$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID/green/exitcode.txt")" = "2" ]
	[ ! -e "$SPEC_FILE" ]
}
