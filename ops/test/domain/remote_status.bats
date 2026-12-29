#!/usr/bin/env bats
# domain/remote_status.sh の単体テスト。接続先へ渡す文字列は、手元の POSIX のシェルに解釈させて確かめる。
# 出典: cli-command-contract.yaml shared_rules.remote_record.alive_check、commands[list-anomalies.sh].notes

setup() {
	source "$BATS_TEST_DIRNAME/../../src/domain/remote_status.sh"
	export HOME="$BATS_TEST_TMPDIR/home"
	BOOT="$(cat /proc/sys/kernel/random/boot_id)"
	RECORD="$HOME/.relay-gate/run-1/blue"
	mkdir -p "$RECORD"
}

teardown() {
	[ -z "${GROUP:-}" ] || kill -KILL -- "-$GROUP" 2>/dev/null || true
}

# 別のプロセスグループで動き続けるプロセスを始める。結果は GROUP と START
start_group() {
	setsid sleep 600 3>&- &
	GROUP=$!
	until [ "$(ps -o pgid= -p "$GROUP" | tr -d ' ')" = "$GROUP" ]; do sleep 0.1; done
	START="$(cut -d' ' -f22 "/proc/$GROUP/stat")"
}

# 引数: 期待する「状態 終了コード」
assert_status() {
	remote_status_collect "$(printf 'run-1 blue\n' | sh -c "$REMOTE_STATUS_COMMAND")"
	[ "${REMOTE_STATUS["run-1/blue"]}" = "$1" ] || {
		echo "actual: ${REMOTE_STATUS["run-1/blue"]}"
		return 1
	}
}

@test "接続先の記録_プロセスが残っている場合_runningであること" {
	start_group
	echo "$GROUP $START $BOOT" >"$RECORD/pid"
	assert_status "running -"
}

@test "接続先の記録_番号の使い回しの場合_stoppedであること" {
	start_group
	echo "$GROUP 1 $BOOT" >"$RECORD/pid"
	assert_status "stopped -"
}

@test "接続先の記録_接続先が再起動した場合_stoppedであること" {
	start_group
	echo "$GROUP $START other-boot" >"$RECORD/pid"
	assert_status "stopped -"
}

@test "接続先の記録_終了コードがある場合_プロセスによらずその値であること" {
	start_group
	echo "$GROUP $START $BOOT" >"$RECORD/pid"
	echo 255 >"$RECORD/exitcode"
	assert_status "stopped 255"
}

@test "接続先の記録_番号も終了コードも読めない場合_unknownであること" {
	assert_status "unknown -"
	echo "0 1 $BOOT" >"$RECORD/pid"
	: >"$RECORD/exitcode"
	assert_status "unknown -"
	rm -r "$HOME/.relay-gate"
	assert_status "unknown -"
}

@test "接続先の記録_複数の実行の場合_1回でまとめて答え案内の行を無視すること" {
	mkdir -p "$HOME/.relay-gate/run-2/green"
	echo 0 >"$HOME/.relay-gate/run-2/green/exitcode"
	remote_status_collect "Welcome to host$(printf 'run-1 blue\nrun-2 green\n' | sh -c "$REMOTE_STATUS_COMMAND")"
	[ "${#REMOTE_STATUS[@]}" -eq 2 ]
	[ "${REMOTE_STATUS["run-2/green"]}" = "stopped 0" ]
}
