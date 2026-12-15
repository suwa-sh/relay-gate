#!/usr/bin/env bats
# UC 43850d68(execution-spec.json を確定保存する)× tier-facade: filesystem_adapter_read_text の単体テスト
# (attempt 5 の回帰テスト。NUL を含む既存ファイルを途中までの内容として扱わないこと)。
# 仕様: tier-facade.md「出力契約」(既存 JSON の解析の失敗は execution-spec invalid・終了コード 6)。
# NUL を含むファイルを読めないファイルとして扱うことは前提。I/O 境界は実体(BATS_TEST_TMPDIR の実ファイル)で確かめる。

bats_require_minimum_version 1.5.0

setup() {
	# shellcheck source=/dev/null
	source "$BATS_TEST_DIRNAME/../../src/gateway/filesystem_adapter.sh"
	FILE="$BATS_TEST_TMPDIR/execution-spec.json"
}

@test "filesystem_adapter_read_text_NULを含まないファイルの場合_末尾の改行を除いた内容を載せること" {
	# Arrange
	printf '{"a": 1}\n' >"$FILE"

	# Act
	filesystem_adapter_read_text "$FILE"

	# Assert
	[ "$FILESYSTEM_ADAPTER_TEXT" = '{"a": 1}' ]
}

@test "filesystem_adapter_read_text_NULの後ろに続きがあるファイルの場合_内容を載せず1であること" {
	# Arrange
	printf '{"a": 1}\n\000broken-json-suffix' >"$FILE"

	# Act
	run filesystem_adapter_read_text "$FILE"

	# Assert
	[ "$status" -eq 1 ]
}
