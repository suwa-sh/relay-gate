#!/usr/bin/env bats
# gateway/compare_tool.sh の統合テスト(実プロセス・実ファイル)。
# 出典: cli-command-contract.yaml external_interfaces「比較ツール(速報)」

setup() {
	source "$BATS_TEST_DIRNAME/../../src/repository/env_file.sh"
	source "$BATS_TEST_DIRNAME/../../src/gateway/compare_tool.sh"
	export TMPDIR="$BATS_TEST_TMPDIR"
	TOOL="$BATS_TEST_TMPDIR/tool.sh"
	compare_tool_open
}

teardown() {
	compare_tool_close
}

# 引数: スクリプトの 2 行目以降
tool() {
	printf '#!/bin/sh\n%s\n' "$1" >"$TOOL"
	chmod 755 "$TOOL"
}

@test "起動_動かせないファイルの場合_起動できなかったと分かること" {
	! compare_tool_run "$BATS_TEST_TMPDIR/missing.sh" || return 1
	tool 'exit 0'
	chmod 644 "$TOOL"
	! compare_tool_run "$TOOL" || return 1
	printf '#!/no/such/interpreter\n' >"$TOOL"
	chmod 755 "$TOOL"
	! compare_tool_run "$TOOL" || return 1
}

@test "起動_比較ツールが126や127や143で終わる場合_その値を結果とすること" {
	local code
	for code in 0 3 126 127 143 255; do
		tool "exit $code"
		compare_tool_run "$TOOL"
		[ "$COMPARE_TOOL_EXIT_CODE" -eq "$code" ]
	done
}

@test "起動_引数にシェルの記法がある場合_そのまま渡り標準入力は空であること" {
	tool 'printf "%s|" "$@"; cat'
	compare_tool_run "$TOOL" '$(id)' 'a b' '' '*'
	[ "$(cat "$COMPARE_TOOL_DIR/stdout.text")" = '$(id)|a b||*|' ]
}

@test "出力_UTF-8の場合_末尾の改行も含めて変わらないこと" {
	tool "printf '差分 1 件\\n\\n'; printf 'x' >&2"
	compare_tool_run "$TOOL"
	printf '差分 1 件\n\n' | cmp - "$COMPARE_TOOL_DIR/stdout.text"
	printf 'x' | cmp - "$COMPARE_TOOL_DIR/stderr.text"
}

@test "出力_NULやUTF-8でないバイトがある場合_管理DBに入る文字になること" {
	tool "printf 'a\\000b\\n'; printf 'ng \\203\\\\\\n' >&2"
	compare_tool_run "$TOOL"
	[ "$(cat "$COMPARE_TOOL_DIR/stdout.text")" = ab ]
	[ "$(cat "$COMPARE_TOOL_DIR/stderr.text")" = 'ng ?\' ]
}

@test "後始末_閉じた場合_一時ファイルが残らないこと" {
	local dir="$COMPARE_TOOL_DIR"
	tool 'echo out'
	compare_tool_run "$TOOL"
	compare_tool_close
	[ ! -e "$dir" ]
}
