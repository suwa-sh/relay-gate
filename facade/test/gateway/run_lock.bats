#!/usr/bin/env bats
# gateway/run_lock.sh の単体テスト。出典: cli-command-contract.yaml shared_rules.running_lock

bats_require_minimum_version 1.5.0

setup() {
	# shellcheck source=../../src/gateway/run_lock.sh
	source "$BATS_TEST_DIRNAME/../../src/gateway/run_lock.sh"
	LOCK="$BATS_TEST_TMPDIR/running.lock"
}

@test "run_lock_acquire_取れた場合_roleの行を書き閉じるまで外れないこと" {
	run_lock_acquire "$LOCK" blue
	[ "$(cat "$LOCK")" = blue ]
	run ! run_lock_is_released "$LOCK"
	exec {RUN_LOCK_FD}>&-
	run_lock_is_released "$LOCK"
}

@test "run_lock_acquire_別のファイル記述子が持っている場合_待たずに失敗すること" {
	run_lock_acquire "$LOCK" blue
	run run_lock_acquire "$LOCK" green
	[ "$status" -eq 1 ]
	[ "$(cat "$LOCK")" = blue ]
}

@test "run_lock_is_released_ファイルが無い場合_外れているとみなすこと" {
	run_lock_is_released "$LOCK"
}

@test "run_lock_acquire_ファイルを作れない場合_失敗しメッセージを出さないこと" {
	run run_lock_acquire "$BATS_TEST_TMPDIR/none/running.lock"
	[ "$status" -eq 1 ]
	[ -z "$output" ]
}
