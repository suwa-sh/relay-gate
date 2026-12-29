#!/usr/bin/env bats
# 常駐する final-crosscheck-worker.sh の統合テスト(実プロセス。管理 DB は、つながらない接続先)。
# 出典: UC「確報比較依頼を claim する」poll サイクル

setup() {
	WORKER="$BATS_TEST_DIRNAME/../../bin/final-crosscheck-worker.sh"
	export RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR" RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/log" PGSERVICEFILE="$BATS_TEST_TMPDIR/service.conf"
	printf '[db]\nhost=%s/none\n' "$BATS_TEST_TMPDIR" >"$PGSERVICEFILE"
	LOG="$RELAY_GATE_LOG_DIR/final-crosscheck-worker.sh.log"
}

teardown() {
	kill -9 "$PID" 2>/dev/null || true
}

# 引数: 間隔
start_worker() {
	printf 'FINAL_DB_CONN_REF=db\nFINAL_COMPARE_COMMAND=/bin/true\nFINAL_WORKER_POLL_INTERVAL_SEC=%s\n' "$1" >"$BATS_TEST_TMPDIR/final-crosscheck.env"
	"$WORKER" --worker-id w1 2>"$BATS_TEST_TMPDIR/err" 3>&- &
	PID=$!
}

# 引数: 接続に失敗した行の数
wait_failures() {
	local i
	for ((i = 0; i < 100; i++)); do
		if [ -e "$LOG" ] && [ "$(grep -c 'management db connection failed worker_id=w1' "$LOG")" -ge "$1" ]; then
			return 0
		fi
		sleep 0.1
	done
	return 1
}

@test "常駐_管理DBにつながらない場合_終わらずに次の間隔でまた試すこと" {
	start_worker 1
	wait_failures 2
	kill -0 "$PID"
}

@test "常駐_待っているあいだにTERMを受けた場合_間隔を待たずに0で終わること" {
	local status=0 started
	start_worker 600
	wait_failures 1
	started="$SECONDS"
	kill -TERM "$PID"
	wait "$PID" || status=$?
	[ "$status" -eq 0 ]
	[ "$((SECONDS - started))" -le 5 ]
}
