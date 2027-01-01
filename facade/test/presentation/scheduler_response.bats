#!/usr/bin/env bats
# UC f0147a84(foreground slot の結果をジョブスケジューラへ中継する)× tier-facade: presentation/scheduler_response.sh の単体テスト。
# 対象: tier-facade.md「出力契約」(stdout / stderr は全バイトを無加工で。先頭・末尾に何も付けない)「UC ロジック」中継の実装方針。
# 出力はファイルへ保存してバイト単位で比べる(変数には取り込まない)。大きな入力は作らない(全 256 種のバイト値を 1 回ずつ)。

bats_require_minimum_version 1.5.0

setup() {
	# shellcheck source=/dev/null
	source "$BATS_TEST_DIRNAME/../../src/presentation/scheduler_response.sh"
	SOURCE_FILE="$BATS_TEST_TMPDIR/source.log"
	OUT="$BATS_TEST_TMPDIR/out"
	ERR="$BATS_TEST_TMPDIR/err"
	# 0x00〜0xFF を 1 回ずつ(末尾は改行でない)
	local i
	for ((i = 0; i < 256; i++)); do
		printf "\\$(printf '%03o' "$i")"
	done >"$SOURCE_FILE"
}

@test "relay_stdout_全種類のバイト値を含むファイルの場合_標準出力へバイト単位で同じ内容を出し標準エラーへは出さないこと" {
	# Act
	relay_stdout "$SOURCE_FILE" >"$OUT" 2>"$ERR"

	# Assert
	[ "$(wc -c <"$SOURCE_FILE")" -eq 256 ]
	cmp "$OUT" "$SOURCE_FILE"
	[ ! -s "$ERR" ]
}

@test "relay_stderr_全種類のバイト値を含むファイルの場合_標準エラーへバイト単位で同じ内容を出し標準出力へは出さないこと" {
	# Act
	relay_stderr "$SOURCE_FILE" >"$OUT" 2>"$ERR"

	# Assert
	cmp "$ERR" "$SOURCE_FILE"
	[ ! -s "$OUT" ]
}

@test "relay_stdout_空のファイルの場合_何も出さず成功すること" {
	# Arrange
	: >"$SOURCE_FILE"

	# Act
	relay_stdout "$SOURCE_FILE" >"$OUT" 2>"$ERR"

	# Assert
	[ ! -s "$OUT" ] && [ ! -s "$ERR" ]
}

@test "relay_stdout_ファイルを読めない場合_失敗を返し標準エラーへ何も出さないこと" {
	# Act
	local status=0
	relay_stdout "$BATS_TEST_TMPDIR/missing.log" >"$OUT" 2>"$ERR" || status=$?

	# Assert
	[ "$status" -ne 0 ]
	[ ! -s "$OUT" ] && [ ! -s "$ERR" ]
}

@test "relay_stdout_標準出力が閉じている場合_失敗を返し標準エラーへ何も出さないこと" {
	# Act
	local status=0
	relay_stdout "$SOURCE_FILE" >&- 2>"$ERR" || status=$?

	# Assert
	[ "$status" -ne 0 ]
	[ ! -s "$ERR" ]
}

@test "relay_stderr_ファイルを読めない場合_失敗を返し標準エラーへ何も出さないこと" {
	# Act
	local status=0
	relay_stderr "$BATS_TEST_TMPDIR/missing.log" >"$OUT" 2>"$ERR" || status=$?

	# Assert
	[ "$status" -ne 0 ]
	[ ! -s "$OUT" ] && [ ! -s "$ERR" ]
}

@test "relay_exit_code_0から255の値の場合_その値を戻り値にすること" {
	# Act / Assert
	local code status
	for code in 0 1 3 6 255; do
		status=0
		relay_exit_code "$code" || status=$?
		[ "$status" -eq "$code" ]
	done
}
