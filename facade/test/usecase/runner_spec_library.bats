#!/usr/bin/env bats
# shellcheck disable=SC2016  # 呼び出しの断片は、別の bash プロセスで展開する文字列として書く
# UC 43850d68 × tier-facade: 共通ライブラリ lib/runner-spec.sh(usecase FinalizeExecutionSpecCommand)の単体テスト。
# 自作の runner と同じく lib/runner-resolve.sh と lib/runner-spec.sh を source し、標準の slot runner と同じ順
# (resolve_execution_target → runner_resolve_guard_existing_result → finalize_execution_spec)で関数を呼ぶ。
# 関数の名前・引数・結果の受け取り方は CLI 契約 runner IF の standard_runner.runner_spec_library のとおり。
# 仕様: tier-facade.md「出力契約」(終了コード 0 = 保存完了 または 自 slot 節が既存 / 2 / 6)「UC ロジック」。
# 管理 DB は使わない(RAPID_CROSSCHECK_MODE=off)。書くのは BATS_TEST_TMPDIR だけ。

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

@test "finalize_execution_spec_自slotの節が無い場合_0を返してRUNNER_SPEC_URIに保存先を載せること" {
	# Act
	GREEN_IMPL=green-1.4.0 run --separate-stderr bash "$CALL_SCRIPT" "$LIB_DIR" "$RUN_ID"

	# Assert
	[ "$status" -eq 0 ]
	[ -z "$stderr" ]
	[ "$output" = "status=0 exit_code= uri=$SPEC_FILE" ]
	grep -qE '"impl_version": "green-1.4.0"' "$SPEC_FILE"
}

@test "finalize_execution_spec_自slotの節が既にある場合_0を返してファイルを書き直さないこと" {
	# Arrange
	GREEN_IMPL=green-1.4.0 bash "$CALL_SCRIPT" "$LIB_DIR" "$RUN_ID" >/dev/null
	local before
	before="$(ls -li "$SPEC_FILE")"

	# Act
	GREEN_IMPL=green-9.9.9 run --separate-stderr bash "$CALL_SCRIPT" "$LIB_DIR" "$RUN_ID"

	# Assert
	[ "$output" = "status=0 exit_code= uri=$SPEC_FILE" ]
	[ "$(ls -li "$SPEC_FILE")" = "$before" ]
	run ! grep -qF "green-9.9.9" "$SPEC_FILE"
}

@test "finalize_execution_spec_自slotのGREEN_IMPLが空の場合_非0を返してRUNNER_SPEC_EXIT_CODEが2であること" {
	# Act
	GREEN_IMPL="" run --separate-stderr bash "$CALL_SCRIPT" "$LIB_DIR" "$RUN_ID"

	# Assert
	[[ "$output" =~ ^status=[1-9][0-9]*\ exit_code=2\ uri=$ ]]
	[ "$(cat "$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID/green/exitcode.txt")" = "2" ]
	[ ! -e "$SPEC_FILE" ]
}

@test "finalize_execution_spec_書き込みに失敗した場合_非0を返してRUNNER_SPEC_EXIT_CODEが6であること" {
	# Arrange
	chmod 0555 "$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID"

	# Act
	GREEN_IMPL=green-1.4.0 run --separate-stderr bash "$CALL_SCRIPT" "$LIB_DIR" "$RUN_ID"
	chmod 0755 "$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID"

	# Assert
	[[ "$output" =~ ^status=[1-9][0-9]*\ exit_code=6\ uri=$ ]]
	[ "$(cat "$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID/green/exitcode.txt")" = "6" ]
}

@test "runner-spec_sh_sourceした場合_何も出力せずsetのオプションとtrapを変えないこと" {
	# Act
	run --separate-stderr bash -c 'set -u; trap "echo t" USR1; before="$-|$(trap -p)"; source "$1/runner-spec.sh"; [ "$before" = "$-|$(trap -p)" ] && echo same' _ "$LIB_DIR"

	# Assert
	[ "$status" -eq 0 ]
	[ "$output" = "same" ]
	[ -z "$stderr" ]
}

@test "runner-spec_sh_解決の後にsourceした場合_解決の結果を消さないこと" {
	# Act
	GREEN_IMPL=green-1.4.0 run --separate-stderr bash -c 'source "$1/runner-resolve.sh"; resolve_execution_target my-runner.sh "$2" JOB001 green; source "$1/runner-spec.sh"; echo "host=$EXECUTION_TARGET_HOST"' _ "$LIB_DIR" "$RUN_ID"

	# Assert
	[ "$output" = "host=host-green-01" ]
}
