#!/usr/bin/env bats
# repository/env_file.sh の単体テスト(実ファイル)。
# 出典: cli-command-contract.yaml config_input_rules.env_files

setup() {
	source "$BATS_TEST_DIRNAME/../../src/domain/visible_text.sh"
	source "$BATS_TEST_DIRNAME/../../src/repository/env_file.sh"
	FILE="$BATS_TEST_TMPDIR/x.env"
}

# 引数: printf の書式 期待する違反の行...
assert_rejected() {
	# shellcheck disable=SC2059
	printf "$1" >"$FILE"
	shift
	! env_file_load "$FILE" || false
	[ "${ENV_FILE_ERRORS[*]}" = "${*//PATH/$FILE}" ]
}

@test "envの読み取り_正しい場合_前後の空白と引用符を除いた値になりシェルとして展開しないこと" {
	printf '%s\n' '# comment' '' ' A = "x y" ' 'B=$(id)' "C='1'" 'D=' 'E=a=b' >"$FILE"
	env_file_load "$FILE"
	[ "${ENV_FILE_KEYS[*]}" = "A B C D E" ]
	[ "${ENV_FILE_VALUES[kA]}" = "x y" ]
	[ "${ENV_FILE_VALUES[kB]}" = '$(id)' ]
	[ "${ENV_FILE_VALUES[kC]}" = 1 ]
	[ "${ENV_FILE_VALUES[kD]}" = "" ]
	[ "${ENV_FILE_VALUES[kE]}" = "a=b" ]
}

@test "envの読み取り_守備範囲の違反の場合_契約の文言で行番号を示すこと" {
	assert_rejected 'A=1\nB=\0\n' "error: nul byte is not allowed line=2 path: PATH"
	assert_rejected 'A=\xff\n' "error: encoding is not utf-8 line=1 path: PATH"
	assert_rejected '\xef\xbb\xbfA=1\n' "error: byte order mark is not allowed line=1 path: PATH"
	assert_rejected 'A=1\r\n' "error: carriage return is not allowed line=1 path: PATH" "hint: use LF line endings"
	assert_rejected 'A=1\nfoo\n =1\n' "error: invalid line line=2 path: PATH" "error: invalid line line=3 path: PATH"
	assert_rejected 'A=1\nB=2\nA=3\n' "error: duplicate key key=A lines=1,3 path: PATH"
}

@test "envの読み取り_無い場合と通常のファイルでない場合_それぞれの文言であること" {
	! env_file_load "$FILE" || false
	[ "${ENV_FILE_ERRORS[0]}" = "error: config file not found path: $FILE" ]
	mkdir "$FILE"
	! env_file_load "$FILE" || false
	[ "${ENV_FILE_ERRORS[0]}" = "error: config file is not readable path: $FILE" ]
}
