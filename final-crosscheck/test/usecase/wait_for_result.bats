#!/usr/bin/env bats
# usecase/wait_for_result.sh の、管理 DB の読み取りに失敗したときの単体テスト(読み取りだけを差し替える)。
# 出典: UC「確報比較依頼を登録して終端状態まで待機する」「保存済みの確報結果をジョブスケジューラへ返す」
bats_require_minimum_version 1.5.0

setup() {
	local file
	for file in domain/visible_text domain/relay_gate_clock domain/final_crosscheck gateway/execution_log gateway/rdb_client \
		usecase/command_config usecase/wait_for_result; do
		source "$BATS_TEST_DIRNAME/../../src/$file.sh"
	done
	LOG="$BATS_TEST_TMPDIR/final-crosscheck-runner.sh.log"
	execution_log_open final-crosscheck-runner.sh "$BATS_TEST_TMPDIR"
	FINAL_CONFIG_DB_LIMIT_SEC=30
	FINAL_CONFIG_CONN_REF=db
	FINAL_CROSSCHECK_ID=20260830T210000-final-7b2c9e1f
	WAIT_FOR_RESULT_INTERVAL_SEC=0
	CALLS="$BATS_TEST_TMPDIR/calls"
	FAILURES=0
}

# FAILURES 回だけ失敗してから、読める
fail_first() {
	echo call >>"$CALLS"
	[ "$(wc -l <"$CALLS")" -gt "$FAILURES" ]
}

final_request_repo_read_status() {
	fail_first || return 6
	FINAL_REQUEST_REPO_STATUS=SUCCEEDED
}

final_request_repo_read_result() {
	fail_first || return 6
	FINAL_REQUEST_REPO_STATUS=FAILED
	FINAL_REQUEST_REPO_EXIT_CODE=3
	FINAL_REQUEST_REPO_STDOUT=$'差分 1 件\n\n'
	FINAL_REQUEST_REPO_STDERR=''
}

@test "待機_読み取りが3回続けて失敗して戻る場合_待ち続けられること" {
	FAILURES=3
	run --separate-stderr wait_for_result_poll
	[ "$status" -eq 0 ]
	[ -z "$output$stderr" ]
	[ "$(grep -c 'WARN management db query failed' "$LOG")" -eq 3 ]
}

@test "待機_読み取りが4回続けて失敗する場合_6で終わること" {
	FAILURES=4
	run --separate-stderr wait_for_result_poll
	[ "$status" -eq 6 ]
	[ "$stderr" = "error: management db query failed final_crosscheck_id=$FINAL_CROSSCHECK_ID" ]
}

@test "中継_直前の読み取りが4回続けて失敗する場合_6で終わり出力は無いこと" {
	FAILURES=4
	run --separate-stderr wait_for_result_relay
	[ "$status" -eq 6 ]
	[ -z "$output" ]
	[ "$stderr" = "error: management db query failed final_crosscheck_id=$FINAL_CROSSCHECK_ID" ]
}

@test "中継_日本語と末尾の改行がある場合_変えずに返すこと" {
	local status=0
	wait_for_result_relay >"$BATS_TEST_TMPDIR/out" || status=$?
	[ "$status" -eq 3 ]
	printf '差分 1 件\n\n' | cmp - "$BATS_TEST_TMPDIR/out"
}

@test "中継_出力の受け手が先に閉じた場合_比較の終了コードを返すこと" {
	(
		sleep 0.3
		wait_for_result_relay || echo "$?" >"$BATS_TEST_TMPDIR/status"
	) | true
	[ "$(cat "$BATS_TEST_TMPDIR/status")" = 3 ]
}
