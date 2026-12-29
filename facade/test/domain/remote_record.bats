#!/usr/bin/env bats
# domain/remote_record.sh の単体テスト(接続先のシェルの代わりに sh と dash で実行する)。
# 出典: cli-command-contract.yaml shared_rules.remote_record(prepare_form / launch_form / alive_check / cleanup)

RUN_ID=20260830T113000-JOB001-3f9a1c2e

setup() {
	# shellcheck source=../../src/domain/slot_execution.sh
	source "$BATS_TEST_DIRNAME/../../src/domain/slot_execution.sh"
	# shellcheck source=../../src/domain/remote_record.sh
	source "$BATS_TEST_DIRNAME/../../src/domain/remote_record.sh"
	export HOME="$BATS_TEST_TMPDIR/remote home"
	DIR="$HOME/.relay-gate/$RUN_ID/green"
	mkdir -p "$HOME" "$BATS_TEST_TMPDIR/work dir"
	IMPL="$BATS_TEST_TMPDIR/impl.sh"
}

teardown() {
	[ ! -s "$DIR/pid" ] || kill -KILL -- "-$(cut -d ' ' -f 1 "$DIR/pid")" 2>/dev/null || true
}

write_impl() {
	printf '%s\n' '#!/usr/bin/env bash' "$@" >"$IMPL"
	chmod +x "$IMPL"
}

@test "remote_record_prepare_form_初めての場合_本人だけが読めるディレクトリを作りyesと答えること" {
	remote_record_prepare_form "$RUN_ID" green
	run sh -c "$REMOTE_RECORD_COMMAND"
	[ "$output" = "relay-gate-record=yes" ]
	[ "$(stat -c %a "$DIR")" = 700 ]
}

@test "remote_record_prepare_form_番号の記録がある場合_existsと答えること" {
	mkdir -p "$DIR"
	echo x >"$DIR/pid"
	remote_record_prepare_form "$RUN_ID" green
	run sh -c "$REMOTE_RECORD_COMMAND"
	[ "$output" = "relay-gate-record=exists" ]
}

@test "remote_record_launch_form_引数に記号がある場合_そのまま届き終了コードと記録が残ること" {
	# Arrange
	write_impl 'pwd; printf "<%s>" "$@"; exit 9'
	mkdir -p "$DIR"
	remote_record_launch_form "$RUN_ID" green "$BATS_TEST_TMPDIR/work dir" "$IMPL" "it's" '$HOME' '' 'a b'
	# Act
	run sh -c "$REMOTE_RECORD_COMMAND"
	# Assert
	[ "$status" -eq 9 ]
	[ "$output" = "$BATS_TEST_TMPDIR/work dir
<it's><\$HOME><><a b>" ]
	[ "$(cat "$DIR/exitcode")" = 9 ]
	[[ "$(cat "$DIR/pid")" =~ ^[0-9]+\ [0-9]+\ [0-9a-f-]+$ ]]
}

@test "remote_record_launch_form_作業ディレクトリが無い場合_実装を起動せず記録も残さないこと" {
	write_impl ': >"$0.executed"'
	mkdir -p "$DIR"
	remote_record_launch_form "$RUN_ID" green /nonexistent "$IMPL"
	run sh -c "$REMOTE_RECORD_COMMAND"
	[ "$status" -ne 0 ]
	[ ! -e "$IMPL.executed" ]
	[ ! -e "$DIR/pid" ]
}

@test "remote_record_directory_run_idが契約の形でない場合_接続先のシェルに解釈させないこと" {
	remote_record_prepare_form 'x$(touch pwned)' green
	cd "$BATS_TEST_TMPDIR"
	run sh -c "$REMOTE_RECORD_COMMAND"
	[ "$output" = "relay-gate-record=yes" ]
	[ ! -e pwned ]
}

@test "remote_record_stop_form_実行中の場合_子プロセスも含めて止めてstoppedと答えること" {
	# Arrange
	write_impl 'sleep 60 &' 'echo x >"$0.ready"' 'wait'
	mkdir -p "$DIR"
	remote_record_launch_form "$RUN_ID" green / "$IMPL"
	sh -c "$REMOTE_RECORD_COMMAND" 3>&- &
	while [ ! -s "$IMPL.ready" ]; do sleep 0.1; done
	# Act
	remote_record_stop_form "$RUN_ID" green 5
	run sh -c "$REMOTE_RECORD_COMMAND"
	# Assert
	[ "$output" = "relay-gate-stop=stopped" ]
	local group
	group="$(cut -d ' ' -f 1 "$DIR/pid")"
	[ -z "$(ps -e -o pgid= -o stat= | awk -v g="$group" '$1 == g && $2 !~ /^Z/')" ]
}

@test "remote_record_stop_form_接続先が再起動していた場合_シグナルを送らずstoppedと答えること" {
	# Arrange: 今も動いている別のグループの番号に、違う boot_id を組み合わせる
	mkdir -p "$DIR"
	setsid sleep 60 3>&- &
	local other=$!
	echo "$other 1 00000000-0000-0000-0000-000000000000" >"$DIR/pid"
	# Act
	remote_record_stop_form "$RUN_ID" green 1
	run sh -c "$REMOTE_RECORD_COMMAND"
	# Assert
	[ "$output" = "relay-gate-stop=stopped" ]
	kill "$other"
}

@test "remote_record_stop_form_番号の記録が読めない場合_unconfirmedと答えること" {
	mkdir -p "$DIR"
	echo "1 1 x" >"$DIR/pid"
	remote_record_stop_form "$RUN_ID" green 1
	run sh -c "$REMOTE_RECORD_COMMAND"
	[ "$output" = "relay-gate-stop=unconfirmed" ]
	rm "$DIR/pid"
}

@test "remote_record_cleanup_form_記録がある場合_自分の記録とディレクトリだけを消すこと" {
	mkdir -p "$DIR" "$HOME/.relay-gate/other/green"
	touch "$DIR/pid" "$DIR/exitcode"
	remote_record_cleanup_form "$RUN_ID" green
	sh -c "$REMOTE_RECORD_COMMAND"
	[ "$(ls "$HOME/.relay-gate")" = other ]
}
