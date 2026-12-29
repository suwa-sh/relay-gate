#!/usr/bin/env bats
# gateway/local_process.sh の単体テスト(実プロセス・実ロック)。
# 出典: cli-command-contract.yaml shared_rules.local_record.alive_check・shared_rules.running_lock

setup() {
	source "$BATS_TEST_DIRNAME/../../src/gateway/implementation_process.sh"
	source "$BATS_TEST_DIRNAME/../../src/gateway/local_process.sh"
	DIR="$BATS_TEST_TMPDIR"
	read -r HOST </proc/sys/kernel/hostname
	read -r BOOT </proc/sys/kernel/random/boot_id
	NAMESPACE="$(readlink /proc/self/ns/pid)"
	setsid sleep 600 3>&- &
	GROUP=$!
	until [ "$(ps -o pgid= -p "$GROUP" | tr -d ' ')" = "$GROUP" ]; do sleep 0.1; done
	START="$(cut -d' ' -f22 "/proc/$GROUP/stat")"
}

teardown() {
	kill -KILL -- "-$GROUP" 2>/dev/null || true
}

# 引数: 期待 impl-process.txt の中身
assert_record() {
	echo "$2" >"$DIR/impl-process.txt"
	local_process_check_record "$DIR"
	[ "$LOCAL_PROCESS_STATE" = "$1" ] || {
		echo "$2: $LOCAL_PROCESS_STATE"
		return 1
	}
}

@test "手元の記録_番号とホストを確かめる場合_動いているか止まっているか分からないかが決まること" {
	assert_record running "$GROUP $START $HOST $BOOT $NAMESPACE no"
	assert_record stopped "$GROUP 1 $HOST $BOOT $NAMESPACE no"
	assert_record stopped "$GROUP $START $HOST other-boot $NAMESPACE no"
	assert_record unknown "$GROUP $START other-host $BOOT $NAMESPACE no"
	assert_record unknown "$GROUP $START $HOST $BOOT pid:[1] no"
	assert_record unknown "broken"
}

@test "手元の記録_ファイルが無い場合_unknownであること" {
	local_process_check_record "$DIR/missing"
	[ "$LOCAL_PROCESS_STATE" = unknown ]
}

@test "running.lock_保持の有無の場合_runningとstoppedになりロックを残さないこと" {
	echo blue >"$DIR/running.lock"
	local_process_check_lock "$DIR/running.lock"
	[ "$LOCAL_PROCESS_STATE" = stopped ]
	exec 8>>"$DIR/running.lock"
	flock -n -x 8
	local_process_check_lock "$DIR/running.lock"
	[ "$LOCAL_PROCESS_STATE" = running ]
	exec 8>&-
	local_process_check_lock "$DIR/missing/running.lock"
	[ "$LOCAL_PROCESS_STATE" = unknown ]
	[ "$(cat "$DIR/running.lock")" = blue ]
}
