#!/usr/bin/env bats
# UC f0147a84(foreground slot の結果をジョブスケジューラへ中継する)× tier-facade: domain/parallel_run.sh の単体テスト。
# 対象: spec.md「状態遷移一覧」(並行稼働実行 RUNNING → COMPLETED の事前条件)「分岐条件一覧」(速報クロスチェック有効判定)。

bats_require_minimum_version 1.5.0

setup() {
	# shellcheck source=/dev/null
	source "$BATS_TEST_DIRNAME/../../src/domain/feature_flag.sh"
	# shellcheck source=/dev/null
	source "$BATS_TEST_DIRNAME/../../src/domain/parallel_run.sh"
}

@test "parallel_run_completes_on_relay_RAPID_CROSSCHECK_MODEがbackgroundの場合_遷移させること" {
	# Act / Assert
	parallel_run_completes_on_relay background
}

@test "parallel_run_completes_on_relay_RAPID_CROSSCHECK_MODEがforegroundの場合_backgroundと同じく遷移させること" {
	# Act / Assert
	parallel_run_completes_on_relay foreground
}

@test "parallel_run_completes_on_relay_RAPID_CROSSCHECK_MODEがoffの場合_遷移させないこと" {
	# Act / Assert
	run ! parallel_run_completes_on_relay off
}
