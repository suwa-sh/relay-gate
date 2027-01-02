#!/usr/bin/env bats
# domain/operator_status_line.sh の単体テスト。出典: cli-command-contract.yaml shared_rules.operator_status_line

setup() {
	# shellcheck source=../../src/domain/operator_status_line.sh
	source "$BATS_TEST_DIRNAME/../../src/domain/operator_status_line.sh"
}

@test "operator_status_line_中断の場合_そのまま再実行してよい行であること" {
	operator_status_line aborted RUN1
	[ "$OPERATOR_STATUS_LINE" = "relay-gate: status=aborted rerun=yes run_id=RUN1 next: rerun the scheduler job" ]
}

@test "operator_status_line_中断以外の場合_確かめてから再実行する行であること" {
	local state
	for state in result-unknown stop-unconfirmed error; do
		operator_status_line "$state" RUN1
		[ "$OPERATOR_STATUS_LINE" = "relay-gate: status=$state rerun=check run_id=RUN1 next: list-anomalies.sh" ]
	done
}

@test "operator_status_line_run_idが空の場合_ハイフンを出すこと" {
	operator_status_line error ""
	[[ "$OPERATOR_STATUS_LINE" == *" run_id=- "* ]]
}
