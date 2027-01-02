#!/usr/bin/env bats
# UC f0147a84(foreground slot の結果をジョブスケジューラへ中継する)× tier-facade: usecase/relay_foreground_result.sh の単体テスト。
# 対象: spec.md「処理フロー」「分岐条件一覧」「状態遷移一覧」/ tier-facade.md「出力契約」「UC ロジック」(エラーハンドリング・実行ログ)。
# 成果物は BATS_TEST_TMPDIR の実ファイル。RDB クライアント(psql)は PATH の先頭に置く記録用のスタブ
# (実 DB での確認は tier BDD の一時 PostgreSQL で行う)。時間を確かめるテスト、大きな入力を作るテストは書かない。

bats_require_minimum_version 1.5.0

setup() {
	local src="$BATS_TEST_DIRNAME/../../src" name
	for name in domain/cli_field domain/feature_flag domain/relay_gate_clock domain/parallel_run domain/slot_execution \
		gateway/filesystem_adapter gateway/run_lock gateway/execution_log gateway/rdb_client repository/runner_result_repo \
		repository/parallel_run_repo presentation/scheduler_response usecase/relay_foreground_result usecase/run_verification; do
		# shellcheck source=/dev/null
		source "$src/$name.sh"
	done
	RUN_ID="20260830T113000-JOB001-0123abcd"
	ROLE_DIR="$BATS_TEST_TMPDIR/artifacts/facade/$RUN_ID/blue"
	LOG_DIR="$BATS_TEST_TMPDIR/logs"
	LOG="$LOG_DIR/facade.sh.log"
	OUT="$BATS_TEST_TMPDIR/out"
	ERR="$BATS_TEST_TMPDIR/err"
	FAKE_BIN="$BATS_TEST_TMPDIR/bin"
	FAKE_PSQL_LOG="$BATS_TEST_TMPDIR/psql"
	mkdir -p "$ROLE_DIR" "$FAKE_BIN"
	printf 'processed 120 rows\n' >"$ROLE_DIR/stdout.log"
	printf 'warn: skipped 2 rows\n' >"$ROLE_DIR/stderr.log"
	printf '4\n' >"$ROLE_DIR/exitcode.txt"
	# 引数(1 行 1 引数)と SQL を記録し、RETURNING のある文には FAKE_PSQL_ROWS=0 でなければ 1 行を返すスタブ
	cat >"$FAKE_BIN/psql" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >>"$FAKE_PSQL_LOG.args"
sql="$(cat)"
printf '%s\n' "$sql" >>"$FAKE_PSQL_LOG.sql"
case "$sql" in *RETURNING*) [ "${FAKE_PSQL_ROWS:-1}" = 0 ] || echo row ;; esac
exit "${FAKE_PSQL_EXIT:-0}"
STUB
	chmod +x "$FAKE_BIN/psql"
	export FAKE_PSQL_LOG
	PATH="$FAKE_BIN:$PATH"
	execution_log_open facade.sh "$LOG_DIR"
}

# 中継の段を呼び、標準出力・標準エラーをファイルへ保存して、戻り値を RELAY_STATUS に載せる
# 引数: rapid_crosscheck_mode [conn_ref]
relay() {
	RELAY_STATUS=0
	relay_foreground_result "$RUN_ID" blue "$ROLE_DIR" >"$OUT" 2>"$ERR" || RELAY_STATUS=$?
	if [ "$RELAY_FOREGROUND_RESULT_RELAYED" = true ] && parallel_run_completes_on_relay "$1"; then
		relay_gate_clock_now
		relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
		LAUNCH_SLOTS_RUN_ID="$RUN_ID" LAUNCH_SLOTS_CONN_REF="$2" run_verification_complete "$RELAY_GATE_CLOCK_TEXT"
	fi
}

@test "relay_foreground_result_RAPID_CROSSCHECK_MODEがoffの場合_2ファイルを無加工で流しexitcodeの値を返して管理DBへ触れないこと" {
	# Act
	relay off

	# Assert
	[ "$RELAY_STATUS" -eq 4 ]
	cmp "$OUT" "$ROLE_DIR/stdout.log"
	cmp "$ERR" "$ROLE_DIR/stderr.log"
	[ ! -e "$FAKE_PSQL_LOG.args" ]
	grep -q "^facade.sh $RUN_ID [0-9T:-]* INFO relay started run_id=$RUN_ID role=blue exit_code=4 stdout_bytes=19 stderr_bytes=21$" "$LOG"
	grep -Eq "^facade.sh $RUN_ID [0-9T:-]* INFO relay finished run_id=$RUN_ID duration_ms=[0-9]+$" "$LOG"
	run ! grep -q "parallel_run status changed" "$LOG"
}

@test "relay_foreground_result_RAPID_CROSSCHECK_MODEがbackgroundの場合_中継後に条件付きUPDATEでCOMPLETEDにし実行ログに遷移を残すこと" {
	# Act(日時はホストで作りバインド値で渡す。RELAY_GATE_NOW のローカル表記が completed_at になる)
	TZ=UTC RELAY_GATE_NOW=2026-08-30T11:30:05Z relay background mgmt-db

	# Assert
	[ "$RELAY_STATUS" -eq 4 ]
	cmp "$OUT" "$ROLE_DIR/stdout.log"
	cmp "$ERR" "$ROLE_DIR/stderr.log"
	grep -qx "service='mgmt-db'" "$FAKE_PSQL_LOG.args"
	grep -qx "run_id=$RUN_ID" "$FAKE_PSQL_LOG.args"
	grep -qx "completed_at=2026-08-30T11:30:05" "$FAKE_PSQL_LOG.args"
	grep -q "^UPDATE parallel_runs SET status = 'COMPLETED', completed_at = :'completed_at'$" "$FAKE_PSQL_LOG.sql"
	grep -q "^WHERE run_id = :'run_id' AND status = 'RUNNING' RETURNING run_id;$" "$FAKE_PSQL_LOG.sql"
	[ "$(grep -c . "$FAKE_PSQL_LOG.sql")" -eq 2 ]
	grep -q " INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=$RUN_ID$" "$LOG"
	grep -q " INFO relay finished run_id=$RUN_ID duration_ms=0$" "$LOG"
	# 実行ログの順: relay started → relay finished → status changed
	[ "$(grep -n "relay finished" "$LOG" | cut -d: -f1)" -lt "$(grep -n "status changed" "$LOG" | cut -d: -f1)" ]
}

@test "relay_foreground_result_RAPID_CROSSCHECK_MODEがforegroundの場合_backgroundと同じくCOMPLETEDにすること" {
	# Act
	relay foreground mgmt-db

	# Assert
	[ "$RELAY_STATUS" -eq 4 ]
	grep -q " INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=$RUN_ID$" "$LOG"
}

@test "relay_foreground_result_COMPLETEDへの更新に失敗した場合_実行ログにERRORを残し終了コードと中継内容は変えないこと" {
	# Act(psql の終了コード 2 = 接続できない)
	FAKE_PSQL_EXIT=2 relay background mgmt-db

	# Assert
	[ "$RELAY_STATUS" -eq 4 ]
	cmp "$OUT" "$ROLE_DIR/stdout.log"
	cmp "$ERR" "$ROLE_DIR/stderr.log"
	grep -q " ERROR management db update failed table=parallel_runs run_id=$RUN_ID$" "$LOG"
	run ! grep -q "parallel_run status changed" "$LOG"
}

@test "relay_foreground_result_COMPLETEDへの更新が0件の場合_遷移したと記録せず実行ログにERRORを残すこと" {
	# Act
	FAKE_PSQL_ROWS=0 relay background mgmt-db

	# Assert
	[ "$RELAY_STATUS" -eq 4 ]
	cmp "$ERR" "$ROLE_DIR/stderr.log"
	grep -q " ERROR management db update failed table=parallel_runs run_id=$RUN_ID$" "$LOG"
	run ! grep -q "parallel_run status changed" "$LOG"
}

@test "relay_foreground_result_exitcode_txtが無い場合_error行とartifact_dir行だけをstderrに出し中継も更新もせず6を返すこと" {
	# Arrange
	rm "$ROLE_DIR/exitcode.txt"

	# Act
	relay background mgmt-db

	# Assert
	[ "$RELAY_STATUS" -eq 6 ]
	[ ! -s "$OUT" ]
	[ "$(cat "$ERR")" = "error: foreground runner result incomplete run_id=$RUN_ID role=blue
artifact_dir: $ROLE_DIR" ]
	[ ! -e "$FAKE_PSQL_LOG.args" ]
	grep -q " ERROR foreground runner result incomplete run_id=$RUN_ID role=blue artifact_dir: $ROLE_DIR$" "$LOG"
	run ! grep -q "relay started" "$LOG"
}

@test "relay_foreground_result_stderr_logが無い場合_完備違反としてstdout_logも流さず6を返すこと" {
	# Arrange
	rm "$ROLE_DIR/stderr.log"

	# Act
	relay off

	# Assert
	[ "$RELAY_STATUS" -eq 6 ]
	[ ! -s "$OUT" ]
	[ "$(head -1 "$ERR")" = "error: foreground runner result incomplete run_id=$RUN_ID role=blue" ]
}

@test "relay_foreground_result_成果物ディレクトリのパスに制御文字がある場合_artifact_dir行では可視表記にすること" {
	# Arrange
	local odd_dir="$BATS_TEST_TMPDIR/odd"$'\t'"dir"
	mkdir -p "$odd_dir"

	# Act
	RELAY_STATUS=0
	relay_foreground_result "$RUN_ID" blue "$odd_dir" >"$OUT" 2>"$ERR" || RELAY_STATUS=$?

	# Assert(2 行のまま。生のタブを出さない)
	[ "$RELAY_STATUS" -eq 6 ]
	[ "$(grep -c . "$ERR")" -eq 2 ]
	run ! grep -q $'\t' "$ERR"
}

@test "relay_foreground_result_標準出力へ流せない場合_実行ログにERRORを残しstderr_logは流して終了コードを変えずCOMPLETEDにしないこと" {
	# Act(標準出力を閉じて起動する。流し始めた後の失敗にあたる)
	RELAY_STATUS=0
	relay_foreground_result "$RUN_ID" blue "$ROLE_DIR" >&- 2>"$ERR" || RELAY_STATUS=$?

	# Assert
	[ "$RELAY_STATUS" -eq 4 ]
	[ "$RELAY_FOREGROUND_RESULT_RELAYED" = false ]
	cmp "$ERR" "$ROLE_DIR/stderr.log"
	grep -q " ERROR relay failed run_id=$RUN_ID role=blue file=stdout.log$" "$LOG"
	grep -q " INFO relay finished run_id=$RUN_ID duration_ms=" "$LOG"
	[ ! -e "$FAKE_PSQL_LOG.args" ]
}

@test "run_verification_終了コードと中断の印が両方ある場合_中継か受け取り手の終了を待つこと" {
	LAUNCH_SLOTS_RUN_DIR="${ROLE_DIR%/*}"
	RUN_STATE_RELAYED_FILE=relayed.txt
	RUN_STATE_RECEIVED_FILE=received.txt
	RUN_STATE_RECEIVER_LOCK_FILE=receiver.lock
	touch "$ROLE_DIR/aborted.txt"
	exec 9>"$LAUNCH_SLOTS_RUN_DIR/receiver.lock"
	flock -x 9

	run -2 run_verification_check_foreground_settled "$ROLE_DIR"

	touch "$LAUNCH_SLOTS_RUN_DIR/received.txt"
	run -0 run_verification_check_foreground_settled "$ROLE_DIR"
	rm "$LAUNCH_SLOTS_RUN_DIR/received.txt"
	touch "$LAUNCH_SLOTS_RUN_DIR/relayed.txt"
	run -0 run_verification_check_foreground_settled "$ROLE_DIR"
}
