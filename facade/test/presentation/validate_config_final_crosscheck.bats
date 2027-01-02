#!/usr/bin/env bats
# validate-config.sh --final-crosscheck の統合テスト(実プロセス・実ファイル)。
# 出典: UC「比較ツールで日次全量比較を実行して結果を保存する」tier-final-crosscheck.md「validate-config.sh --final-crosscheck」
bats_require_minimum_version 1.5.0

setup() {
	SCRIPT="$BATS_TEST_DIRNAME/../../bin/validate-config.sh"
	ENV_FILE="$BATS_TEST_TMPDIR/final-crosscheck.env"
	COMPARE="$BATS_TEST_TMPDIR/final.sh"
	printf '#!/bin/sh\nexit 0\n' >"$COMPARE"
	chmod 755 "$COMPARE"
}

# 引数: env の中身
check() {
	printf '%b' "$1" >"$ENV_FILE"
	run --separate-stderr "$SCRIPT" --final-crosscheck "$ENV_FILE"
}

@test "確報の設定_コマンドが実行可能な場合_プレースホルダが無くても0で終わること" {
	check "FINAL_DB_CONN_REF=db\nFINAL_COMPARE_COMMAND=$COMPARE --full\n"
	[ "$status" -eq 0 ]
	[ "$output" = "config=final-crosscheck"$'\n'"path: $ENV_FILE"$'\n'"command_path: $COMPARE"$'\n'"status=valid" ]
	[ -z "$stderr" ]
}

@test "確報の設定_コマンドが無い・空・相対・実行できない場合_違反を1行出して2で終わること" {
	check "FINAL_DB_CONN_REF=db\n"
	[ "$status" -eq 2 ]
	[ "${#stderr_lines[@]}" -eq 1 ]
	[[ "$stderr" == "error: "*FINAL_COMPARE_COMMAND* ]]
	check "FINAL_COMPARE_COMMAND=\n"
	[ "$status" -eq 2 ]
	check "FINAL_COMPARE_COMMAND=final.sh --full\n"
	[ "$status" -eq 2 ]
	[ "$stderr" = "error: path is not absolute key=FINAL_COMPARE_COMMAND path=final.sh" ]
	check "FINAL_COMPARE_COMMAND=$COMPARE.none\n"
	[ "$status" -eq 2 ]
	[ "$stderr" = "error: file not executable key=FINAL_COMPARE_COMMAND path=$COMPARE.none" ]
	[[ "$output" == *"violations=1" ]]
}

@test "確報の設定_知らないキーがある場合_警告して0で終わること" {
	check "FINAL_COMPARE_COMMAND=$COMPARE\nRAPID_DB_CONN_REF=db\n"
	[ "$status" -eq 0 ]
	[[ "$stderr" == "warn: unknown key"*RAPID_DB_CONN_REF* ]]
}

@test "確報の設定_検証側の待機上限がある場合_未知キーの警告を出さないこと" {
	check "FINAL_COMPARE_COMMAND=$COMPARE\nFINAL_WAIT_BACKGROUND_LIMIT_SEC=0\n"
	[ "$status" -eq 0 ]
	[ -z "$stderr" ]
}

@test "確報の設定_ファイルが無い場合_2で終わること" {
	run --separate-stderr "$SCRIPT" --final-crosscheck "$BATS_TEST_TMPDIR/none.env"
	[ "$status" -eq 2 ]
	[[ "${stderr_lines[0]}" == "error: "*"none.env"* ]]
}
