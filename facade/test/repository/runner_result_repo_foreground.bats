#!/usr/bin/env bats
# UC f0147a84(foreground slot の結果をジョブスケジューラへ中継する)× tier-facade: repository/runner_result_repo.sh の
# runner_result_repo_load_foreground(条件「Runner Result 完備条件」)の単体テスト。
# 対象: tier-facade.md「出力契約」終了コード 6 の条件 /「UC ロジック」バリデーション(exitcode.txt は ^[0-9]+$ かつ 0〜255 の数値 1 行)。
# 実ファイルで確かめる(書くのは BATS_TEST_TMPDIR だけ)。

bats_require_minimum_version 1.5.0

setup() {
	local src="$BATS_TEST_DIRNAME/../../src"
	# shellcheck source=/dev/null
	source "$src/domain/slot_execution.sh"
	# shellcheck source=/dev/null
	source "$src/gateway/filesystem_adapter.sh"
	# shellcheck source=/dev/null
	source "$src/repository/runner_result_repo.sh"
	ROLE_DIR="$BATS_TEST_TMPDIR/facade/r1/blue"
	mkdir -p "$ROLE_DIR"
	printf 'line1\nline2' >"$ROLE_DIR/stdout.log"
	printf 'e1\n' >"$ROLE_DIR/stderr.log"
}

@test "runner_result_repo_load_foreground_3ファイルが揃っている場合_パスとexitcodeの値とバイト数を返すこと" {
	# Arrange
	printf '3\n' >"$ROLE_DIR/exitcode.txt"

	# Act
	runner_result_repo_load_foreground "$ROLE_DIR"

	# Assert
	[ "$RUNNER_RESULT_REPO_FOREGROUND_STDOUT" = "$ROLE_DIR/stdout.log" ]
	[ "$RUNNER_RESULT_REPO_FOREGROUND_STDERR" = "$ROLE_DIR/stderr.log" ]
	[ "$RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE" = 3 ]
	[ "$RUNNER_RESULT_REPO_FOREGROUND_STDOUT_BYTES" = 11 ]
	[ "$RUNNER_RESULT_REPO_FOREGROUND_STDERR_BYTES" = 3 ]
}

@test "runner_result_repo_load_foreground_exitcode_txtの末尾に改行が無い場合や先頭に0がある場合_10進の値として返すこと" {
	# Arrange / Act / Assert
	printf '255' >"$ROLE_DIR/exitcode.txt"
	runner_result_repo_load_foreground "$ROLE_DIR"
	[ "$RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE" = 255 ]
	printf '008\n' >"$ROLE_DIR/exitcode.txt"
	runner_result_repo_load_foreground "$ROLE_DIR"
	[ "$RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE" = 8 ]
	printf '0\n' >"$ROLE_DIR/exitcode.txt"
	runner_result_repo_load_foreground "$ROLE_DIR"
	[ "$RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE" = 0 ]
}

@test "runner_result_repo_load_foreground_exitcode_txtが無い場合_未完備を返すこと" {
	# Act / Assert
	run ! runner_result_repo_load_foreground "$ROLE_DIR"
}

@test "runner_result_repo_load_foreground_exitcode_txtが数値1行でない場合_未完備を返すこと" {
	# Arrange / Act / Assert(空、非数値、範囲外、符号つき、2 行、空白つき、CRLF、NUL つき)
	local content
	for content in '' '\n' 'abc\n' '256\n' '99999999999999999999999\n' '-1\n' '0\n0\n' '0\nx' ' 0\n' '0 \n' '0\r\n' '0\000\n'; do
		printf -- "$content" >"$ROLE_DIR/exitcode.txt"
		if runner_result_repo_load_foreground "$ROLE_DIR"; then
			echo "accepted: $content"
			return 1
		fi
		[ -z "$RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE" ]
	done
}

@test "runner_result_repo_load_foreground_stdout_logかstderr_logが無い場合_未完備を返すこと" {
	# Arrange
	printf '0\n' >"$ROLE_DIR/exitcode.txt"

	# Act / Assert
	rm "$ROLE_DIR/stdout.log"
	run ! runner_result_repo_load_foreground "$ROLE_DIR"
	printf 'out' >"$ROLE_DIR/stdout.log"
	rm "$ROLE_DIR/stderr.log"
	run ! runner_result_repo_load_foreground "$ROLE_DIR"
}

@test "runner_result_repo_load_foreground_stdout_logがディレクトリの場合や読めない場合_未完備を返すこと" {
	# Arrange
	printf '0\n' >"$ROLE_DIR/exitcode.txt"

	# Act / Assert
	rm "$ROLE_DIR/stdout.log"
	mkdir "$ROLE_DIR/stdout.log"
	run ! runner_result_repo_load_foreground "$ROLE_DIR"
	rmdir "$ROLE_DIR/stdout.log"
	printf 'out' >"$ROLE_DIR/stdout.log"
	chmod 000 "$ROLE_DIR/stdout.log"
	if [ -r "$ROLE_DIR/stdout.log" ]; then
		skip "running as a user that can read any file"
	fi
	run ! runner_result_repo_load_foreground "$ROLE_DIR"
}
