#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
# repository/slot_artifact_repo.sh の統合テスト(実ファイル): リランの結果のたどり方。
# 出典: UC「片付いていない異常を一覧で見る」tier-ops.md「リランの成功」

setup() {
	source "$BATS_TEST_DIRNAME/../../src/repository/slot_artifact_repo.sh"
	ROOT="$BATS_TEST_TMPDIR/facade"
}

run_id() { echo "20260830T1${1}0000-JOB001-0000000$1"; }

# 引数: 実行の番号 終了コード(空なら未完) 次の実行の番号(空可)
slot() {
	local dir
	dir="$ROOT/$(run_id "$1")/green"
	mkdir -p "$dir"
	[ -z "$2" ] || echo "$2" >"$dir/exitcode.txt"
	[ -z "${3:-}" ] || run_id "$3" >"$dir/rerun-run-id.txt"
}

succeeded() { slot_artifact_repo_rerun_succeeded "$ROOT" "$(run_id 1)" green; }

@test "リランの成功_最後のリランが成功した場合だけ_成功とすること" {
	slot 1 1
	run ! succeeded
	slot 1 1 2
	run ! succeeded
	slot 2 ""
	run ! succeeded
	slot 2 6 3
	slot 3 0
	succeeded
	echo result-unknown >"$ROOT/$(run_id 3)/green/outcome.txt"
	run ! succeeded
}

@test "リランの成功_記録が輪になっている場合や壊れている場合_終わって成功としないこと" {
	slot 1 1 2
	slot 2 1 1
	run ! succeeded
	echo ../../etc >"$ROOT/$(run_id 1)/green/rerun-run-id.txt"
	run ! succeeded
}
