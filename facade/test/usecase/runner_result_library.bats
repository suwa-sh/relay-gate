#!/usr/bin/env bats
# shellcheck disable=SC2016  # 自作の runner の本文は展開させずに渡す
# UC 5ebe8db7 × tier-facade: 共通ライブラリ lib/runner-result.sh を、自作の runner と同じく別の bash プロセスで source して呼ぶ単体テスト。
# 呼び方(execute_implementation / restore_execution_target の引数と結果の受け取り方)は契約にまだ定めが無く
# (cli-command-contract.yaml standard_runner.custom_runner)、標準の slot runner が使う形を確かめる(前提は AssumptionRecord に記録)。
# SSH は実ホストへ接続しない(ここではローカル実行と、ssh を起動できない場合だけを扱う)。

bats_require_minimum_version 1.5.0

RUN_ID="20260830T113000-JOB001-3f9a1c2e"

setup() {
	HOME_DIR="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
	CONFIG_DIR="$BATS_TEST_TMPDIR/config"
	ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts"
	LOG_DIR="$BATS_TEST_TMPDIR/logs"
	WORK_DIR="$BATS_TEST_TMPDIR/work"
	IMPL="$BATS_TEST_TMPDIR/job001.sh"
	CUSTOM="$BATS_TEST_TMPDIR/my-runner.sh"
	mkdir -p "$CONFIG_DIR" "$ARTIFACT_ROOT" "$LOG_DIR" "$WORK_DIR"
	printf '%s\n' '#!/usr/bin/env bash' 'echo "args=$*"' 'exit 4' >"$IMPL"
	chmod +x "$IMPL"
}

# 自作の runner: 3 つの共通ライブラリを source し、標準の slot runner と同じ順で関数を呼ぶ。結果は `名前=値` の行で出す
write_custom_runner() {
	{
		printf '%s\n' '#!/usr/bin/env bash' 'set -u' 'lib="$1"; shift'
		printf '%s\n' 'before="$(set +o)"' 'source "$lib/runner-resolve.sh"' 'source "$lib/runner-spec.sh"' 'source "$lib/runner-result.sh"'
		printf '%s\n' '[ "$before" = "$(set +o)" ] && echo options_kept=true'
		printf '%s\n' "$@"
		printf '%s\n' 'resolve_execution_target my-runner.sh "$1" JOB001 green a || { echo "resolve_exit=$RUNNER_RESOLVE_EXIT_CODE"; exit 0; }'
		printf '%s\n' 'runner_resolve_guard_existing_result "$1" green || { echo "guard_exit=$RUNNER_RESOLVE_EXIT_CODE"; exit 0; }'
		printf '%s\n' 'finalize_execution_spec my-runner.sh "$1" JOB001 green background a || { echo "spec_exit=$RUNNER_SPEC_EXIT_CODE"; exit 0; }'
		printf '%s\n' 'status=0' 'execute_implementation my-runner.sh "$1" green background || status=$?'
		printf '%s\n' 'echo "status=$status"' 'echo "exit_code=$RUNNER_RESULT_EXIT_CODE"'
	} >"$CUSTOM"
}

run_custom_runner() {
	run --separate-stderr env -i PATH="$PATH" RELAY_GATE_CONFIG_DIR="$CONFIG_DIR" RELAY_GATE_ARTIFACT_ROOT="$ARTIFACT_ROOT" \
		RELAY_GATE_LOG_DIR="$LOG_DIR" RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 bash "$CUSTOM" "$HOME_DIR/lib" "$RUN_ID"
}

@test "execute_implementation_解決と保存の後に呼んだ場合_戻り値0で実装の終了コードをRUNNER_RESULT_EXIT_CODEに載せ何も出力しないこと" {
	# Arrange(ローカル実行の行。固定引数 p1 と PARAM a)
	printf '%s\n' "job_id,work_dir,script,fixed_params,hang_detect_limit_minutes" "JOB001,$WORK_DIR,$IMPL,\"[\"\"p1\"\"]\",0" >"$CONFIG_DIR/green-job-map.csv"
	write_custom_runner

	# Act
	run_custom_runner

	# Assert(実装の終了コードが 0 でなくても、3 ファイルを公開できたので関数の戻り値は 0)
	[ "$status" -eq 0 ]
	[ -z "$stderr" ]
	[ "$output" = "options_kept=true
status=0
exit_code=4" ]
	local dir="$ARTIFACT_ROOT/facade/$RUN_ID/green"
	[ "$(cat "$dir/exitcode.txt")" = "4" ]
	[ "$(cat "$dir/stdout.log")" = "args=p1 a" ]
	grep -qE "^my-runner\.sh $RUN_ID [0-9T:-]+ INFO runner result published run_id=$RUN_ID role=green exit_code=4 status=FAILED\$" "$LOG_DIR/my-runner.sh.log"
}

@test "execute_implementation_SSH実行の行でsshを起動できない場合_実装を実行していないので戻り値が0以外でexitcode_txtとRUNNER_RESULT_EXIT_CODEが6でstderr_logに原因を足すこと" {
	# Arrange(ssh のコマンド名を、PATH に無い名前へ差し替える)
	printf '%s\n' "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" "JOB001,host-green-01,batch,$WORK_DIR,$IMPL,[],60" >"$CONFIG_DIR/green-job-map.csv"
	write_custom_runner 'SSH_ADAPTER_COMMAND=relay-gate-test-no-such-ssh'

	# Act
	run_custom_runner

	# Assert
	[ "$status" -eq 0 ]
	[ -z "$stderr" ]
	[ "$output" = "options_kept=true
status=1
exit_code=6" ]
	local dir="$ARTIFACT_ROOT/facade/$RUN_ID/green"
	[ "$(cat "$dir/exitcode.txt")" = "6" ]
	[ "$(cat "$dir/stderr.log")" = "error: ssh failed host=host-green-01 user=batch exit_code=6" ]
}

@test "execute_implementation_Runner Resultを揃えられない場合_戻り値が0以外でRUNNER_RESULT_EXIT_CODEが6であること" {
	# Arrange(stderr.log の一時ファイルの名前にディレクトリがある)
	printf '%s\n' "job_id,work_dir,script,fixed_params,hang_detect_limit_minutes" "JOB001,$WORK_DIR,$IMPL,[],0" >"$CONFIG_DIR/green-job-map.csv"
	mkdir -p "$ARTIFACT_ROOT/facade/$RUN_ID/green/stderr.log.tmp"
	write_custom_runner

	# Act
	run_custom_runner

	# Assert
	[ "$status" -eq 0 ]
	[ "$output" = "options_kept=true
status=6
exit_code=6" ]
	[ ! -e "$ARTIFACT_ROOT/facade/$RUN_ID/green/exitcode.txt" ]
}
