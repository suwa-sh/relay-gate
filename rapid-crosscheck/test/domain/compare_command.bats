#!/usr/bin/env bats
# domain/compare_command.sh の単体テスト。
# 出典: cli-command-contract.yaml shared_rules.compare_command_argv

setup() {
	local src="$BATS_TEST_DIRNAME/../../src/domain"
	source "$src/execution_spec_reader.sh"
	source "$src/rapid_run.sh"
	source "$src/compare_command.sh"
	RUN=20260830T113000-JOB001-3f9a1c2e
}

# 引数: 期待する引数の並び...
assert_argv() {
	[ "${#COMPARE_COMMAND_ARGV[@]}" -eq "$#" ]
	local index=0 expected
	for expected in "$@"; do
		[ "${COMPARE_COMMAND_ARGV[index]}" = "$expected" ]
		index=$((index + 1))
	done
}

@test "引数の並び_プレースホルダが1語の一部の場合_その場所だけを置き換えること" {
	compare_command_build $'/opt/c.sh  --key={job_id}/{run_id}\t{blue_exit_code}:{green_exit_code}' "$RUN" JOB001 '[]' 0 7
	assert_argv /opt/c.sh "--key=JOB001/$RUN" 0:7
}

@test "引数の並び_シェルの記法や空白を含むparametersの場合_1要素を1引数のまま渡すこと" {
	compare_command_build '/opt/c.sh {job_id} {params}' "$RUN" JOB001 '["a b","$(id)","*","","{job_id}","\"x\"\n"]' 0 0
	assert_argv /opt/c.sh JOB001 'a b' '$(id)' '*' '' '{job_id}' $'"x"\n'
}

@test "引数の並び_parametersが空の場合_paramsの引数が無いこと" {
	compare_command_build '/opt/c.sh {params} {job_id}' "$RUN" JOB001 ' [ ] ' 0 0
	assert_argv /opt/c.sh JOB001
}

@test "引数の並び_設定の値にシェルの記法がある場合_文字のまま渡すこと" {
	compare_command_build '/opt/c.sh {job_id} "a b" $HOME *' "$RUN" JOB001 '[]' 0 0
	assert_argv /opt/c.sh JOB001 '"a' 'b"' '$HOME' '*'
}

@test "値の検査_形式に合わない値の場合_その名前を示して組み立てないこと" {
	local parameters
	! compare_command_build '/c {job_id}' "$RUN" 'JOB;1' '[]' 0 0 || return 1
	[ "$COMPARE_COMMAND_INVALID_FIELD" = job_id ]
	! compare_command_build '/c {job_id}' ../x JOB001 '[]' 0 0 || return 1
	[ "$COMPARE_COMMAND_INVALID_FIELD" = run_id ]
	for parameters in '' '{}' '[1]' '["a"' '["a"]x' '[["a"]]' null; do
		! compare_command_build '/c {job_id}' "$RUN" JOB001 "$parameters" 0 0 || return 1
		[ "$COMPARE_COMMAND_INVALID_FIELD" = parameters ]
		[ "${#COMPARE_COMMAND_ARGV[@]}" -eq 0 ]
	done
}
