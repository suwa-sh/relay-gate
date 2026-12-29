#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
# background-rerun.sh / run-lineage.sh / hang-detect-trend.sh の統合テスト(実プロセス・実ファイル)。features の Scenario に無い境目だけを見る。
# 出典: cli-command-contract.yaml commands の 3 つのコマンド。管理 DB を使う動きは tier BDD が見る。

setup() {
	BIN="$BATS_TEST_DIRNAME/../../bin"
	export RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/var" RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR/config" RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/log"
	export RELAY_GATE_HOME="$BATS_TEST_TMPDIR/home"
	export TZ=UTC RELAY_GATE_NOW=2026-08-30T12:45:00Z
	RUN=20260830T113000-JOB001-3f9a1c2e
	RUN_DIR="$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN"
	mkdir -p "$RUN_DIR/green" "$RELAY_GATE_CONFIG_DIR" "$RELAY_GATE_HOME"
	printf 'RAPID_CROSSCHECK_MODE=off\nGREEN_RUNNER=./runner.sh\n' >"$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	# 起動されたことだけを残す runner
	printf '#!/bin/sh\necho "$2" >>"$0.started"\n' >"$RELAY_GATE_CONFIG_DIR/runner.sh"
	chmod 755 "$RELAY_GATE_CONFIG_DIR/runner.sh"
	printf '{"run_id":"%s","parent_run_id":null,"job_id":"JOB001","params":[],"rapid_crosscheck_mode":"off","slots":{"green":{"mode":"background","host":null,"user":null,"script":"/s","work_dir":"/w","fixed_params":[],"hang_detect_limit_minutes":60,"impl_version":"v1"}}}\n' \
		"$RUN" >"$RUN_DIR/execution-spec.json"
	echo 2026-08-30T11:30:05Z >"$RUN_DIR/green/started-at.txt"
	echo 1 >"$RUN_DIR/green/exitcode.txt"
}

teardown() {
	chmod 755 "$RUN_DIR/green"
}

# 引数: 期待する終了コード 期待する標準エラーの 1 行目 コマンド 引数...
assert_error() {
	local expected="$1" message="$2"
	shift 2
	run --separate-stderr "$BIN/$1.sh" "${@:2}"
	[ "$status" -eq "$expected" ] && [ "${stderr%%$'\n'*}" = "$message" ] && [ -z "$output" ] || {
		echo "status=$status" "$output" "$stderr"
		return 1
	}
}

@test "3つのコマンド_引数の誤りの場合_終了コード2で何も作らないこと" {
	assert_error 2 "error: option required option=--source-run-id" background-rerun --role green
	assert_error 2 "error: option required option=--role" background-rerun --source-run-id "$RUN"
	assert_error 2 "error: invalid value option=--role value=final-crosscheck" background-rerun --source-run-id "$RUN" --role final-crosscheck
	assert_error 2 "error: invalid value option=--source-run-id value=../$RUN" background-rerun --source-run-id "../$RUN" --role green
	assert_error 2 "error: unknown option option=--yes" background-rerun --yes
	assert_error 2 "error: option required option=--run-id" run-lineage
	assert_error 2 "error: invalid value option=--limit value=0" run-lineage --run-id "$RUN" --limit 0
	assert_error 2 "error: invalid value option=--job-id value=JOB'1" hang-detect-trend --job-id "JOB'1"
	assert_error 2 "error: invalid value option=--since value=2026-02-30T00:00:00" hang-detect-trend --since 2026-02-30T00:00:00
	[ "$(ls "$RELAY_GATE_ARTIFACT_ROOT/facade")" = "$RUN" ]
}

@test "background-rerun_起動スクリプトの設定の誤りの場合_終了コード2で起動しないこと" {
	local env="$RELAY_GATE_HOME/relay-gate.env"
	echo LAUNCH_WITH=ssh >"$env"
	assert_error 2 "error: invalid value key=LAUNCH_WITH value=ssh" background-rerun --source-run-id "$RUN" --role green
	printf 'LAUNCH_WITH=podman\nRELAY_GATE_IMAGE=relay-gate:1\n' >"$env"
	assert_error 2 "error: missing key key=JOB_IMAGE path: $env" background-rerun --source-run-id "$RUN" --role green
	printf 'LAUNCH_WITH=podman\nRELAY_GATE_IMAGE=relay-gate:1\nJOB_IMAGE=job:1\nCONTAINER_ARGS_FILE=/no/such/args\n' >"$env"
	assert_error 2 "error: config file not found path: /no/such/args" background-rerun --source-run-id "$RUN" --role green
	[ "$(ls "$RELAY_GATE_ARTIFACT_ROOT/facade")" = "$RUN" ]
}

@test "background-rerun_成功した場合_元のslotにリラン先の番号が残りもう一度行うと置き換わること" {
	local first second
	run --separate-stderr "$BIN/background-rerun.sh" --source-run-id "$RUN" --role green
	[ "$status" -eq 0 ]
	first="$(sed -n 's/^run_id=//p' <<<"$output")"
	[ "$(cat "$RUN_DIR/green/rerun-run-id.txt")" = "$first" ]
	run --separate-stderr "$BIN/background-rerun.sh" --source-run-id "$RUN" --role green
	[ "$status" -eq 0 ]
	second="$(sed -n 's/^run_id=//p' <<<"$output")"
	[ "$first" != "$second" ]
	[ "$(cat "$RUN_DIR/green/rerun-run-id.txt")" = "$second" ]
	[ "$(stat -c %a "$RELAY_GATE_ARTIFACT_ROOT/facade/$second/execution-spec.json")" = 640 ]
}

@test "background-rerun_元のslotに書けない場合_WARNを残してリランを続けること" {
	[ "$(id -u)" -ne 0 ]
	chmod 555 "$RUN_DIR/green"
	run --separate-stderr "$BIN/background-rerun.sh" --source-run-id "$RUN" --role green
	[ "$status" -eq 0 ]
	grep -q " WARN rerun link is not saved source_run_id=$RUN role=green " "$RELAY_GATE_LOG_DIR/background-rerun.sh.log"
}
