#!/usr/bin/env bats
# bin/entrypoint.sh(コンテナの最初のプロセス。番人)の単体テスト。出典: cli-command-contract.yaml commands の entrypoint.sh /
# runtime_prerequisites.required_commands。facade.sh は RELAY_GATE_HOME に置くスタブ(本物とつないだ動きは tier BDD と UC BDD で確かめる)。

bats_require_minimum_version 1.5.0

setup() {
	export RELAY_GATE_HOME="$BATS_TEST_TMPDIR/home" CALLS="$BATS_TEST_TMPDIR/calls"
	export RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR/config" RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts" RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/logs"
	mkdir -p "$RELAY_GATE_HOME" "$RELAY_GATE_CONFIG_DIR" "$CALLS"
	REPO_ROOT="$BATS_TEST_DIRNAME/../../.."
	ENTRYPOINT="$REPO_ROOT/facade/bin/entrypoint.sh"
	RUN_ID=20260830T113000-JOB001-3f9a1c2e
	BLUE="$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID/blue"
}

write_facade() {
	printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*|${RELAY_GATE_VERIFICATION:-}" >"$CALLS/args"\n%s\n' "$1" >"$RELAY_GATE_HOME/facade.sh"
	chmod +x "$RELAY_GATE_HOME/facade.sh"
}

@test "entrypoint_run_idとonlyが無い場合_run_idを発行し検証を動かさない印を付けてfacadeに渡すこと" {
	# Arrange
	write_facade 'exit 0'
	# Act
	run "$ENTRYPOINT" --verbose JOB001 --only x
	# Assert
	[ "$status" -eq 0 ]
	[[ "$(cat "$CALLS/args")" =~ ^"--only foreground --run-id "[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}" --verbose JOB001 --only x|single-container"$ ]]
}

@test "entrypoint_run_idとonlyがある場合_引数を変えずに渡すこと" {
	# Arrange
	write_facade 'exit 0'
	# Act
	RELAY_GATE_VERIFICATION=separate run "$ENTRYPOINT" --run-id "$RUN_ID" --only foreground JOB001 "a b"
	# Assert
	[ "$status" -eq 0 ]
	[ "$(cat "$CALLS/args")" = "--run-id $RUN_ID --only foreground JOB001 a b|separate" ]
}

@test "entrypoint_JOB_IDとして使えない値の場合_run_idを発行せずfacadeの検査に任せること" {
	# Arrange
	write_facade 'exit 2'
	# Act
	run "$ENTRYPOINT" ../x
	# Assert
	[ "$status" -eq 2 ]
	[ "$output" = "" ]
	[ "$(cat "$CALLS/args")" = "--only foreground ../x|single-container" ]
}

@test "entrypoint_facadeが消えて記録が何も無い場合_結果不明の状態行を出して6で終わること" {
	# Arrange
	write_facade 'kill -KILL $$'
	# Act
	run --separate-stderr "$ENTRYPOINT" --run-id "$RUN_ID" --only foreground JOB001
	# Assert
	[ "$status" -eq 6 ]
	[ "$output" = "" ]
	[ "${stderr_lines[0]}" = "error: relay interrupted; output is kept run_id=$RUN_ID path: ${BLUE%/blue}" ]
	[[ "${stderr_lines[1]}" == "relay-gate: status=result-unknown rerun=check run_id=$RUN_ID "* ]]
}

@test "entrypoint_facadeが消えoutcome_txtがある場合_その状態を出して6で終わること" {
	# Arrange
	mkdir -p "$BLUE"
	echo blue >"$BLUE/../running.lock"
	echo stop-unconfirmed >"$BLUE/outcome.txt"
	echo 6 >"$BLUE/exitcode.txt"
	touch "$BLUE/stdout.log" "$BLUE/stderr.log"
	write_facade 'kill -KILL $$'
	# Act
	run --separate-stderr "$ENTRYPOINT" --run-id "$RUN_ID" --only foreground JOB001
	# Assert
	[ "$status" -eq 6 ]
	[[ "${stderr_lines[1]}" == "relay-gate: status=stop-unconfirmed "* ]]
}

@test "entrypoint_facade強制終了後にexitcodeが2行の場合_implの記録があっても完備違反を返すこと" {
	mkdir -p "$BLUE"
	echo blue >"$BLUE/../running.lock"
	printf '0\n1\n' >"$BLUE/exitcode.txt"
	echo 0 >"$BLUE/impl-exitcode.txt"
	touch "$BLUE/stdout.log" "$BLUE/stderr.log"
	write_facade 'kill -KILL $$'
	run --separate-stderr "$ENTRYPOINT" --run-id "$RUN_ID" --only foreground JOB001
	[ "$status" -eq 6 ]
	[ "$stderr" = "error: foreground runner result incomplete run_id=$RUN_ID role=blue
artifact_dir: $BLUE" ]
}

@test "entrypoint_facade強制終了後にログが通常ファイルでない場合_完備違反を返すこと" {
	mkdir -p "$BLUE/stderr.log"
	echo blue >"$BLUE/../running.lock"
	echo 0 >"$BLUE/exitcode.txt"
	touch "$BLUE/stdout.log"
	write_facade 'kill -KILL $$'
	run --separate-stderr "$ENTRYPOINT" --run-id "$RUN_ID" --only foreground JOB001
	[ "$status" -eq 6 ]
	[ "$stderr" = "error: foreground runner result incomplete run_id=$RUN_ID role=blue
artifact_dir: $BLUE" ]
}

@test "entrypoint_止めた実装の終了コードとaborted_txtがある場合_中断として返すこと" {
	# Arrange
	mkdir -p "$BLUE"
	echo blue >"$BLUE/../running.lock"
	touch "$BLUE/aborted.txt"
	echo 143 >"$BLUE/impl-exitcode.txt"
	write_facade 'kill -KILL $$'
	# Act
	run --separate-stderr "$ENTRYPOINT" --run-id "$RUN_ID" --only foreground JOB001
	# Assert
	[ "$status" -eq 6 ]
	[[ "${stderr_lines[1]}" == "relay-gate: status=aborted rerun=yes "* ]]
}

@test "entrypoint_業務処理自身が137で終わった場合_そのまま返して行を足さないこと" {
	# Arrange
	mkdir -p "$BLUE"
	echo blue >"$BLUE/../running.lock"
	echo 137 >"$BLUE/exitcode.txt"
	touch "$BLUE/stdout.log" "$BLUE/stderr.log"
	write_facade 'exit 137'
	# Act
	run "$ENTRYPOINT" --run-id "$RUN_ID" --only foreground JOB001
	# Assert
	[ "$status" -eq 137 ]
	[ "$output" = "" ]
}

@test "entrypoint_本番を起動する前のfacadeがTERMで終わった場合_中断として6で終わること" {
	# Arrange
	write_facade 'kill -TERM $PPID; sleep 5'
	# Act
	run "$ENTRYPOINT" --run-id "$RUN_ID" --only foreground JOB001
	# Assert
	[ "$status" -eq 6 ]
	[[ "$output" == "relay-gate: status=aborted rerun=yes run_id=$RUN_ID "* ]]
	[ "${#lines[@]}" -eq 1 ]
}

@test "entrypoint_コマンドを同梱した構成の場合_同梱先をPATHの先頭に足し元の値を残すこと" {
	# Arrange
	mkdir -p "$BATS_TEST_TMPDIR/bundled/tools/bin"
	cp -r "$REPO_ROOT/facade/." "$BATS_TEST_TMPDIR/bundled/facade"
	write_facade 'printf "%s\n" "$PATH" "$RELAY_GATE_JOB_PATH"'
	# Act
	run "$BATS_TEST_TMPDIR/bundled/facade/bin/entrypoint.sh" JOB001
	# Assert
	[ "${lines[0]}" = "$BATS_TEST_TMPDIR/bundled/tools/bin:$PATH" ]
	[ "${lines[1]}" = "$PATH" ]
}

@test "entrypoint_使うコマンドの一覧の場合_契約とガイドとContainerfileで同じであること" {
	# Arrange
	local contract guide template tools
	contract="$(sed -n 's/^      always: "\(.*\)"$/\1/p' "$REPO_ROOT/docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml")"
	[ -n "$contract" ]
	# Act
	guide="$(grep -c "for c in $contract \"" "$REPO_ROOT/docs/guide/container-images.md")"
	template="$(grep -c "for c in $contract \"" "$REPO_ROOT/container/Containerfile")"
	tools="$(grep -cF "| \`$contract\` |" "$REPO_ROOT/docs/guide/container-images.md")"
	# Assert
	[ "$guide" -eq 1 ]
	[ "$template" -eq 2 ]
	[ "$tools" -eq 1 ]
	diff <(grep -o "^sh -c 'm=;.*' check" "$REPO_ROOT/docs/guide/container-images.md") <(sed -n "s/^RUN \(sh -c 'm=;.*' check\).*/\1/p" "$REPO_ROOT/container/Containerfile")
}
