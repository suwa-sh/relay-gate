#!/usr/bin/env bats
# shellcheck disable=SC2016  # 呼び出しの断片は、別の bash プロセスで展開する文字列として書く
# UC 43850d68 × tier-facade: 共通ライブラリ lib/runner-spec.sh の保存の入口 finalize_execution_spec が、6 で終える値を知らせることの単体テスト
# (2026-12-15 の仕様の反映で、契約が新しく約束した点を実測で確かめる)。
# 仕様: CLI 契約 runner IF の standard_runner.runner_spec_library の on_failure(6 = 書き込みの失敗。lock 取得のタイムアウトを含む /
#       2 を報告する Runner Result の書き込み自体に失敗したときは 6)/ tier-facade.md「出力契約」の終了コード 6。
# lock の再試行の上限は、待つ時間を作らないために 1 回へ下げる(上限そのものの値は確かめない)。
# 時間を確かめるテスト、大きな入力のテストは書かない。管理 DB は使わない。書くのは BATS_TEST_TMPDIR だけ。

bats_require_minimum_version 1.5.0

RUN_ID="20260830T113000-JOB001-3f9a1c2e"

setup() {
	LIB_DIR="$(cd "$BATS_TEST_DIRNAME/../../lib" && pwd)"
	export RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR/config"
	export RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts"
	export RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/logs"
	export RAPID_CROSSCHECK_MODE=off
	export GREEN_IMPL=green-1.4.0
	export GREEN_JOB_MAP_CSV="$RELAY_GATE_CONFIG_DIR/green-job-map.csv"
	unset BLUE_IMPL RELAY_GATE_NOW
	RUN_DIR="$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID"
	ROLE_DIR="$RUN_DIR/green"
	mkdir -p "$RELAY_GATE_CONFIG_DIR" "$ROLE_DIR"
	printf '%s\n' "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" \
		"JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60" >"$GREEN_JOB_MAP_CSV"
	SPEC_FILE="$RUN_DIR/execution-spec.json"
	# 呼び出しの断片(自作の runner の形)。lock を待つ上限だけを 0 秒に下げる。結果を `名前=値` の行で出す
	CALL_SCRIPT="$BATS_TEST_TMPDIR/call.sh"
	printf '%s\n' \
		'set -u' \
		'source "$1/runner-resolve.sh"' \
		'source "$1/runner-spec.sh"' \
		'EXECUTION_SPEC_LOCK_WAIT_SEC=0' \
		'resolve_execution_target my-runner.sh "$2" JOB001 green 20260830 || { echo "resolve=$RUNNER_RESOLVE_EXIT_CODE"; exit 0; }' \
		'runner_resolve_guard_existing_result "$2" green || { echo "guard=$RUNNER_RESOLVE_EXIT_CODE"; exit 0; }' \
		'status=0' \
		'finalize_execution_spec my-runner.sh "$2" JOB001 green background 20260830 || status=$?' \
		'echo "status=$status exit_code=$RUNNER_SPEC_EXIT_CODE"' >"$CALL_SCRIPT"
}

teardown() {
	[ -z "${HOLDER:-}" ] || kill "$HOLDER" 2>/dev/null || true
	chmod 0755 "$ROLE_DIR" 2>/dev/null || true
}

@test "finalize_execution_spec_他のrunnerがlockを持ち続けて取得がタイムアウトした場合_非0を返してRUNNER_SPEC_EXIT_CODEが6でwrite_failedを書くこと" {
	# Arrange(別のプロセスが lock を持ち続ける)
	flock -x "$RUN_DIR/execution-spec.lock" sleep 30 &
	HOLDER=$!
	local i
	for ((i = 0; i < 100; i++)); do
		flock -n "$RUN_DIR/execution-spec.lock" true || break
		sleep 0.1
	done

	# Act
	run --separate-stderr bash "$CALL_SCRIPT" "$LIB_DIR" "$RUN_ID"

	# Assert(他の runner の lock はそのまま)
	[ -z "$stderr" ]
	[[ "$output" =~ ^status=[1-9][0-9]*\ exit_code=6$ ]]
	[ "$(cat "$ROLE_DIR/exitcode.txt")" = "6" ]
	[ "$(cat "$ROLE_DIR/stderr.log")" = "error: execution-spec write failed run_id=$RUN_ID role=green path=$SPEC_FILE" ]
	run ! flock -n "$RUN_DIR/execution-spec.lock" true
	[ ! -e "$SPEC_FILE" ]
}

@test "finalize_execution_spec_2を報告するRunner_Resultを書けない場合_非0を返してRUNNER_SPEC_EXIT_CODEが6であること" {
	# Arrange(RAPID_CROSSCHECK_MODE が列挙外で 2 を報告する回に、role ディレクトリへ書けない)
	export RAPID_CROSSCHECK_MODE=maybe
	chmod 0555 "$ROLE_DIR"

	# Act
	run --separate-stderr bash "$CALL_SCRIPT" "$LIB_DIR" "$RUN_ID"

	# Assert
	[ -z "$stderr" ]
	[[ "$output" =~ ^status=[1-9][0-9]*\ exit_code=6$ ]]
	[ ! -e "$ROLE_DIR/exitcode.txt" ]
	grep -q " ERROR runner result write failed run_id=$RUN_ID role=green" "$RELAY_GATE_LOG_DIR/my-runner.sh.log"
	[ ! -e "$SPEC_FILE" ]
}
