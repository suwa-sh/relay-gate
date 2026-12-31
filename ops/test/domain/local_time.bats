#!/usr/bin/env bats
# domain/local_time.sh の単体テスト。
# 出典: cli-command-contract.yaml conventions.datetime

setup() {
	source "$BATS_TEST_DIRNAME/../../src/domain/relay_gate_clock.sh"
	source "$BATS_TEST_DIRNAME/../../src/domain/local_time.sh"
}

@test "ローカル時刻_タイムゾーンごとの場合_その時刻のepoch秒であること" {
	local zone
	for zone in UTC Asia/Tokyo America/New_York Asia/Kolkata; do
		export TZ="$zone"
		local_time_epoch 20260830T113000-JOB001-3f9a1c2e
		[ "$LOCAL_TIME_EPOCH" -eq "$(date -d '2026-08-30 11:30:00' +%s)" ]
	done
	! local_time_epoch 20261330T113000-JOB001-3f9a1c2e || false
}
