#!/usr/bin/env bats
# rapid-crosscheck と facade から写したファイルが、写し元と同じであること(ティアは互いのシェルファイルを読み込まない。arch CTR-007)。

@test "共有の写し_すべてのファイルの場合_写し元と同じであること" {
	cmp "$BATS_TEST_DIRNAME/../../src/repository/background_progress.sh" "$BATS_TEST_DIRNAME/../../../facade/src/repository/background_progress.sh"
	local file
	for file in domain/visible_text.sh domain/relay_gate_clock.sh gateway/execution_log.sh gateway/rdb_client.sh gateway/compare_tool.sh \
		repository/env_file.sh usecase/command_config.sh; do
		cmp "$BATS_TEST_DIRNAME/../../src/$file" "$BATS_TEST_DIRNAME/../../../rapid-crosscheck/src/$file"
	done
}
