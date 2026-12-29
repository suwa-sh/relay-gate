#!/usr/bin/env bats
# domain/hang_judgement.sh の単体テスト。
# 出典: 見回りの判定 UC tier-ops.md「判定表」、通知 UC tier-ops.md「再通知しない規則」

setup() {
	source "$BATS_TEST_DIRNAME/../../src/domain/relay_gate_clock.sh"
	source "$BATS_TEST_DIRNAME/../../src/domain/hang_judgement.sh"
}

@test "経過時間_1分に満たない場合と時計が戻った場合_切り捨てと0であること" {
	hang_judgement_elapsed 1000 881
	[ "$HANG_ELAPSED_MINUTES" -eq 1 ]
	hang_judgement_elapsed 1000 5000
	[ "$HANG_ELAPSED_MINUTES" -eq 0 ]
}

@test "backgroundの判定_成果物の組み合わせごとの場合_判定表のとおりであること" {
	local exit_code outcome aborted elapsed expected
	while read -r exit_code outcome aborted elapsed expected; do
		hang_judgement_background "$exit_code" "${outcome#-}" "$aborted" "$elapsed" 60
		[ "$HANG_JUDGEMENT" = "$expected" ] || {
			echo "$exit_code $outcome $aborted $elapsed: $HANG_JUDGEMENT"
			return 1
		}
	done <<-'TABLE'
		none - false 60 MONITORING
		none - false 61 HANG_SUSPECTED
		none - true 61 COMPLETED
		0 - false 61 COMPLETED
		0 - true 61 COMPLETED
		1 - false 1 EXEC_ERROR
		143 - true 1 EXEC_ERROR
		abc - false 1 EXEC_ERROR
		6 result-unknown false 1 EXEC_ERROR
		none stop-unconfirmed false 1 EXEC_ERROR
		6 result-unknown true 1 COMPLETED
	TABLE
}

@test "再通知_いまの状態と判定の組み合わせの場合_新しい状態だけを知らせること" {
	hang_judgement_should_alert HANG_SUSPECTED_NOTIFIED MONITORING
	hang_judgement_should_alert EXEC_ERROR_NOTIFIED HANG_SUSPECTED_NOTIFIED
	! hang_judgement_should_alert HANG_SUSPECTED_NOTIFIED HANG_SUSPECTED_NOTIFIED || false
	! hang_judgement_should_alert HANG_SUSPECTED_NOTIFIED EXEC_ERROR_NOTIFIED || false
	! hang_judgement_should_alert EXEC_ERROR_NOTIFIED COMPLETED || false
	! hang_judgement_should_alert "" MONITORING || false
}

@test "run_idの日時_ローカルタイムゾーンの場合_その時刻のepoch秒であること" {
	local zone
	for zone in UTC Asia/Tokyo America/New_York Asia/Kolkata; do
		export TZ="$zone"
		hang_judgement_run_id_epoch 20260830T113000-JOB001-3f9a1c2e
		[ "$HANG_RUN_ID_EPOCH" -eq "$(date -d '2026-08-30 11:30:00' +%s)" ]
	done
	! hang_judgement_run_id_epoch 20261330T113000-JOB001-3f9a1c2e || false
}
