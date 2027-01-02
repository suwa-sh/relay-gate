#!/usr/bin/env bats
# shellcheck disable=SC2016,SC2030,SC2031  # スタブと実装スクリプトの本文は展開させずに渡す。EXTRA_ENV / RAPID_MODE はテストごとの設定
# UC 5ebe8db7 × tier-facade: 標準の slot runner の実行フェーズのうち、standard_runner_exec.bats(S2 の足場)が扱わない経路の単体テスト
# (S4 の tier 実装で足した。入口から見える振る舞い)。
# 仕様: tier-facade.md「UC ロジック」(バリデーション / エラーハンドリング / 冪等性)「データモデル変更」/
#       spec.md「分岐条件一覧」(速報クロスチェック有効判定 / リラン由来 run の終端 / リランの実行設定復元)。
# 管理 DB への書き込みそのもの(行の値)は tier BDD が一時 PostgreSQL で確かめる。ここでは、RDB クライアント CLI(psql)を
# PATH の先頭のスタブに置き換え、「渡す値」「失敗・0 件のときに終了コードを変えないこと」「実行ログ」を確かめる。
# SSH は実ホストへ接続しない(runner_stubs.bash の ssh のスタブ)。時間を確かめるテスト、大きな入力を作るテストは書かない。

bats_require_minimum_version 1.5.0

RUN_ID="20260830T113000-JOB001-3f9a1c2e"
RESTORE_RUN_ID="20260830T150000-JOB001-9b8c7d6e"
HEADER_LOCAL_5="job_id,work_dir,script,fixed_params,hang_detect_limit_minutes"

setup() {
	load runner_stubs
	install_ssh_stub
	HOME_DIR="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
	RUNNER="$HOME_DIR/runners/standard-runner.sh"
	CONFIG_DIR="$BATS_TEST_TMPDIR/config"
	ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts"
	LOG_DIR="$BATS_TEST_TMPDIR/logs"
	RUNNER_LOG="$LOG_DIR/standard-runner.sh.log"
	WORK_DIR="$BATS_TEST_TMPDIR/work"
	IMPL="$BATS_TEST_TMPDIR/impl/job001.sh"
	IMPL_MARK="$BATS_TEST_TMPDIR/impl/executed"
	PSQL_RECORD="$BATS_TEST_TMPDIR/psql-calls"
	NOTICE_RUNNER="$BATS_TEST_TMPDIR/rapid-crosscheck-runner.sh"
	mkdir -p "$CONFIG_DIR" "$ARTIFACT_ROOT" "$LOG_DIR" "$WORK_DIR" "$(dirname "$IMPL")"
	printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >"$NOTICE_RUNNER"
	chmod +x "$NOTICE_RUNNER"
	RAPID_MODE=off
	EXTRA_ENV=()
}

write_impl() {
	{
		printf '%s\n' '#!/usr/bin/env bash'
		printf ': >%q\n' "$IMPL_MARK"
		printf '%s\n' "$@"
	} >"$IMPL"
	chmod +x "$IMPL"
}

# RDB クライアント CLI(psql)のスタブ。呼び出しごとに「call」・起動引数・標準入力の SQL を記録し、引数の本文を実行する($sql に SQL)
write_psql_stub() {
	{
		printf '%s\n' '#!/usr/bin/env bash' 'sql="$(cat)"'
		printf '{ echo call; printf "arg=%%s\\n" "$@"; printf "sql=%%s\\n" "$sql"; } >>%q\n' "$PSQL_RECORD"
		printf '%s\n' "$@"
	} >"$RUNNER_STUB_BIN/psql"
	chmod +x "$RUNNER_STUB_BIN/psql"
}

write_local_job_map() {
	printf '%s\n' "$HEADER_LOCAL_5" "JOB001,$WORK_DIR,$IMPL,[],0" >"$CONFIG_DIR/green-job-map.csv"
}

# 速報クロスチェックが有効な起動の設定(完了通知の送信先と管理 DB 接続の参照名)
enable_rapid_crosscheck() {
	RAPID_MODE=background
	EXTRA_ENV+=(RAPID_CROSSCHECK_RUNNER="$NOTICE_RUNNER")
	printf '%s\n' 'RAPID_DB_CONN_REF=mgmt-db' >"$CONFIG_DIR/rapid-crosscheck.env"
}

run_slot_runner() {
	local run_id="$1"
	shift
	mkdir -p "$ARTIFACT_ROOT/facade/$run_id/green"
	local -a env_args=(
		PATH="$PATH"
		RELAY_GATE_CONFIG_DIR="$CONFIG_DIR"
		RELAY_GATE_ARTIFACT_ROOT="$ARTIFACT_ROOT"
		RELAY_GATE_LOG_DIR="$LOG_DIR"
	)
	if [ "$RAPID_MODE" != unset ]; then
		env_args+=(RAPID_CROSSCHECK_MODE="$RAPID_MODE")
	fi
	run --separate-stderr env -i "${env_args[@]}" ${EXTRA_ENV[@]+"${EXTRA_ENV[@]}"} "$RUNNER" --run-id "$run_id" --job-id JOB001 --role green "$@"
	[ -z "$output" ]
	[ -z "$stderr" ]
}

# 通常起動(ジョブマップのローカル実行の行)
run_normal() {
	write_local_job_map
	EXTRA_ENV+=(GREEN_IMPL=v2)
	run_slot_runner "$RUN_ID" "$@"
}

# 復元起動で読む execution-spec.json(slots.green はローカル実行)。第 1 引数 = parent_run_id の JSON の字面、第 2 引数 = run_id、
# 第 3 引数 = slots.green.mode
write_restored_spec() {
	local parent="${1:-\"$RUN_ID\"}" run_id="${2:-$RESTORE_RUN_ID}" slot_mode="${3:-background}"
	RESTORED_SPEC="$ARTIFACT_ROOT/facade/$RESTORE_RUN_ID/execution-spec.json"
	mkdir -p "$(dirname "$RESTORED_SPEC")"
	cat >"$RESTORED_SPEC" <<SPEC
{
  "schema_version": "1",
  "run_id": "$run_id",
  "parent_run_id": $parent,
  "job_id": "JOB001",
  "params": ["x"],
  "rapid_crosscheck_mode": "background",
  "slots": {
    "green": {
      "mode": "$slot_mode", "host": null, "user": null, "script": "$IMPL", "work_dir": "$WORK_DIR", "fixed_params": [],
      "hang_detect_limit_minutes": 60, "credential_ref": null, "map_version": null, "impl_version": "v2",
      "finalized_at": "2026-08-30T11:30:00Z"
    }
  }
}
SPEC
}

run_restored() {
	run_slot_runner "$RESTORE_RUN_ID" "$@" --execution-spec "$RESTORED_SPEC"
}

log_has() {
	grep -qE "^standard-runner\.sh $1 [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2} $2\$" "$RUNNER_LOG"
}

psql_calls() {
	grep -c '^call$' "$PSQL_RECORD"
}

# ---- 管理 DB の終端の更新 ----

@test "実行フェーズ_速報クロスチェックが有効で実装が0で終わった場合_参照名とSUCCEEDEDと終了コードとローカル日時を渡してslot_executionsを1回更新すること" {
	# Arrange(スタブは更新した行を返す)
	write_impl 'exit 0'
	enable_rapid_crosscheck
	write_psql_stub 'echo green'
	EXTRA_ENV+=(RELAY_GATE_NOW=2026-08-30T11:30:00Z TZ=UTC)

	# Act
	run_normal --mode background

	# Assert(通常起動は parent_run_id が無いので parallel_runs は更新しない)
	[ "$status" -eq 0 ]
	[ "$(psql_calls)" = "1" ]
	grep -qxF "arg=service='mgmt-db'" "$PSQL_RECORD"
	grep -qxF "arg=run_id=$RUN_ID" "$PSQL_RECORD"
	grep -qxF "arg=slot=green" "$PSQL_RECORD"
	grep -qxF "arg=status=SUCCEEDED" "$PSQL_RECORD"
	grep -qxF "arg=exit_code=0" "$PSQL_RECORD"
	grep -qxF "arg=completed_at=2026-08-30T11:30:00" "$PSQL_RECORD"
	grep -qF "UPDATE slot_executions" "$PSQL_RECORD"
	grep -qF "status = 'RUNNING'" "$PSQL_RECORD"
	run ! grep -qiE 'INSERT|now\(\)|parallel_runs' "$PSQL_RECORD"
	run ! grep -qE ' (WARN|ERROR) management db' "$RUNNER_LOG"
}

@test "実行フェーズ_速報クロスチェックが有効で実装が4で終わり更新が0件の場合_FAILEDを渡しWARNを残して終了コード4のままであること" {
	# Arrange(スタブは行を返さない = 更新 0 件)
	write_impl 'exit 4'
	enable_rapid_crosscheck
	write_psql_stub 'exit 0'

	# Act
	run_normal --mode background

	# Assert
	[ "$status" -eq 4 ]
	[ "$(cat "$ARTIFACT_ROOT/facade/$RUN_ID/green/exitcode.txt")" = "4" ]
	grep -qxF "arg=status=FAILED" "$PSQL_RECORD"
	grep -qxF "arg=exit_code=4" "$PSQL_RECORD"
	log_has "$RUN_ID" "INFO runner result published run_id=$RUN_ID role=green exit_code=4 status=FAILED"
	log_has "$RUN_ID" "WARN management db not updated run_id=$RUN_ID role=green"
}

@test "実行フェーズ_管理DBの更新が失敗した場合_ERRORを残して成果物と終了コードを変えないこと" {
	# Arrange(スタブは SQL の失敗(3)と接続の失敗(2)を順に試す)
	local psql_status
	for psql_status in 3 2; do
		rm -rf "$ARTIFACT_ROOT" "$RUNNER_LOG"
		write_impl 'echo done'
		enable_rapid_crosscheck
		write_psql_stub "echo 'connection to server at \"db.internal\" failed' >&2" "exit $psql_status"

		# Act
		run_normal --mode background

		# Assert(接続先の情報を含む psql の stderr は、成果物にも実行ログにも出さない)
		[ "$status" -eq 0 ]
		[ "$(cat "$ARTIFACT_ROOT/facade/$RUN_ID/green/exitcode.txt")" = "0" ]
		[ "$(cat "$ARTIFACT_ROOT/facade/$RUN_ID/green/stdout.log")" = "done" ]
		log_has "$RUN_ID" "ERROR management db update failed table=slot_executions run_id=$RUN_ID role=green"
		run ! grep -rqF "db.internal" "$ARTIFACT_ROOT" "$LOG_DIR"
		EXTRA_ENV=()
	done
}

@test "実行フェーズ_リラン由来のrunをbackgroundで復元起動した場合_slot_executionsの後にparallel_runsをCOMPLETEDに更新してINFOを残すこと" {
	# Arrange
	write_impl 'exit 0'
	write_restored_spec
	enable_rapid_crosscheck
	write_psql_stub 'echo row'
	local before
	before="$(cat "$RESTORED_SPEC")"

	# Act
	run_restored --mode background

	# Assert(同じ completed_at を両方の表に渡す。execution-spec.json は読むだけで変えない)
	[ "$status" -eq 0 ]
	[ "$(psql_calls)" = "2" ]
	[ "$(grep -n 'UPDATE slot_executions' "$PSQL_RECORD" | cut -d: -f1)" -lt "$(grep -n 'UPDATE parallel_runs' "$PSQL_RECORD" | cut -d: -f1)" ]
	grep -qF "SET status = 'COMPLETED'" "$PSQL_RECORD"
	[ "$(grep -c '^arg=completed_at=' "$PSQL_RECORD")" = "2" ]
	[ "$(grep '^arg=completed_at=' "$PSQL_RECORD" | sort -u | wc -l | tr -d ' ')" = "1" ]
	log_has "$RESTORE_RUN_ID" "INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=$RESTORE_RUN_ID"
	[ "$(cat "$RESTORED_SPEC")" = "$before" ]
}

@test "実行フェーズ_リラン由来のrunでparallel_runsの更新が0件か失敗の場合_WARNかERRORを残して終了コードを変えないこと" {
	# Arrange(slot_executions は更新でき、parallel_runs は 0 件)
	write_impl 'exit 0'
	write_restored_spec
	enable_rapid_crosscheck
	write_psql_stub 'case "$sql" in *parallel_runs*) exit 0 ;; *) echo row ;; esac'

	# Act
	run_restored --mode background

	# Assert
	[ "$status" -eq 0 ]
	log_has "$RESTORE_RUN_ID" "WARN management db not updated table=parallel_runs run_id=$RESTORE_RUN_ID"

	# Arrange(parallel_runs の更新が失敗。slot_executions の更新が失敗しても parallel_runs の更新は試みる)
	rm -rf "$ARTIFACT_ROOT/facade/$RESTORE_RUN_ID/green" "$PSQL_RECORD"
	write_psql_stub 'exit 3'

	# Act
	run_restored --mode background

	# Assert
	[ "$status" -eq 0 ]
	[ "$(psql_calls)" = "2" ]
	log_has "$RESTORE_RUN_ID" "ERROR management db update failed table=slot_executions run_id=$RESTORE_RUN_ID role=green"
	log_has "$RESTORE_RUN_ID" "ERROR management db update failed table=parallel_runs run_id=$RESTORE_RUN_ID"
}

@test "実行フェーズ_復元起動でもparent_run_idがnullか自slotの節のmodeがforegroundの場合_parallel_runsを更新しないこと" {
	# Arrange / Act / Assert(parent_run_id が null の background)
	write_impl 'exit 0'
	write_restored_spec null
	enable_rapid_crosscheck
	write_psql_stub 'echo row'
	run_restored --mode background
	[ "$status" -eq 0 ]
	[ "$(psql_calls)" = "1" ]

	# (parent_run_id があっても、execution-spec.json の自 slot の節の mode が foreground)
	rm -rf "$ARTIFACT_ROOT/facade/$RESTORE_RUN_ID/green" "$PSQL_RECORD"
	write_restored_spec "\"$RUN_ID\"" "$RESTORE_RUN_ID" foreground
	run_restored --mode foreground
	[ "$status" -eq 0 ]
	[ "$(psql_calls)" = "1" ]
	run ! grep -qF "parallel_runs" "$PSQL_RECORD"
}

# ---- 起動前の設定の検査 ----

@test "実行フェーズ_RAPID_CROSSCHECK_RUNNERが実行できないファイルの場合_実装を起動せずfile not executableを書いて終了コード2であること" {
	# Arrange
	write_impl 'exit 0'
	enable_rapid_crosscheck
	chmod -x "$NOTICE_RUNNER"
	write_psql_stub 'echo row'

	# Act
	run_normal --mode background

	# Assert
	[ "$status" -eq 2 ]
	[ "$(cat "$ARTIFACT_ROOT/facade/$RUN_ID/green/exitcode.txt")" = "2" ]
	[ "$(cat "$ARTIFACT_ROOT/facade/$RUN_ID/green/stderr.log")" = "error: file not executable key=RAPID_CROSSCHECK_RUNNER path=$NOTICE_RUNNER" ]
	[ ! -e "$IMPL_MARK" ]
	[ ! -e "$PSQL_RECORD" ]
}

@test "実行フェーズ_rapid-crosscheck_envにRAPID_DB_CONN_REFが無い場合_実装を起動せずoption requiredを書いて終了コード2であること" {
	# Arrange
	write_impl 'exit 0'
	enable_rapid_crosscheck
	printf '%s\n' 'RAPID_LEASE_SEC=60' >"$CONFIG_DIR/rapid-crosscheck.env"

	# Act
	run_normal --mode background

	# Assert
	[ "$status" -eq 2 ]
	[ "$(cat "$ARTIFACT_ROOT/facade/$RUN_ID/green/stderr.log")" = "error: option required option=RAPID_DB_CONN_REF path: $CONFIG_DIR/rapid-crosscheck.env" ]
	[ ! -e "$IMPL_MARK" ]
}

@test "実行フェーズ_復元起動でRAPID_CROSSCHECK_MODEが未設定か列挙外の場合_実装を起動せず終了コード2であること" {
	# Arrange
	write_impl 'exit 0'
	write_restored_spec
	local dir="$ARTIFACT_ROOT/facade/$RESTORE_RUN_ID/green"

	# Act / Assert
	RAPID_MODE=unset
	run_restored --mode background
	[ "$status" -eq 2 ]
	[ "$(cat "$dir/stderr.log")" = "error: option required option=RAPID_CROSSCHECK_MODE" ]

	rm -rf "$dir"
	RAPID_MODE=maybe
	run_restored --mode background
	[ "$status" -eq 2 ]
	[ "$(cat "$dir/stderr.log")" = "error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe" ]
	[ ! -e "$IMPL_MARK" ]
}

# ---- 復元起動の検証と二重起動 ----

@test "実行フェーズ_復元起動でstarted-at_txtが既にある場合_書き換えず実装を起動せずrestored run already startedを書いて終了コード2であること" {
	# Arrange(先に起動した復元の runner が実行中)
	write_impl 'exit 0'
	write_restored_spec
	local dir="$ARTIFACT_ROOT/facade/$RESTORE_RUN_ID/green"
	mkdir -p "$dir"
	printf '%s\n' "2026-08-30T15:00:00Z" >"$dir/started-at.txt"

	# Act
	run_restored --mode background

	# Assert
	[ "$status" -eq 2 ]
	[ "$(cat "$dir/started-at.txt")" = "2026-08-30T15:00:00Z" ]
	[ "$(cat "$dir/exitcode.txt")" = "2" ]
	[ "$(cat "$dir/stderr.log")" = "error: restored run already started run_id=$RESTORE_RUN_ID role=green" ]
	[ ! -s "$dir/stdout.log" ]
	log_has "$RESTORE_RUN_ID" "ERROR restored run already started run_id=$RESTORE_RUN_ID role=green"
	[ ! -e "$IMPL_MARK" ]
}

@test "実行フェーズ_復元起動でexitcode_txtが既にある場合_成果物に触れず既存の値で終わること" {
	# Arrange
	write_impl 'exit 0'
	write_restored_spec
	local dir="$ARTIFACT_ROOT/facade/$RESTORE_RUN_ID/green"
	mkdir -p "$dir"
	printf '%s\n' "2026-08-30T15:00:00Z" >"$dir/started-at.txt"
	printf '%s\n' "kept" >"$dir/stdout.log"
	printf '%s\n' 4 >"$dir/exitcode.txt"

	# Act
	run_restored --mode background

	# Assert
	[ "$status" -eq 4 ]
	[ "$(cat "$dir/stdout.log")" = "kept" ]
	[ "$(cat "$dir/exitcode.txt")" = "4" ]
	log_has "$RESTORE_RUN_ID" "WARN runner result already published run_id=$RESTORE_RUN_ID role=green"
	[ ! -e "$IMPL_MARK" ]
}

@test "実行フェーズ_復元起動のexecution-spec_jsonが読めないか引数と合わない場合_実装を起動せず理由を書いて終了コード2であること" {
	# Arrange
	write_impl 'exit 0'
	local dir="$ARTIFACT_ROOT/facade/$RESTORE_RUN_ID/green"

	# Act / Assert(JSON として解釈できない)
	write_restored_spec
	printf '%s\n' '{"run_id": ' >"$RESTORED_SPEC"
	run_restored --mode background
	[ "$status" -eq 2 ]
	[ "$(cat "$dir/stderr.log")" = "error: execution-spec invalid path=$RESTORED_SPEC role=green reason=not_json" ]

	# (run_id が --run-id と違う)
	rm -rf "$dir"
	write_restored_spec "\"$RUN_ID\"" "$RUN_ID"
	run_restored --mode background
	[ "$status" -eq 2 ]
	[ "$(cat "$dir/stderr.log")" = "error: execution-spec invalid path=$RESTORED_SPEC role=green mismatch=run_id" ]

	# (自 slot の節が無い。blue で起動)
	write_restored_spec
	mkdir -p "$ARTIFACT_ROOT/facade/$RESTORE_RUN_ID/blue"
	run --separate-stderr env -i PATH="$PATH" RELAY_GATE_CONFIG_DIR="$CONFIG_DIR" RELAY_GATE_ARTIFACT_ROOT="$ARTIFACT_ROOT" RELAY_GATE_LOG_DIR="$LOG_DIR" \
		RAPID_CROSSCHECK_MODE=off "$RUNNER" --run-id "$RESTORE_RUN_ID" --job-id JOB001 --role blue --mode foreground --execution-spec "$RESTORED_SPEC"
	[ "$status" -eq 2 ]
	[ "$(cat "$ARTIFACT_ROOT/facade/$RESTORE_RUN_ID/blue/stderr.log")" = "error: execution-spec invalid path=$RESTORED_SPEC role=blue missing=slots.blue" ]
	[ ! -e "$IMPL_MARK" ]
}

# ---- 成果物を書けない・実装を起動できない ----

@test "実行フェーズ_stdout_logの確定名にディレクトリがある場合_実装を起動せず実行ログにwrite failedを残して終了コード6でexitcode_txtを書かないこと" {
	# Arrange
	write_impl 'exit 0'
	local dir="$ARTIFACT_ROOT/facade/$RUN_ID/green"
	mkdir -p "$dir/stdout.log"

	# Act
	run_normal --mode background

	# Assert
	[ "$status" -eq 6 ]
	[ ! -e "$dir/exitcode.txt" ]
	[ -z "$(ls -A "$dir/stdout.log")" ]
	log_has "$RUN_ID" "ERROR runner result write failed run_id=$RUN_ID role=green path: $dir"
	[ ! -e "$IMPL_MARK" ]
}

@test "実行フェーズ_ローカル実行の作業ディレクトリが無い場合_シェルの終了コードをそのまま公開して原因をstderr_logに残すこと" {
	# Arrange
	write_impl 'exit 0'
	rmdir "$WORK_DIR"

	# Act
	run_normal --mode background

	# Assert(SSH の失敗ではないので 6 に読み替えない)
	local dir="$ARTIFACT_ROOT/facade/$RUN_ID/green"
	[ "$status" -ne 0 ] && [ "$status" -ne 6 ]
	[ "$(cat "$dir/exitcode.txt")" = "$status" ]
	[ -s "$dir/stderr.log" ]
	[ ! -e "$IMPL_MARK" ]
	log_has "$RUN_ID" "INFO runner result published run_id=$RUN_ID role=green exit_code=$status status=FAILED"
}

# 前の起動が実装の終了の記録だけを残して消えた状態。引数: 残すログの一時ファイル名
leave_finished_record() {
	local name
	PREVIOUS_DIR="$ARTIFACT_ROOT/facade/$RUN_ID/green"
	rm -rf "$PREVIOUS_DIR"
	mkdir -p "$PREVIOUS_DIR"
	echo x >"$PREVIOUS_DIR/started-at.txt"
	echo x >"$PREVIOUS_DIR/impl-process.txt"
	echo 0 >"$PREVIOUS_DIR/impl-exitcode.txt"
	for name in "$@"; do
		echo "kept $name" >"$PREVIOUS_DIR/$name.tmp"
	done
}

@test "実行フェーズ_同じrun_idの再起動で実装の終了の記録がありログの片方が無い場合_実装を起動せず空で補わずに終了コード6であること" {
	write_impl 'exit 0'
	local kept missing
	for missing in stdout.log stderr.log; do
		kept=stdout.log
		[ "$missing" = stderr.log ] || kept=stderr.log
		leave_finished_record "$kept"
		run_normal --mode background
		[ "$status" -eq 6 ]
		[ ! -e "$PREVIOUS_DIR/exitcode.txt" ]
		[ ! -e "$PREVIOUS_DIR/$missing" ]
		[ ! -e "$IMPL_MARK" ]
		log_has "$RUN_ID" "ERROR implementation output is missing run_id=$RUN_ID role=green"
	done
}

@test "実行フェーズ_同じrun_idの再起動で実装の終了の記録と両方のログがある場合_実装を起動せず前の結果を公開すること" {
	write_impl 'exit 0'
	leave_finished_record stdout.log stderr.log
	run_normal --mode background
	[ "$status" -eq 0 ]
	[ "$(cat "$PREVIOUS_DIR/exitcode.txt")" = 0 ]
	[ "$(cat "$PREVIOUS_DIR/stdout.log")" = "kept stdout.log" ]
	[ ! -e "$IMPL_MARK" ]
}
