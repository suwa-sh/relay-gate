#!/usr/bin/env bats
# domain/rapid_run.sh の単体テスト。
# 出典: cli-command-contract.yaml shared_rules.run_id・shared_rules.compare_tool_exit_code

setup() {
	source "$BATS_TEST_DIRNAME/../../src/domain/rapid_run.sh"
}

@test "終了コード_境目の値の場合_0から255の整数だけが正しいこと" {
	local value
	for value in 0 000 7 255; do
		rapid_run_is_exit_code "$value"
	done
	for value in "" 256 0255 -1 1.0 " 1" abc; do
		! rapid_run_is_exit_code "$value" || return 1
	done
}

@test "終了コード_先頭が0の場合_8進数として読まないこと" {
	rapid_run_status 08
	[ "$RAPID_RUN_STATUS" = FAILED ]
	rapid_run_status 000
	[ "$RAPID_RUN_STATUS" = SUCCEEDED ]
}

@test "run_idとjob_id_形式に合わない場合_正しくないこと" {
	rapid_run_is_run_id 20260830T113000-JOB-1_a-3f9a1c2e
	rapid_run_is_job_id JOB-1_a
	local value
	for value in 20260830T113000-JOB001-3F9A1C2E 20260830-JOB001-3f9a1c2e ../20260830T113000-JOB001-3f9a1c2e 20260830T113000--3f9a1c2; do
		! rapid_run_is_run_id "$value" || return 1
	done
	for value in "" "JOB 1" 'JOB;1' $'JOB1\n' ジョブ; do
		! rapid_run_is_job_id "$value" || return 1
	done
}
