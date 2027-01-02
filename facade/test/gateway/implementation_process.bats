#!/usr/bin/env bats
# gateway/implementation_process.sh の単体テスト(実プロセス)。
# 出典: cli-command-contract.yaml shared_rules の local_record / running_lock / stop_processing、
#       UC「実装スクリプトを実行して Runner Result を出力する」tier-facade.md「実装の動く環境は直接起動したときと変わらない」(ローカル実行の分)

setup() {
	local src="$BATS_TEST_DIRNAME/../../src" file
	for file in gateway/filesystem_adapter gateway/pause gateway/implementation_process; do
		# shellcheck disable=SC1090
		source "$src/$file.sh"
	done
	DIR="$BATS_TEST_TMPDIR/role"
	IMPL="$BATS_TEST_TMPDIR/impl.sh"
	mkdir -p "$DIR"
}

teardown() {
	[ -z "${IMPLEMENTATION_PROCESS_PID:-}" ] || kill -KILL -- "-$IMPLEMENTATION_PROCESS_PID" 2>/dev/null || true
}

write_impl() {
	printf '%s\n' '#!/usr/bin/env bash' "$@" >"$IMPL"
	chmod +x "$IMPL"
}

# 引数: record_dir work_dir [arg...]
launch() {
	local record="$1" work="$2"
	shift 2
	implementation_process_launch "$record" "$work" "" "$DIR/out" "$DIR/err" "$IMPL" "$@"
}

wait_file() {
	local i
	for ((i = 0; i < 100; i++)); do
		[ -s "$1" ] && return 0
		sleep 0.1
	done
	return 1
}

@test "implementation_process_launch_終わった場合_終了コードと記録と出力が残ること" {
	# Arrange
	write_impl 'printf "<%s>" "$@"' 'echo e >&2' 'pwd >"$1"' 'exit 4'
	mkdir "$BATS_TEST_TMPDIR/work dir"
	# Act
	launch "$DIR" "$BATS_TEST_TMPDIR/work dir" "$DIR/pwd" "a b" '$HOME' ''
	implementation_process_wait 10
	# Assert
	[ "$IMPLEMENTATION_PROCESS_EXIT_CODE" -eq 4 ]
	[ "$(cat "$DIR/impl-exitcode.txt")" = 4 ]
	[ "$(cat "$DIR/out")" = "<$DIR/pwd><a b><\$HOME><>" ]
	[ "$(cat "$DIR/err")" = e ]
	[ "$(cat "$DIR/pwd")" = "$BATS_TEST_TMPDIR/work dir" ]
	[[ "$(cat "$DIR/impl-process.txt")" =~ ^[0-9]+\ [0-9]+\ [^\ ]+\ [0-9a-f-]+\ pid:\[[0-9]+\]\ no$ ]]
}

@test "implementation_process_launch_実装の環境の場合_標準入力とumaskとシグナルの受け方が直接起動と同じこと" {
	# Arrange
	write_impl 'umask' 'grep SigIgn /proc/$$/status' 'readlink /proc/$$/fd/0' 'ls /proc/$$/fd | sort -n | tr "\n" " "'
	umask 027
	"$IMPL" </dev/null >"$DIR/direct"
	# Act
	launch "$DIR" ""
	implementation_process_wait 10
	# Assert
	diff "$DIR/direct" "$DIR/out"
}

@test "implementation_process_launch_実装がシグナルで終わった場合_128に番号を足した値でstderrに何も混ぜないこと" {
	# Arrange
	write_impl 'kill -KILL $$'
	# Act
	launch "$DIR" ""
	implementation_process_wait 10
	# Assert
	[ "$IMPLEMENTATION_PROCESS_EXIT_CODE" -eq 137 ]
	[ "$(cat "$DIR/impl-exitcode.txt")" = 137 ]
	[ ! -s "$DIR/err" ]
}

@test "implementation_process_launch_記録なしの場合_ファイルを書かず終了コードが分かること" {
	# Arrange
	write_impl 'exit 9'
	# Act
	launch "" ""
	implementation_process_wait 10
	# Assert
	[ "$IMPLEMENTATION_PROCESS_EXIT_CODE" -eq 9 ]
	[ ! -e "$DIR/impl-process.txt" ]
	[ ! -e "$DIR/impl-exitcode.txt" ]
}

@test "implementation_process_wait_まだ動いている場合_1を返すこと" {
	write_impl 'sleep 30'
	launch "$DIR" ""
	run implementation_process_wait 0.2
	[ "$status" -eq 1 ]
}

@test "implementation_process_stop_group_TERMを無視する子孫がいる場合_KILLで残らず止めること" {
	# Arrange
	write_impl "trap '' TERM" 'sleep 60 &' ': >"$1"; echo x >"$1"' 'while :; do sleep 0.1; done'
	launch "$DIR" "" "$DIR/ready"
	wait_file "$DIR/ready"
	wait_file "$DIR/impl-process.txt"
	implementation_process_read_record "$DIR"
	# Act
	implementation_process_stop_group "$IMPLEMENTATION_PROCESS_GROUP" "$IMPLEMENTATION_PROCESS_START_TIME" 1
	# Assert
	run implementation_process_group_is_alive "$IMPLEMENTATION_PROCESS_GROUP"
	[ "$status" -eq 1 ]
}

@test "implementation_process_group_is_alive_開始時刻が違う場合_番号の使い回しとして残っていないとみなすこと" {
	# Arrange
	write_impl 'sleep 30'
	launch "$DIR" ""
	wait_file "$DIR/impl-process.txt"
	implementation_process_read_record "$DIR"
	# Act / Assert
	implementation_process_group_is_alive "$IMPLEMENTATION_PROCESS_GROUP" "$IMPLEMENTATION_PROCESS_START_TIME"
	run implementation_process_group_is_alive "$IMPLEMENTATION_PROCESS_GROUP" 1
	[ "$status" -eq 1 ]
}

@test "implementation_process_read_record_別のホストか再起動前の記録の場合_使わないこと" {
	local host boot namespace
	host="$(cat /proc/sys/kernel/hostname)"
	boot="$(cat /proc/sys/kernel/random/boot_id)"
	namespace="$(readlink /proc/self/ns/pid)"
	local record
	for record in "123 1 other-host $boot $namespace no" "123 1 $host 00000000-0000 $namespace no" "123 1 $host $boot pid:[1] no" \
		"1 1 $host $boot $namespace no" "x 1 $host $boot $namespace no" ""; do
		printf '%s\n' "$record" >"$DIR/impl-process.txt"
		run implementation_process_read_record "$DIR"
		[ "$status" -eq 1 ]
	done
}

@test "implementation_process_launch_RELAY_GATE_JOB_PATHがある場合_実装のPATHを元の値に戻すこと" {
	# Arrange
	local record
	write_impl 'echo "$PATH ${RELAY_GATE_JOB_PATH-unset}"'
	export RELAY_GATE_JOB_PATH="$PATH:/job/bin"
	for record in "$DIR" ""; do
		: >"$DIR/out"
		# Act
		launch "$record" ""
		implementation_process_wait 10
		# Assert
		[ "$IMPLEMENTATION_PROCESS_EXIT_CODE" -eq 0 ]
		[ "$(cat "$DIR/out")" = "$RELAY_GATE_JOB_PATH unset" ]
	done
	[[ "$(cat "$DIR/impl-process.txt")" == *" no" ]]
}
