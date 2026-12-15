#!/usr/bin/env bats
# UC 5ebe8db7(実装スクリプトを実行して Runner Result を出力する)× tier-facade: repository/runner_result_repo.sh と、
# その下の gateway/filesystem_adapter.sh の一時ファイルの関数(prepare_tmp / publish_tmp / append_tmp)の単体テスト。
# 対象: tier-facade.md「出力契約」(成果物の表 / 状態導出規則)「UC ロジック」(クラッシュ耐性: mv の順序)、
#       spec.md「分岐条件一覧」(成果物公開判定 / slot 実行の状態導出規則)。
# 実ファイルで確かめる(書くのは BATS_TEST_TMPDIR だけ)。mv は先がディレクトリだと中へ移して成功を返すため、その場合も確かめる。

bats_require_minimum_version 1.5.0

setup() {
	local src="$BATS_TEST_DIRNAME/../../src"
	# shellcheck source=/dev/null
	source "$src/domain/slot_execution.sh"
	# shellcheck source=/dev/null
	source "$src/gateway/filesystem_adapter.sh"
	# shellcheck source=/dev/null
	source "$src/repository/runner_result_repo.sh"
	ROLE_DIR="$BATS_TEST_TMPDIR/facade/r1/green"
}

@test "runner_result_repo_open_roleディレクトリが無い場合_作ってstarted-at_txtを公開し空の一時ファイルを2つ用意すること" {
	# Act
	runner_result_repo_open "$ROLE_DIR" "2026-08-30T11:30:00Z"

	# Assert
	[ "$(cat "$ROLE_DIR/started-at.txt")" = "2026-08-30T11:30:00Z" ]
	[ "$RUNNER_RESULT_REPO_STDOUT_TMP" = "$ROLE_DIR/stdout.log.tmp" ]
	[ "$RUNNER_RESULT_REPO_STDERR_TMP" = "$ROLE_DIR/stderr.log.tmp" ]
	[ -f "$ROLE_DIR/stdout.log.tmp" ] && [ ! -s "$ROLE_DIR/stdout.log.tmp" ]
	[ -f "$ROLE_DIR/stderr.log.tmp" ] && [ ! -s "$ROLE_DIR/stderr.log.tmp" ]
	[ ! -e "$ROLE_DIR/stdout.log" ] && [ ! -e "$ROLE_DIR/stderr.log" ] && [ ! -e "$ROLE_DIR/exitcode.txt" ]
}

@test "runner_result_repo_open_前回の途中の成果物が残っている場合_置き換えて今回の実行のものでない確定名を残さないこと" {
	# Arrange(exitcode.txt を公開する前に落ちた前回の runner の残り)
	mkdir -p "$ROLE_DIR"
	printf '%s\n' "2026-08-30T00:00:00Z" >"$ROLE_DIR/started-at.txt"
	printf '%s\n' "old out" >"$ROLE_DIR/stdout.log"
	printf '%s\n' "old partial" >"$ROLE_DIR/stderr.log.tmp"

	# Act
	runner_result_repo_open "$ROLE_DIR" "2026-08-30T11:30:00Z"

	# Assert
	[ "$(cat "$ROLE_DIR/started-at.txt")" = "2026-08-30T11:30:00Z" ]
	[ ! -e "$ROLE_DIR/stdout.log" ]
	[ ! -s "$ROLE_DIR/stderr.log.tmp" ]
}

@test "runner_result_repo_open_一時ファイルか確定名の名前にディレクトリがある場合_1を返すこと" {
	# Arrange / Act / Assert
	local name
	for name in stdout.log.tmp stderr.log.tmp stdout.log stderr.log started-at.txt; do
		rm -rf "$ROLE_DIR"
		mkdir -p "$ROLE_DIR/$name"
		run -1 runner_result_repo_open "$ROLE_DIR" "2026-08-30T11:30:00Z"
		[ -d "$ROLE_DIR/$name" ]
	done
}

@test "runner_result_repo_publish_実装の出力が一時ファイルにある場合_3ファイルを確定名へ移して一時ファイルを残さないこと" {
	# Arrange
	runner_result_repo_open "$ROLE_DIR" "2026-08-30T11:30:00Z"
	printf '%s\n' "done" >"$RUNNER_RESULT_REPO_STDOUT_TMP"
	printf '%s' "warn without newline" >"$RUNNER_RESULT_REPO_STDERR_TMP"

	# Act
	runner_result_repo_publish "$ROLE_DIR" 4

	# Assert(実装の出力は 1 バイトも変えない)
	[ "$(cat "$ROLE_DIR/stdout.log")" = "done" ]
	[ "$(od -An -c "$ROLE_DIR/stderr.log" | tr -d ' \n')" = "warnwithoutnewline" ]
	[ "$(cat "$ROLE_DIR/exitcode.txt")" = "4" ]
	[ "$(wc -l <"$ROLE_DIR/exitcode.txt" | tr -d ' ')" = "1" ]
	[ -z "$(find "$ROLE_DIR" -name '*.tmp')" ]
}

@test "runner_result_repo_publish_stderr_logの確定名にディレクトリが置かれた場合_exitcode_txtを公開せず実装の出力を失わないこと" {
	# Arrange(一時ファイルを用意した後に、確定名へディレクトリが置かれた)
	runner_result_repo_open "$ROLE_DIR" "2026-08-30T11:30:00Z"
	printf '%s\n' "kept" >"$RUNNER_RESULT_REPO_STDERR_TMP"
	mkdir "$ROLE_DIR/stderr.log"

	# Act
	run -1 runner_result_repo_publish "$ROLE_DIR" 0

	# Assert(mv は先がディレクトリだと中へ移して成功を返す。中へ移していないこと)
	[ ! -e "$ROLE_DIR/exitcode.txt" ]
	[ -z "$(ls -A "$ROLE_DIR/stderr.log")" ]
	[ "$(cat "$ROLE_DIR/stderr.log.tmp")" = "kept" ]
	[ -f "$ROLE_DIR/stdout.log" ]
}

@test "runner_result_repo_publish_exitcode_txtの確定名にディレクトリがある場合_1を返して中へ書かないこと" {
	# Arrange
	runner_result_repo_open "$ROLE_DIR" "2026-08-30T11:30:00Z"
	mkdir "$ROLE_DIR/exitcode.txt"

	# Act
	run -1 runner_result_repo_publish "$ROLE_DIR" 0

	# Assert
	[ -z "$(ls -A "$ROLE_DIR/exitcode.txt")" ]
}

@test "runner_result_repo_append_stderr_実装のstderrが改行で終わっていない場合_改行を入れてから行を足すこと" {
	# Arrange
	runner_result_repo_open "$ROLE_DIR" "2026-08-30T11:30:00Z"
	printf '%s' "ssh: connect refused" >"$RUNNER_RESULT_REPO_STDERR_TMP"

	# Act
	runner_result_repo_append_stderr "$ROLE_DIR" "error: ssh failed host=h user=u exit_code=6"

	# Assert
	[ "$(cat "$ROLE_DIR/stderr.log.tmp")" = "ssh: connect refused
error: ssh failed host=h user=u exit_code=6" ]
	[ "$(tail -c 1 "$ROLE_DIR/stderr.log.tmp" | od -An -c | tr -d ' ')" = '\n' ]
}

@test "runner_result_repo_append_stderr_実装のstderrが空か改行で終わっている場合_余分な空行を入れないこと" {
	# Arrange
	runner_result_repo_open "$ROLE_DIR" "2026-08-30T11:30:00Z"

	# Act / Assert
	runner_result_repo_append_stderr "$ROLE_DIR" "first"
	[ "$(cat "$ROLE_DIR/stderr.log.tmp")" = "first" ]
	runner_result_repo_append_stderr "$ROLE_DIR" "second"
	[ "$(cat "$ROLE_DIR/stderr.log.tmp")" = "first
second" ]
}

@test "runner_result_repo_append_stderr_一時ファイルが無い場合_1を返して作らないこと" {
	# Arrange
	mkdir -p "$ROLE_DIR"

	# Act
	run -1 runner_result_repo_append_stderr "$ROLE_DIR" "line"

	# Assert
	[ ! -e "$ROLE_DIR/stderr.log.tmp" ]
}

@test "runner_result_repo_publish_rejection_started-at_txtが既にある場合_書き換えずに3ファイルを揃えること" {
	# Arrange(先に起動した runner の started-at.txt)
	mkdir -p "$ROLE_DIR"
	printf '%s\n' "2026-08-30T00:00:00Z" >"$ROLE_DIR/started-at.txt"

	# Act
	runner_result_repo_publish_rejection "$ROLE_DIR" 2 "error: restored run already started run_id=r1 role=green"

	# Assert
	[ "$(cat "$ROLE_DIR/started-at.txt")" = "2026-08-30T00:00:00Z" ]
	[ ! -s "$ROLE_DIR/stdout.log" ]
	[ "$(cat "$ROLE_DIR/stderr.log")" = "error: restored run already started run_id=r1 role=green" ]
	[ "$(cat "$ROLE_DIR/exitcode.txt")" = "2" ]
}

@test "runner_result_repo_is_started_started-at_txtの有無の場合_あるときだけ真であること" {
	# Arrange / Act / Assert
	mkdir -p "$ROLE_DIR"
	run ! runner_result_repo_is_started "$ROLE_DIR"
	: >"$ROLE_DIR/started-at.txt"
	run -0 runner_result_repo_is_started "$ROLE_DIR"
}

@test "runner_result_repo_slot_status_成果物ディレクトリの組合せの場合_ファイル正本から状態を導出すること" {
	# Arrange / Act / Assert(exitcode.txt=0 / 4 / aborted.txt のみ / どちらも無し / 両方)
	mkdir -p "$ROLE_DIR"
	runner_result_repo_slot_status "$ROLE_DIR"
	[ "$SLOT_EXECUTION_STATUS" = "RUNNING" ]

	: >"$ROLE_DIR/aborted.txt"
	runner_result_repo_slot_status "$ROLE_DIR"
	[ "$SLOT_EXECUTION_STATUS" = "ABORTED" ]

	printf '%s\n' 0 >"$ROLE_DIR/exitcode.txt"
	runner_result_repo_slot_status "$ROLE_DIR"
	[ "$SLOT_EXECUTION_STATUS" = "SUCCEEDED" ]

	rm "$ROLE_DIR/aborted.txt"
	runner_result_repo_slot_status "$ROLE_DIR"
	[ "$SLOT_EXECUTION_STATUS" = "SUCCEEDED" ]

	printf '%s\n' 4 >"$ROLE_DIR/exitcode.txt"
	runner_result_repo_slot_status "$ROLE_DIR"
	[ "$SLOT_EXECUTION_STATUS" = "FAILED" ]

	printf '%s\n' "not a number" >"$ROLE_DIR/exitcode.txt"
	runner_result_repo_slot_status "$ROLE_DIR"
	[ "$SLOT_EXECUTION_STATUS" = "FAILED" ]
}
