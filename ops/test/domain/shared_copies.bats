#!/usr/bin/env bats
# facade から写した関数と定数が、写し元と同じであること(ティアは互いのシェルファイルを読み込まない。arch CTR-007)。

setup() {
	OPS="$BATS_TEST_DIRNAME/../../src"
	FACADE="$BATS_TEST_DIRNAME/../../../facade/src"
}

# ファイルを読み込んだ別のシェルで、名前が pattern に合う関数の本体を出す
# 引数: pattern file...
functions_of() {
	bash -c 'pattern="$1"; shift; for file in "$@"; do source "$file"; done
		for name in $(compgen -A function | grep -E "$pattern" | sort); do declare -f "$name"; done' _ "$@"
}

# 引数: pattern ops のファイル facade のファイル...
assert_same_functions() {
	local pattern="$1" ours theirs
	ours="$(functions_of "$pattern" "$OPS/$2")"
	theirs="$(functions_of "$pattern" "${@:3}")"
	[ -n "$ours" ]
	[ "$ours" = "$theirs" ]
}

@test "共有の写し_relay_gate_clockの場合_ファイルが写し元と同じであること" {
	cmp "$OPS/domain/relay_gate_clock.sh" "$FACADE/domain/relay_gate_clock.sh"
}

@test "共有の写し_execution-spec.jsonの読み取りの場合_関数と字句のパターンが写し元と同じであること" {
	assert_same_functions '^(_execution_spec_read_|execution_spec_read$|execution_spec_read_get$)' \
		domain/execution_spec_reader.sh "$FACADE/domain/execution_spec.sh" "$FACADE/domain/execution_spec_reader.sh"
	local file name
	for name in WS STRING NUMBER LITERAL; do
		for file in "$OPS/domain/execution_spec_reader.sh" "$FACADE/domain/execution_spec.sh"; do
			grep -F "EXECUTION_SPEC_${name}_PATTERN=" "$file"
		done | sort -u >"$BATS_TEST_TMPDIR/$name"
		[ "$(wc -l <"$BATS_TEST_TMPDIR/$name")" -eq 1 ]
	done
}

@test "共有の写し_runnerを探す関数の場合_写し元と同じであること" {
	assert_same_functions '^runner_process_adapter_run_is_active$' \
		gateway/local_process.sh "$FACADE/gateway/runner_process_adapter.sh"
}

@test "共有の写し_停止に使うファイルの場合_写し元と同じであること" {
	local file
	for file in domain/slot_execution.sh domain/remote_record.sh gateway/filesystem_adapter.sh gateway/pause.sh gateway/implementation_process.sh \
		gateway/ssh_adapter.sh repository/run_state_repo.sh; do
		cmp "$OPS/$file" "$FACADE/$file"
	done
}

@test "共有の写し_実行ログと管理DBの接続の場合_ファイルが写し元と同じであること" {
	cmp "$OPS/gateway/execution_log.sh" "$FACADE/gateway/execution_log.sh"
	cmp "$OPS/gateway/rdb_client.sh" "$FACADE/gateway/rdb_client.sh"
}
