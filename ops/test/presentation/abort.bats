#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
# abort-*.sh の統合テスト(実プロセス・実ファイル)。features の Scenario に無い境目だけを見る。
# 出典: cli-command-contract.yaml commands の 4 つの abort-*.sh・shared_rules.stop_processing

setup() {
	BIN="$BATS_TEST_DIRNAME/../../bin"
	export RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/var" RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR/config" RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/log"
	export TZ=UTC RELAY_GATE_NOW=2026-08-30T12:40:00Z
	RUN=20260830T113000-JOB001-3f9a1c2e
	RUN_DIR="$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN"
	mkdir -p "$RUN_DIR/blue" "$RUN_DIR/green" "$RELAY_GATE_CONFIG_DIR"
	echo RAPID_CROSSCHECK_MODE=off >"$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	echo STOP_TIMEOUT_SEC=1 >"$RELAY_GATE_CONFIG_DIR/job-runtime.env"
	echo 2026-08-30T11:30:05Z >"$RUN_DIR/blue/started-at.txt"
	spec background
	STARTED_PID=""
}

teardown() {
	chmod 755 "$RUN_DIR/blue"
	[ -z "$STARTED_PID" ] || kill -KILL -- "-$STARTED_PID" 2>/dev/null || true
}

# 引数: blue の mode(green は background)
spec() {
	printf '{"run_id":"%s","job_id":"JOB001","slots":{"blue":{"mode":"%s","host":null,"user":null},"green":{"mode":"background","host":null,"user":null}}}' \
		"$RUN" "$1" >"$RUN_DIR/execution-spec.json"
}

# 引数: 期待する終了コード 期待する標準エラー role 引数...
assert_abort() {
	local expected="$1" message="$2" role="$3"
	shift 3
	run --separate-stderr "$BIN/abort-$role.sh" "$@"
	[ "$status" -eq "$expected" ] && [ "$stderr" = "$message" ] || {
		echo "status=$status" "$output" "$stderr"
		return 1
	}
}

# blue の実装の代わりを動かし、記録を残す。引数: sh の本文
start_blue() {
	setsid sh -c "$1" >/dev/null 2>&1 3>&- &
	STARTED_PID=$!
	sleep 0.3
	echo "$STARTED_PID $(cut -d' ' -f22 "/proc/$STARTED_PID/stat") $(cat /proc/sys/kernel/hostname) $(cat /proc/sys/kernel/random/boot_id) $(readlink /proc/self/ns/pid) no" \
		>"$RUN_DIR/blue/impl-process.txt"
}

# 終わって回収を待つだけのものは、止まったと数える
blue_is_stopped() {
	[[ "$(ps -o stat= -p "$STARTED_PID")" =~ ^(Z.*)?$ ]]
}

@test "abort_引数の誤りの場合_状態を出さずに終了コード2であること" {
	assert_abort 2 "error: unknown option option=--force" blue --run-id "$RUN" --force
	assert_abort 2 "error: unexpected argument value=$RUN" blue "$RUN"
	assert_abort 2 "error: option required option=--run-id" blue --run-id
	assert_abort 2 "error: invalid value option=--run-id value=../$RUN" blue --run-id "../$RUN" --yes
	assert_abort 2 "error: invalid value option=--run-id value=$RUN" final-crosscheck --run-id "$RUN" --yes
	[ -z "$output" ]
}

@test "abort_設定の誤りの場合_止めずに終了コード2であること" {
	echo RAPID_CROSSCHECK_MODE=background >"$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	assert_abort 2 "error: config file not found path: $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env" blue --run-id "$RUN" --yes
	echo OTHER=1 >"$RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env"
	assert_abort 2 "error: option required option=RAPID_DB_CONN_REF path: $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env" rapid-crosscheck --run-id "$RUN" --yes
	[ ! -e "$RUN_DIR/blue/stop-requested.txt" ]
}

@test "abort_execution-specを読めない場合_終了コード6であること" {
	echo '{' >"$RUN_DIR/execution-spec.json"
	assert_abort 6 "error: execution-spec is not readable run_id=$RUN path: $RUN_DIR/execution-spec.json" blue --run-id "$RUN" --yes
}

@test "abort_実装がTERMで終わらない場合_KILLで止めて中止を記録すること" {
	start_blue "trap '' TERM; while :; do sleep 0.1; done"
	assert_abort 0 "" blue --run-id "$RUN" --yes
	blue_is_stopped
	[ "$(cat "$RUN_DIR/blue/aborted.txt")" = 2026-08-30T12:40:00Z ]
}

@test "abort_停止未確認のslotへの再実行の場合_運用者の確認で中止を記録すること" {
	echo stop-unconfirmed >"$RUN_DIR/blue/outcome.txt"
	echo 6 >"$RUN_DIR/blue/exitcode.txt"
	assert_abort 0 "" blue --run-id "$RUN" --yes
	[ "${lines[4]}" = status=RUNNING ]
	[ -e "$RUN_DIR/blue/aborted.txt" ]
	grep -q "WARN implementation stop is confirmed by operator" "$RELAY_GATE_LOG_DIR/abort-blue.sh.log"
	assert_abort 3 "error: run is not abortable run_id=$RUN role=blue mode=background status=ABORTED" blue --run-id "$RUN" --yes
}

@test "abort_中止の印を書けない場合_終了コード6であること" {
	[ "$(id -u)" -ne 0 ] || {
		echo "environment: run the tests as a non-root user"
		return 1
	}
	start_blue "sleep 600"
	chmod 555 "$RUN_DIR/blue"
	assert_abort 6 "error: aborted.txt is not saved run_id=$RUN role=blue path: $RUN_DIR/blue/aborted.txt" blue --run-id "$RUN" --yes
	blue_is_stopped
}

@test "abort_foregroundの中止でbackgroundが未開始の場合_始めさせない印を残すこと" {
	spec foreground
	start_blue "sleep 600"
	assert_abort 0 "" blue --run-id "$RUN" --yes
	[ -e "$RUN_DIR/green/stop-requested.txt" ]
	[ ! -e "$RUN_DIR/green/aborted.txt" ]
}

@test "abort_helpの場合_使い方を出して終了コード0であること" {
	local role
	for role in blue green rapid-crosscheck final-crosscheck; do
		run "$BIN/abort-$role.sh" --help
		[ "$status" -eq 0 ]
		[ "${lines[0]}" = "usage: abort-$role.sh --run-id <id> [--yes] [--verbose] [--help]" ]
	done
}
