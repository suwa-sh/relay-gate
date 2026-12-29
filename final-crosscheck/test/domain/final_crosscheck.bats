#!/usr/bin/env bats
# domain/final_crosscheck.sh の単体テスト。
# 出典: cli-command-contract.yaml shared_rules.final_crosscheck_id・compare_tool_exit_code・state_codes

setup() {
	source "$BATS_TEST_DIRNAME/../../src/domain/final_crosscheck.sh"
}

@test "識別子_乱数が8桁の16進数の場合_日時と乱数をつなぐこと" {
	final_crosscheck_build_id 20260830T210000 7b2c9e1f
	[ "$FINAL_CROSSCHECK_ID" = 20260830T210000-final-7b2c9e1f ]
}

@test "識別子_乱数の形が違う場合_作らないこと" {
	local random
	for random in '' 7b2c9e1 7b2c9e1f0 7B2C9E1F 'zzzzzzzz'; do
		! final_crosscheck_build_id 20260830T210000 "$random" || return 1
	done
	[ -z "$FINAL_CROSSCHECK_ID" ]
}

@test "終わった状態_各状態の場合_終端の3つだけが真であること" {
	local status
	for status in SUCCEEDED FAILED ABORTED; do
		final_crosscheck_is_terminal "$status"
	done
	for status in REQUESTED CLAIMED RUNNING ''; do
		! final_crosscheck_is_terminal "$status" || return 1
	done
}

@test "状態_比較ツールの終了コードの場合_0だけがSUCCEEDEDであること" {
	local code
	final_crosscheck_status 0
	[ "$FINAL_CROSSCHECK_STATUS" = SUCCEEDED ]
	for code in 1 3 6 255; do
		final_crosscheck_status "$code"
		[ "$FINAL_CROSSCHECK_STATUS" = FAILED ]
	done
}

@test "終了コードの範囲_境界の値の場合_0から255だけを認めること" {
	local value
	for value in 0 3 255; do
		final_crosscheck_is_exit_code "$value"
	done
	for value in 256 -1 1000 '' 3a; do
		! final_crosscheck_is_exit_code "$value" || return 1
	done
}
