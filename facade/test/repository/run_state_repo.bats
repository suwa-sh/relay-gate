#!/usr/bin/env bats
# repository/run_state_repo.sh の単体テスト。出典: cli-command-contract.yaml artifact_layout(印のファイル)

setup() {
	local src="$BATS_TEST_DIRNAME/../../src" file
	for file in domain/slot_execution domain/relay_gate_clock gateway/filesystem_adapter repository/run_state_repo; do
		# shellcheck disable=SC1090
		source "$src/$file.sh"
	done
	RUN="$BATS_TEST_TMPDIR/run"
	mkdir -p "$RUN/blue"
}

@test "run_state_repo_request_stop_roleディレクトリが無い場合_作らずほかのroleにだけ書くこと" {
	run_state_repo_request_stop "$RUN" blue green
	run_state_repo_stop_is_requested "$RUN/blue"
	[ ! -e "$RUN/green" ]
	[[ "$(cat "$RUN/blue/stop-requested.txt")" =~ ^[0-9-]{10}T[0-9:]{8}Z$ ]]
}

@test "run_state_repo_mark_skipped_既に理由がある場合_書き直さないこと" {
	run_state_repo_mark_skipped "$RUN/blue" config
	run_state_repo_mark_skipped "$RUN/blue" stopped
	[ "$(cat "$RUN/blue/skipped.txt")" = "reason=config" ]
}

@test "run_state_repo_publish_outcome_書きかけの出力がある場合_確定名へ移して6を公開すること" {
	printf part >"$RUN/blue/stdout.log.tmp"
	run_state_repo_publish_outcome "$RUN/blue" result-unknown
	[ "$(cat "$RUN/blue/stdout.log")" = part ]
	[ -e "$RUN/blue/stderr.log" ]
	[ ! -e "$RUN/blue/stdout.log.tmp" ]
	[ "$(cat "$RUN/blue/exitcode.txt")" = 6 ]
	run_state_repo_read_outcome "$RUN/blue"
	[ "$RUN_STATE_OUTCOME" = result-unknown ]
}

@test "run_state_repo_publish_aborted_公開した場合_exitcode_txtを書かないこと" {
	run_state_repo_publish_aborted "$RUN/blue"
	[ -s "$RUN/blue/aborted.txt" ]
	[ ! -e "$RUN/blue/exitcode.txt" ]
}

@test "run_state_repo_read_outcome_知らない値の場合_空であること" {
	echo other >"$RUN/blue/outcome.txt"
	run_state_repo_read_outcome "$RUN/blue"
	[ -z "$RUN_STATE_OUTCOME" ]
}
