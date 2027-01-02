#!/usr/bin/env bats
# bin/facade.sh --only background の「検証側の順番」の統合テスト(実プロセス・実ファイル)。
# 出典: cli-command-contract.yaml shared_rules.background_order / config_files の job-runtime.env
# runner は、呼ばれたことを残して終わるスタブ。前の実行は、記録のファイルだけを置いて作る。

bats_require_minimum_version 1.5.0

setup() {
	FACADE="$BATS_TEST_DIRNAME/../../bin/facade.sh"
	export RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR/config" RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts" RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/logs"
	export TZ=UTC RELAY_GATE_NOW=2026-08-30T12:00:00Z
	unset RELAY_GATE_LAUNCHER RELAY_GATE_VERIFICATION
	ROOT="$RELAY_GATE_ARTIFACT_ROOT/facade"
	LOG="$RELAY_GATE_LOG_DIR/facade.sh.log"
	PREV=20260830T113000-LOAD-00000001
	OWN=20260830T115000-SUM-00000009
	GREEN="$ROOT/$OWN/green"
	mkdir -p "$RELAY_GATE_CONFIG_DIR" "$ROOT"
	printf '%s\n' '#!/usr/bin/env bash' '[ "${1:-}" != --help ] || { echo runner-if-version=1; exit 0; }' \
		'echo "$2" >>"$0.invoked"' 'dir="$RELAY_GATE_ARTIFACT_ROOT/facade/$2/$6"' \
		'echo x >"$dir/started-at.txt"; echo 0 >"$dir/exitcode.txt"' >"$BATS_TEST_TMPDIR/runner.sh"
	chmod +x "$BATS_TEST_TMPDIR/runner.sh"
	INVOKED="$BATS_TEST_TMPDIR/runner.sh.invoked"
	printf '%s\n' BLUE_MODE=foreground BLUE_IMPL=v1 "BLUE_RUNNER=$BATS_TEST_TMPDIR/runner.sh" GREEN_MODE=background \
		GREEN_IMPL=v2 "GREEN_RUNNER=$BATS_TEST_TMPDIR/runner.sh" RAPID_CROSSCHECK_MODE=off >"$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	echo BACKGROUND_WAIT_LIMIT_SEC=60 >"$RELAY_GATE_CONFIG_DIR/job-runtime.env"
	# 前の実行(11:30 に始まり、本番は 11:40 に終わった)と、自分の本番(11:50 に始まった)
	foreground "$PREV" 11:30 11:40 0
	foreground "$OWN" 11:50 ""
	VERIFY=""
}

teardown() {
	[ -z "$VERIFY" ] || kill "$VERIFY" 2>/dev/null || true
}

# 本番の記録を置く
# 引数: run_id 始まった時刻 終わった時刻(空なら実行中) 終了コード
foreground() {
	mkdir -p "$ROOT/$1/blue" "$ROOT/$1/green"
	echo blue >"$ROOT/$1/running.lock"
	echo x >"$ROOT/$1/blue/started-at.txt"
	touch -d "2026-08-30T$2:00Z" "$ROOT/$1/blue/started-at.txt"
	if [ -n "$3" ]; then
		echo "$4" >"$ROOT/$1/blue/exitcode.txt"
		touch -d "2026-08-30T$3:00Z" "$ROOT/$1/blue/exitcode.txt"
	fi
}

# 検証側の結果を置く
# 引数: run_id 終了コード(空なら実行中)
background() {
	echo x >"$ROOT/$1/green/started-at.txt"
	[ -z "$2" ] || echo "$2" >"$ROOT/$1/green/exitcode.txt"
}

# 自分の検証側をやり直せるように、記録を消す
reset_own() {
	find "$GREEN" -type f -delete
	: >"$INVOKED"
}

verify() {
	"$FACADE" --run-id "$OWN" --only background SUM
}

# 検証の受け持ちを起動し、待ち始めるまで待つ
start_waiting() {
	verify 3>&- &
	VERIFY=$!
	wait_file "$GREEN/waiting.txt"
	[ ! -s "$INVOKED" ]
}

wait_file() {
	local i
	for ((i = 0; i < 100; i++)); do
		[ ! -e "$1" ] || return 0
		sleep 0.1
	done
	return 1
}

@test "検証側の順番_前の検証側が動いている場合_終わるまで始めず待っている相手を残すこと" {
	background "$PREV" ""
	start_waiting
	[ "$(cat "$GREEN/waiting.txt")" = $'limit_sec=60\nrun_id='"$PREV" ]
	sleep 1.5
	[ ! -e "$INVOKED" ]
	echo 0 >"$ROOT/$PREV/green/exitcode.txt"
	wait "$VERIFY"
	[ "$(cat "$INVOKED")" = "$OWN" ]
	[ ! -e "$GREEN/predecessors.txt" ]
}

@test "検証側の順番_本番が重なっていた実行と切り替え前の実行と7日より前の実行の場合_待たないこと" {
	local run
	background "$PREV" 0
	foreground 20260830T114500-OVERLAP-00000002 11:45 11:55 0
	foreground 20260830T114600-RUNNING-00000003 11:46 ""
	foreground 20260823T115959-OLD-00000004 11:30 11:40 0
	for run in 20260830T114500-OVERLAP-00000002 20260830T114600-RUNNING-00000003 20260823T115959-OLD-00000004; do
		background "$run" ""
	done
	mkdir -p "$ROOT/20260830T113100-SWITCHED-00000005/blue"
	cp -pr "$ROOT/$PREV/blue" "$ROOT/20260830T113100-SWITCHED-00000005/green"
	echo green >"$ROOT/20260830T113100-SWITCHED-00000005/running.lock"
	echo x >"$ROOT/20260830T113100-SWITCHED-00000005/blue/started-at.txt"
	verify
	[ "$(cat "$INVOKED")" = "$OWN" ]
	[ ! -e "$GREEN/waiting.txt" ]
}

@test "検証側の順番_前の実行が7日前に始まっていた場合_待つこと" {
	background "$PREV" 0
	foreground 20260823T120000-LONG-00000002 11:30 11:40 0
	background 20260823T120000-LONG-00000002 ""
	start_waiting
}

@test "検証側の順番_記録の時刻が同じ場合_run_idが小さいほうだけを前とすること" {
	background "$PREV" 0
	foreground 20260830T115100-LATER-00000002 11:45 11:50 0
	background 20260830T115100-LATER-00000002 ""
	verify
	[ ! -e "$GREEN/waiting.txt" ]
	reset_own
	foreground 20260830T114900-EARLIER-00000003 11:45 11:50 0
	background 20260830T114900-EARLIER-00000003 ""
	start_waiting
}

@test "検証側の順番_offの場合_待たずに動かすこと" {
	echo BACKGROUND_ORDER=off >"$RELAY_GATE_CONFIG_DIR/job-runtime.env"
	background "$PREV" ""
	verify
	[ "$(cat "$INVOKED")" = "$OWN" ]
}

@test "検証側の順番_前が成功していない場合_動かして記録に残すこと" {
	local kind
	for kind in failed aborted skipped not-started; do
		reset_own
		find "$ROOT/$PREV/green" -type f -delete
		case "$kind" in
		failed) background "$PREV" 9 ;;
		aborted) echo x >"$ROOT/$PREV/green/aborted.txt" ;;
		skipped) echo reason=config >"$ROOT/$PREV/green/skipped.txt" ;;
		not-started) touch -d '1 hour ago' "$ROOT/$PREV/green" ;;
		esac
		verify
		[ "$(cat "$INVOKED")" = "$OWN" ]
		[ "$(cat "$GREEN/predecessors.txt")" = "run_id=$PREV result=$kind" ]
	done
	grep -q ' WARN background starts although predecessors are not succeeded role=green predecessors=1$' "$LOG"
}

@test "検証側の順番_待つ上限を過ぎた場合_動かして記録に残すこと" {
	echo BACKGROUND_WAIT_LIMIT_SEC=1 >"$RELAY_GATE_CONFIG_DIR/job-runtime.env"
	background "$PREV" ""
	verify
	[ "$(cat "$INVOKED")" = "$OWN" ]
	[ "$(cat "$GREEN/predecessors.txt")" = "run_id=$PREV result=timeout" ]
}

@test "検証側の順番_前のやり直しが動いている場合_やり直しの終わりまで待ち成功とみなすこと" {
	local rerun=20260830T114500-LOAD-0000000a
	background "$PREV" 9
	mkdir -p "$ROOT/$rerun/green"
	echo "$rerun" >"$ROOT/$PREV/green/rerun-run-id.txt"
	background "$rerun" ""
	start_waiting
	echo 0 >"$ROOT/$rerun/green/exitcode.txt"
	wait "$VERIFY"
	[ "$(cat "$INVOKED")" = "$OWN" ]
	[ ! -e "$GREEN/predecessors.txt" ]
}

@test "検証側の順番_前の実行に検証側が無い場合_待たずに動かすこと" {
	rmdir "$ROOT/$PREV/green"
	verify
	[ "$(cat "$INVOKED")" = "$OWN" ]
	[ ! -e "$GREEN/waiting.txt" ]
}

@test "検証側の順番_待っている間に停止を求められた場合_始めずに終わること" {
	background "$PREV" ""
	start_waiting
	echo x >"$GREEN/stop-requested.txt"
	wait "$VERIFY"
	[ "$(cat "$GREEN/skipped.txt")" = reason=stopped ]
	[ ! -e "$INVOKED" ]
}
