#!/usr/bin/env bats
# repository/job_runtime_config.sh の単体テスト。出典: cli-command-contract.yaml config_files の job-runtime.env

setup() {
	# shellcheck source=../../src/domain/cli_field.sh
	source "$BATS_TEST_DIRNAME/../../src/domain/cli_field.sh"
	# shellcheck source=../../src/repository/job_runtime_config.sh
	source "$BATS_TEST_DIRNAME/../../src/repository/job_runtime_config.sh"
	FILE="$BATS_TEST_TMPDIR/job-runtime.env"
}

values() { printf '%s/%s/%s' "$JOB_RUNTIME_STOP_TIMEOUT_SEC" "$JOB_RUNTIME_FOREGROUND_START_LIMIT_SEC" "$JOB_RUNTIME_COMPLETION_NOTICE_LIMIT_SEC"; }

@test "job_runtime_config_load_ファイルが無い場合_既定値で警告を出さないこと" {
	job_runtime_config_load "$FILE"
	[ "$(values)" = 60/300/30 ]
	[ "${#JOB_RUNTIME_CONFIG_WARNINGS[@]}" -eq 0 ]
}

@test "job_runtime_config_load_正しい値の場合_その値であること" {
	printf '# comment\n STOP_TIMEOUT_SEC = "5"\nFOREGROUND_START_LIMIT_SEC=6\nCOMPLETION_NOTICE_LIMIT_SEC=7\n' >"$FILE"
	job_runtime_config_load "$FILE"
	[ "$(values)" = 5/6/7 ]
	[ "${#JOB_RUNTIME_CONFIG_WARNINGS[@]}" -eq 0 ]
}

@test "job_runtime_config_load_値が不正な場合_警告して既定値で続けること" {
	local value
	for value in 0 -1 abc 1.5 "" 1000000000; do
		printf 'STOP_TIMEOUT_SEC=%s\nFOREGROUND_START_LIMIT_SEC=6\n' "$value" >"$FILE"
		job_runtime_config_load "$FILE"
		[ "$(values)" = 60/6/30 ]
		[ "${#JOB_RUNTIME_CONFIG_WARNINGS[@]}" -eq 1 ]
	done
}

@test "job_runtime_config_load_同じキーが2行ある場合_警告して既定値を使うこと" {
	printf 'STOP_TIMEOUT_SEC=5\nSTOP_TIMEOUT_SEC=6\n' >"$FILE"
	job_runtime_config_load "$FILE"
	[ "$(values)" = 60/300/30 ]
	[ "${#JOB_RUNTIME_CONFIG_WARNINGS[@]}" -eq 1 ]
}

@test "job_runtime_config_load_通常のファイルでない場合_警告して既定値で続けること" {
	mkdir "$FILE"
	job_runtime_config_load "$FILE"
	[ "$(values)" = 60/300/30 ]
	[ "${JOB_RUNTIME_CONFIG_WARNINGS[0]}" = "config file is not readable path: $FILE" ]
}

@test "job_runtime_config_load_検証側の順番の場合_規定の値だけを使い不正なら既定値であること" {
	order() { printf '%s/%s' "$JOB_RUNTIME_BACKGROUND_ORDER" "$JOB_RUNTIME_BACKGROUND_WAIT_LIMIT_SEC"; }
	job_runtime_config_load "$FILE"
	[ "$(order)" = observed/604800 ]
	printf 'BACKGROUND_ORDER=off\nBACKGROUND_WAIT_LIMIT_SEC=5\n' >"$FILE"
	job_runtime_config_load "$FILE"
	[ "$(order)" = off/5 ]
	printf 'BACKGROUND_ORDER=on\nBACKGROUND_WAIT_LIMIT_SEC=0\n' >"$FILE"
	job_runtime_config_load "$FILE"
	[ "$(order)" = observed/604800 ]
	[ "${#JOB_RUNTIME_CONFIG_WARNINGS[@]}" -eq 2 ]
}
