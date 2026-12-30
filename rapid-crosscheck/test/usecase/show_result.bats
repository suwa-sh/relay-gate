#!/usr/bin/env bats
# usecase/show_result.sh の、前の実行の検証側の結果を添える部分の単体テスト(管理 DB の読み取りだけを差し替える)。
# 出典: UC「速報比較結果を参照する」/ cli-command-contract.yaml commands[rapid-crosscheck-result.sh]

setup() {
	source "$BATS_TEST_DIRNAME/../../src/usecase/show_result.sh"
	CROSSCHECK_CONFIG_CONN_REF=db
	RUN=20260830T113000-JOB001-3f9a1c2e
	DIR="$BATS_TEST_TMPDIR/facade/$RUN"
}

rdb_client_begin_limit() { :; }
rapid_request_repo_show() { RAPID_REQUEST_REPO_LINES="run_id=$2"$'\ncompleted_at=-'"$EXTRA"; }

@test "速報の結果_置き場が見えない場合と前の失敗が無い場合とある場合_10行目に添えること" {
	EXTRA=""
	[ "$(show_result "$RUN" false "$BATS_TEST_TMPDIR")" = "run_id=$RUN"$'\ncompleted_at=-\npredecessors_failed=unknown' ]
	mkdir -p "$DIR/green"
	[ "$(show_result "$RUN" false "$BATS_TEST_TMPDIR")" = "run_id=$RUN"$'\ncompleted_at=-\npredecessors_failed=-' ]
	printf 'run_id=A-1 result=failed\nrun_id=B-2 result=timeout\n' >"$DIR/green/predecessors.txt"
	[ "$(show_result "$RUN" false "$BATS_TEST_TMPDIR")" = "run_id=$RUN"$'\ncompleted_at=-\npredecessors_failed=A-1,B-2' ]
}

@test "速報の結果_比較の出力も出す場合_出力より前に添えること" {
	EXTRA=$'\n\n--- stdout ---\nok\n\n--- stdout ---\n--- stderr ---\n'
	mkdir -p "$DIR"
	[ "$(show_result "$RUN" true "$BATS_TEST_TMPDIR")" = "run_id=$RUN"$'\ncompleted_at=-\npredecessors_failed=-\n\n--- stdout ---\nok\n\n--- stdout ---\n--- stderr ---' ]
}
