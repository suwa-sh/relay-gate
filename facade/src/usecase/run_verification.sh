#!/usr/bin/env bash
# usecase: RunVerificationCommand(検証の受け持ち。facade.sh --only background の本体)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/slot 実行モードを選択して runner を起動する/
#       tier-facade.md「UC ロジック」起動順序 3 の (0)〜(d)・エラーハンドリング /
#       _cross-cutting/api/cli-command-contract.yaml shared_rules.verification_worker / stop_processing
# 本番とは別のプロセスで動き、管理 DB への登録と更新、background の起動だけを行う。中の失敗は実行ログに残して次の手順へ進み、
# 本番の結果にも標準エラーにも影響しない。running.lock・receiver.lock・received.txt は作らず、持たず、書かない(調べるだけ)。
# 依存: usecase/launch_slots.sh の文脈と関数、repository/{parallel_run_repo,slot_execution_repo,run_state_repo,rapid_crosscheck_env}.sh、
#       gateway/{rdb_client,run_lock,pause,filesystem_adapter,execution_log}.sh, usecase/{validate_rapid_crosscheck,runner_notify,order_background}.sh

# foreground が片付かないまま running.lock が外れてから、待つのをやめるまでの秒数(契約 verification_worker.settled)
RUN_VERIFICATION_UNLOCKED_LIMIT_SEC=60
# 管理 DB へ登録できたか
RUN_VERIFICATION_REGISTERED=false
# 起動した background の runner の PID
RUN_VERIFICATION_PIDS=()

# rapid-crosscheck.env の RAPID_DB_CONN_REF(管理 DB 接続の参照名)を読む(RAPID_CROSSCHECK_MODE が off 以外のときだけ呼ぶ)。
# 検査の順: 存在・読み取り → 入力の守備範囲((i)(ii))→ RAPID_DB_CONN_REF の欠落・空。読むのは参照名だけで、他のキーは検査しない
# 引数: path
# 戻り値: 0 … LAUNCH_SLOTS_CONN_REF に参照名 / 2 / 6
run_verification_load_conn_ref() {
  local path="$1" shown_path
  cli_field_safe_text "$path"
  shown_path="$CLI_FIELD_SAFE_TEXT"
  launch_slots_validate_logging_errors validate_rapid_crosscheck_load_input "$path" "$shown_path" || return $?
  if [ -z "$RAPID_CROSSCHECK_ENV_DB_CONN_REF" ]; then
    launch_slots_fail "option required option=RAPID_DB_CONN_REF path: $shown_path"
    return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
  fi
  LAUNCH_SLOTS_CONN_REF="$RAPID_CROSSCHECK_ENV_DB_CONN_REF"
}

# foreground の実装が始まる(started-at.txt ができる)のを待つ
# 引数: fg_dir
# 戻り値: 0 … 始まった / 1 … 始まらなかった(起動前の失敗、または FOREGROUND_START_LIMIT_SEC の経過)/ 2 … run ディレクトリが消えた
run_verification_wait_foreground_start() {
  local fg_dir="$1" deadline=$((SECONDS + JOB_RUNTIME_FOREGROUND_START_LIMIT_SEC))
  while :; do
    if filesystem_adapter_exit_code_is_present "$fg_dir" || [ -e "$fg_dir/$FILESYSTEM_ADAPTER_ABORTED_FILE" ] \
      || [ "$SECONDS" -ge "$deadline" ]; then
      # started-at.txt は結果より先に書かれるので、結果を見つけた後に確かめ直す
      [ -e "$fg_dir/$FILESYSTEM_ADAPTER_STARTED_AT_FILE" ]
      return
    fi
    if [ -e "$fg_dir/$FILESYSTEM_ADAPTER_STARTED_AT_FILE" ]; then
      return 0
    fi
    if [ ! -d "$LAUNCH_SLOTS_RUN_DIR" ]; then
      return 2
    fi
    pause_seconds 0.1
  done
}

# 管理 DB の失敗を実行ログに残す(接続できないときは接続失敗、それ以外は INSERT の失敗)
# 引数: status(rdb_client_run の戻り値) table
run_verification_log_insert_failure() {
  if [ "$1" -eq "$RDB_CLIENT_STATUS_CONNECTION_FAILED" ]; then
    launch_slots_shown "$LAUNCH_SLOTS_CONN_REF"
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" ERROR "management db connection failed run_id=$LAUNCH_SLOTS_RUN_ID conn_ref=$LAUNCH_SLOTS_SHOWN"
  else
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" ERROR "management db insert failed table=$2 run_id=$LAUNCH_SLOTS_RUN_ID"
  fi
}

# slot 実行を登録する
# 引数: slot mode started_at(ローカル日時)
run_verification_register_slot() {
  local status=0
  slot_execution_repo_create "$LAUNCH_SLOTS_CONN_REF" "$LAUNCH_SLOTS_RUN_ID" "$1" "$2" "$LAUNCH_SLOTS_RUN_DIR/$1/" "$3" || status=$?
  if [ "$status" -ne 0 ]; then
    run_verification_log_insert_failure "$status" slot_executions
  fi
  return "$status"
}

# (a) 並行稼働実行・速報実行・foreground の slot 実行を登録する(COMPLETION_NOTICE_LIMIT_SEC で打ち切る)
# 引数: job_id [PARAM...]
# 戻り値: 0 … 登録した / 1 … 登録できない(comparison-skipped.txt を残し済み)
run_verification_register() {
  local job_id="$1" status=0
  shift
  rdb_client_begin_limit "$JOB_RUNTIME_COMPLETION_NOTICE_LIMIT_SEC"
  slot_launch_parameters_json "$@"
  launch_slots_now_datetime
  parallel_run_repo_create_with_rapid_run "$LAUNCH_SLOTS_CONN_REF" "$LAUNCH_SLOTS_RUN_ID" "$job_id" "$SLOT_LAUNCH_PARAMETERS_JSON" \
    "$LAUNCH_SLOTS_RUN_DIR/$LAUNCH_SLOTS_EXECUTION_SPEC_FILE" "$RELAY_GATE_CLOCK_TEXT" || status=$?
  if [ "$status" -ne 0 ]; then
    run_verification_log_insert_failure "$status" "$PARALLEL_RUN_REPO_FAILED_TABLE"
  elif run_verification_register_slot "$SLOT_LAUNCH_PLAN_FOREGROUND" "$FEATURE_FLAG_MODE_FOREGROUND" "$RELAY_GATE_CLOCK_TEXT"; then
    return 0
  fi
  run_state_repo_mark_comparison_skipped "$LAUNCH_SLOTS_RUN_DIR" management-db || true
  return 1
}

# foreground か background に停止の要求があるか
# 引数: slot(background)
run_verification_stop_is_requested() {
  [ "$LAUNCH_SLOTS_STOP_SIGNALED" = true ] || run_state_repo_stop_is_requested "$LAUNCH_SLOTS_RUN_DIR/$SLOT_LAUNCH_PLAN_FOREGROUND" \
    || run_state_repo_stop_is_requested "$LAUNCH_SLOTS_RUN_DIR/$1"
}

# (b) background の slot を 1 つ起動する(登録できているときは、起動の前に slot 実行を登録し、起動の後に PID を書く)
# 引数: slot job_id [PARAM...]
run_verification_start_background() {
  local slot="$1" job_id="$2" registered="$RUN_VERIFICATION_REGISTERED" crosscheck_mode="$FEATURE_FLAG_MODE_OFF"
  shift 2
  if run_verification_stop_is_requested "$slot"; then
    run_state_repo_mark_skipped "$LAUNCH_SLOTS_RUN_DIR/$slot" stopped || true
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" WARN "verification skipped reason=stopped role=$slot"
    return 0
  fi
  if [ "$registered" = true ]; then
    rdb_client_begin_limit "$JOB_RUNTIME_COMPLETION_NOTICE_LIMIT_SEC"
    launch_slots_now_datetime
    if run_verification_register_slot "$slot" "$FEATURE_FLAG_MODE_BACKGROUND" "$RELAY_GATE_CLOCK_TEXT"; then
      crosscheck_mode="$RAPID_CROSSCHECK_MODE"
    else
      # 登録できない slot は、記録だけを残して比較しない
      registered=false
      run_state_repo_mark_comparison_skipped "$LAUNCH_SLOTS_RUN_DIR" management-db || true
    fi
  fi
  launch_slots_build_runner_env "$slot" "$FEATURE_FLAG_MODE_BACKGROUND" "$crosscheck_mode"
  if ! launch_slots_start_runner "$slot" "$FEATURE_FLAG_MODE_BACKGROUND" "$job_id" "$@"; then
    if [ "$registered" = true ]; then
      launch_slots_now_datetime
      if ! slot_execution_repo_mark_failed "$LAUNCH_SLOTS_CONN_REF" "$LAUNCH_SLOTS_RUN_ID" "$slot" "$RELAY_GATE_CLOCK_TEXT"; then
        execution_log_write "$LAUNCH_SLOTS_RUN_ID" ERROR "management db update failed table=slot_executions run_id=$LAUNCH_SLOTS_RUN_ID"
      fi
    fi
    return 0
  fi
  RUN_VERIFICATION_PIDS+=("$LAUNCH_SLOTS_SLOT_PID")
  # 起動後の pid の UPDATE の失敗(0 件を含む)は、runner が起動済みのため実行ログ ERROR だけにする
  if [ "$registered" = true ] \
    && ! slot_execution_repo_set_pid "$LAUNCH_SLOTS_CONN_REF" "$LAUNCH_SLOTS_RUN_ID" "$slot" "$LAUNCH_SLOTS_SLOT_PID"; then
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" ERROR "management db update failed table=slot_executions run_id=$LAUNCH_SLOTS_RUN_ID"
  fi
}

# (b) の始まり: 前の実行の検証側を調べ、動いているものがあれば待ち始める。無ければすぐに起動する
# (foreground はちょうど 1 つなので、background は多くても 1 つ)
# 引数: job_id [PARAM...]
RUN_VERIFICATION_WAITING=false
RUN_VERIFICATION_WAIT_DEADLINE=0
run_verification_begin_background() {
  RUN_VERIFICATION_WAITING=false
  if [ "${#SLOT_LAUNCH_PLAN_BACKGROUND[@]}" -eq 0 ]; then
    return 0
  fi
  order_background_collect "${SLOT_LAUNCH_PLAN_BACKGROUND[0]}"
  if order_background_refresh; then
    run_verification_finish_waiting "$@"
    return 0
  fi
  RUN_VERIFICATION_WAITING=true
  RUN_VERIFICATION_WAIT_DEADLINE=$((SECONDS + JOB_RUNTIME_BACKGROUND_WAIT_LIMIT_SEC))
  order_background_mark_waiting
}

# 待っている間の 1 回分: 停止を求められたか、前が片付いたか、待つ上限を過ぎたら、待つのをやめる
# 引数: job_id [PARAM...]
run_verification_continue_background() {
  if run_verification_stop_is_requested "${SLOT_LAUNCH_PLAN_BACKGROUND[0]}"; then
    RUN_VERIFICATION_WAITING=false
    run_verification_start_background "${SLOT_LAUNCH_PLAN_BACKGROUND[0]}" "$@"
  elif order_background_refresh || [ "$SECONDS" -ge "$RUN_VERIFICATION_WAIT_DEADLINE" ]; then
    RUN_VERIFICATION_WAITING=false
    run_verification_finish_waiting "$@"
  fi
}

# 成功しなかった前の実行を残して、background を起動する
# 引数: job_id [PARAM...]
run_verification_finish_waiting() {
  order_background_record_unsucceeded
  run_verification_start_background "${SLOT_LAUNCH_PLAN_BACKGROUND[0]}" "$@"
}

# foreground が片付いたかを 1 回だけ確かめる(契約 shared_rules.verification_worker.settled)
# 引数: fg_dir
# 戻り値: 0 … 中継済み・中断済み、または受け取り手が終わり exitcode.txt がある / 1 … 終了後も結果が無い / 2 … まだ片付いていない
RUN_VERIFICATION_UNLOCKED_SINCE=""
run_verification_check_foreground_settled() {
  if [ -f "$LAUNCH_SLOTS_RUN_DIR/$RUN_STATE_RELAYED_FILE" ] \
    || { [ -e "$1/$FILESYSTEM_ADAPTER_ABORTED_FILE" ] && ! filesystem_adapter_exit_code_is_present "$1"; }; then
    return 0
  fi
  if [ -f "$LAUNCH_SLOTS_RUN_DIR/$RUN_STATE_RECEIVED_FILE" ]; then
    # 完備違反や中継失敗では COMPLETED にしない
    if filesystem_adapter_exit_code_is_present "$1"; then
      return 0
    fi
    return 1
  fi
  if ! run_lock_is_released "$LAUNCH_SLOTS_RUN_DIR/$RUN_STATE_RECEIVER_LOCK_FILE"; then
    return 2
  fi
  if ! run_lock_is_released "$LAUNCH_SLOTS_RUN_DIR/$RUN_STATE_RUNNING_LOCK_FILE"; then
    RUN_VERIFICATION_UNLOCKED_SINCE=""
  elif [ -z "$RUN_VERIFICATION_UNLOCKED_SINCE" ]; then
    RUN_VERIFICATION_UNLOCKED_SINCE="$SECONDS"
  elif [ $((SECONDS - RUN_VERIFICATION_UNLOCKED_SINCE)) -ge "$RUN_VERIFICATION_UNLOCKED_LIMIT_SEC" ]; then
    filesystem_adapter_exit_code_is_present "$1"
    return
  fi
  return 2
}

# 並行稼働実行の遷移の結果を実行ログに残す
# 引数: status(repository の戻り値) from to
run_verification_log_parallel_run() {
  if [ "$1" -eq "$RDB_CLIENT_STATUS_OK" ]; then
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" INFO "parallel_run status changed from=$2 to=$3 run_id=$LAUNCH_SLOTS_RUN_ID"
  else
    # 条件に合う行が無く 0 件だったときも遷移していないため、同じ ERROR を残す
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" ERROR "management db update failed table=parallel_runs run_id=$LAUNCH_SLOTS_RUN_ID"
  fi
}

# (d) foreground の結果で slot 実行と並行稼働実行を閉じる
# 引数: fg_dir settled(true | false)
run_verification_close() {
  local fg_dir="$1" slot="$SLOT_LAUNCH_PLAN_FOREGROUND" slot_status="$SLOT_EXECUTION_STATUS_FAILED" exit_code="" status=0 now
  rdb_client_begin_limit "$JOB_RUNTIME_COMPLETION_NOTICE_LIMIT_SEC"
  launch_slots_now_datetime
  now="$RELAY_GATE_CLOCK_TEXT"
  if [ "$2" = true ] && ! filesystem_adapter_exit_code_is_present "$fg_dir"; then
    slot_status="$SLOT_EXECUTION_STATUS_ABORTED"
    slot_execution_repo_mark_aborted "$LAUNCH_SLOTS_CONN_REF" "$LAUNCH_SLOTS_RUN_ID" "$slot" "$now" || status=$?
  elif [ "$2" = true ] && runner_result_repo_read_single_exit_code "$fg_dir/$FILESYSTEM_ADAPTER_EXITCODE_FILE"; then
    # 公開された時点の値で書く(結果不明・停止未確認の 6 も FAILED。後から結果が分かっても書き直さない)
    exit_code="$RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE"
    judge_slot_status true "$exit_code" false
    slot_status="$SLOT_EXECUTION_STATUS"
    slot_execution_repo_mark_terminal "$LAUNCH_SLOTS_CONN_REF" "$LAUNCH_SLOTS_RUN_ID" "$slot" "$slot_status" "$exit_code" "$now" || status=$?
  else
    slot_execution_repo_mark_failed "$LAUNCH_SLOTS_CONN_REF" "$LAUNCH_SLOTS_RUN_ID" "$slot" "$now" || status=$?
  fi
  if [ "$status" -ne 0 ]; then
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" ERROR "management db update failed table=slot_executions run_id=$LAUNCH_SLOTS_RUN_ID"
  fi
  status=0
  if [ "$slot_status" = "$SLOT_EXECUTION_STATUS_ABORTED" ]; then
    parallel_run_repo_mark_aborted "$LAUNCH_SLOTS_CONN_REF" "$LAUNCH_SLOTS_RUN_ID" "$now" || status=$?
    run_verification_log_parallel_run "$status" RUNNING ABORTED
  elif [ -f "$LAUNCH_SLOTS_RUN_DIR/$RUN_STATE_RELAYED_FILE" ]; then
    run_verification_complete "$now"
  fi
}

# 中継成功を確認した後の RUNNING → COMPLETED
run_verification_complete() {
  local status=0
  parallel_run_repo_mark_completed "$LAUNCH_SLOTS_CONN_REF" "$LAUNCH_SLOTS_RUN_ID" "$1" || status=$?
  run_verification_log_parallel_run "$status" "$PARALLEL_RUN_STATUS_RUNNING" "$PARALLEL_RUN_STATUS_COMPLETED"
}

# 起動した background の runner が終わるのを待つ。受け持ち自身が止められたときは、background に停止を求める
run_verification_wait_background() {
  local pid
  for pid in ${RUN_VERIFICATION_PIDS[@]+"${RUN_VERIFICATION_PIDS[@]}"}; do
    until runner_process_adapter_wait "$pid"; do
      if [ "$LAUNCH_SLOTS_STOP_SIGNALED" = true ]; then
        run_state_repo_request_stop "$LAUNCH_SLOTS_RUN_DIR" ${SLOT_LAUNCH_PLAN_BACKGROUND[@]+"${SLOT_LAUNCH_PLAN_BACKGROUND[@]}"}
      fi
    done
  done
}

# RunVerificationCommand(設定の検査と SLOT_LAUNCH_PLAN_* は launch_slots が済ませている)
# 引数: job_id [PARAM...]
# 戻り値: 0 … 受け持ちが終わった / 2 … 検証側の設定の不備 / 6 … 停止を求められた
run_verification() {
  local job_id="$1" slot message fg_dir="$LAUNCH_SLOTS_RUN_DIR/$SLOT_LAUNCH_PLAN_FOREGROUND" start_status=0 status=0 settled=true closed=true
  local rapid_path="$RELAY_GATE_CONFIG_DIR/$LAUNCH_SLOTS_RAPID_CROSSCHECK_FILE"
  shift
  RUN_VERIFICATION_REGISTERED=false
  RUN_VERIFICATION_PIDS=()
  LAUNCH_SLOTS_CONN_REF=""
  if [ "${RELAY_GATE_LAUNCHER:-}" != 1 ]; then
    mkdir -p -- "$LAUNCH_SLOTS_RUN_DIR" 2>/dev/null || true
  fi
  for slot in ${SLOT_LAUNCH_PLAN_BACKGROUND[@]+"${SLOT_LAUNCH_PLAN_BACKGROUND[@]}"}; do
    # 起動スクリプトが消した run ディレクトリを作り直さないように、role のディレクトリだけを作る
    mkdir -- "$LAUNCH_SLOTS_RUN_DIR/$slot" 2>/dev/null || true
  done
  if [ "${#LAUNCH_SLOTS_VERIFICATION_ERRORS[@]}" -gt 0 ]; then
    for message in "${LAUNCH_SLOTS_VERIFICATION_ERRORS[@]}"; do
      launch_slots_fail "$message"
    done
    launch_slots_skip_verification_for_config "$RELAY_GATE_CONFIG_DIR/$LAUNCH_SLOTS_FEATURE_FLAG_FILE"
    return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
  fi
  if feature_flag_mode_is_active "$RAPID_CROSSCHECK_MODE"; then
    if ! run_verification_load_conn_ref "$rapid_path"; then
      launch_slots_skip_verification_for_config "$rapid_path"
      return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
    fi
  elif [ "${#SLOT_LAUNCH_PLAN_BACKGROUND[@]}" -eq 0 ]; then
    return 0
  fi

  # (0) foreground が始まったかを確かめる
  run_verification_wait_foreground_start "$fg_dir" || start_status=$?
  if [ "$start_status" -eq 2 ]; then
    return 0
  elif [ "$start_status" -ne 0 ]; then
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" WARN "verification skipped reason=foreground-not-started"
    for slot in ${SLOT_LAUNCH_PLAN_BACKGROUND[@]+"${SLOT_LAUNCH_PLAN_BACKGROUND[@]}"}; do
      run_state_repo_mark_skipped "$LAUNCH_SLOTS_RUN_DIR/$slot" foreground-not-started || true
    done
    return 0
  fi

  # (a) 条件「速報クロスチェック有効判定」: off 以外なら管理 DB に登録する(off では管理 DB にも rapid-crosscheck.env にも触れない)
  if [ -n "$LAUNCH_SLOTS_CONN_REF" ] && run_verification_register "$job_id" "$@"; then
    RUN_VERIFICATION_REGISTERED=true
  fi
  # (b) background を起動する。前の実行の検証側が動いていれば、終わるのを待ってから((d) と並べて進め、本番の後始末は遅らせない)
  run_verification_begin_background "$job_id" "$@"
  if [ "$RUN_VERIFICATION_REGISTERED" = true ]; then
    # (c) 並行稼働実行を STARTED → RUNNING
    rdb_client_begin_limit "$JOB_RUNTIME_COMPLETION_NOTICE_LIMIT_SEC"
    parallel_run_repo_mark_running "$LAUNCH_SLOTS_CONN_REF" "$LAUNCH_SLOTS_RUN_ID" || status=$?
    run_verification_log_parallel_run "$status" STARTED RUNNING
    closed=false
  fi
  RUN_VERIFICATION_UNLOCKED_SINCE=""
  while [ "$closed" = false ] || [ "$RUN_VERIFICATION_WAITING" = true ]; do
    if [ "$RUN_VERIFICATION_WAITING" = true ]; then
      run_verification_continue_background "$job_id" "$@"
    fi
    # (d) foreground が片付くのを待って、管理 DB を閉じ、完了通知を送る(中止と、片付かないまま消えたときは送らない)
    if [ "$closed" = false ]; then
      status=0
      run_verification_check_foreground_settled "$fg_dir" || status=$?
      if [ "$status" -ne 2 ]; then
        closed=true
        [ "$status" -eq 0 ] || settled=false
        run_verification_close "$fg_dir" "$settled"
        if [ "$settled" = true ] && runner_result_repo_read_single_exit_code "$fg_dir/$FILESYSTEM_ADAPTER_EXITCODE_FILE"; then
          notify_slot_completed "$LAUNCH_SLOTS_RUN_ID" "$job_id" "$SLOT_LAUNCH_PLAN_FOREGROUND" "$RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE"
        fi
      fi
    fi
    if [ "$closed" = false ] || [ "$RUN_VERIFICATION_WAITING" = true ]; then
      pause_seconds 1
    fi
  done
  run_verification_wait_background
  if [ "$LAUNCH_SLOTS_STOP_SIGNALED" = true ]; then
    return "$LAUNCH_SLOTS_EXIT_EXECUTION_ERROR"
  fi
}
