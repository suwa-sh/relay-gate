#!/usr/bin/env bats
# domain/hang_judgement.sh の単体テスト。
# 出典: 見回りの判定 UC tier-ops.md「判定表」、通知 UC tier-ops.md「再通知しない規則」

setup() {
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

@test "依頼の判定_状態と経過時間の組み合わせの場合_判定表のとおりであること" {
	local status elapsed expected
	while read -r status elapsed expected; do
		hang_judgement_request "$status" "$elapsed" 60
		[ "$HANG_JUDGEMENT" = "$expected" ] || {
			echo "$status $elapsed: $HANG_JUDGEMENT"
			return 1
		}
	done <<-'TABLE'
		REQUESTED 600 MONITORING
		CLAIMED 600 MONITORING
		RUNNING 60 MONITORING
		RUNNING 61 HANG_SUSPECTED
		SUCCEEDED 600 COMPLETED
		FAILED 1 COMPARE_ERROR
		ABORTED 600 COMPLETED
	TABLE
}
