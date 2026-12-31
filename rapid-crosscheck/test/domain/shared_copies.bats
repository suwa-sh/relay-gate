#!/usr/bin/env bats
# ops から写したファイルが、写し元と同じであること(ティアは互いのシェルファイルを読み込まない。arch CTR-007)。

@test "共有の写し_すべてのファイルの場合_写し元と同じであること" {
	local file
	for file in domain/visible_text.sh domain/relay_gate_clock.sh domain/execution_spec_reader.sh gateway/execution_log.sh gateway/rdb_client.sh \
		repository/env_file.sh usecase/command_config.sh; do
		cmp "$BATS_TEST_DIRNAME/../../src/$file" "$BATS_TEST_DIRNAME/../../../ops/src/$file"
	done
}
