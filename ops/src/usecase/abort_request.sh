#!/usr/bin/env bash
# usecase: 比較の依頼の中止(abort-rapid-crosscheck.sh / abort-final-crosscheck.sh)。状態だけを変え、worker の処理は止めない。
# 仕様: docs/specs/latest/実行復旧業務/実行中止フロー/現在状態を確認して停止確認に応答する/tier-ops.md / 同 実行を ABORTED へ遷移させる/tier-ops.md
# 依存: domain(abort_decision / relay_gate_clock)、repository(env_file / abort_repo)、gateway(execution_log / rdb_client)、
#       usecase(command_config / confirm_stop)

# 引数: config_dir role id
# 戻り値: 0 / 2 … 設定エラー / 3 … 管理 DB が無い設置
abort_request_load_config() {
  if [ "$2" = rapid-crosscheck ]; then
    confirm_stop_load_rapid_config "$1" || return 2
    if [ "$COMMAND_CONFIG_MODE" = off ]; then
      command_report "$3" "error: management db is not configured (RAPID_CROSSCHECK_MODE=off) run_id=$3"
      return 3
    fi
    return 0
  fi
  # 確報は速報の設定を見ない。設定のファイルか参照名が無ければ、確報を使わない設置とする
  if [ -e "$1/final-crosscheck.env" ] || [ -L "$1/final-crosscheck.env" ]; then
    if ! env_file_load "$1/final-crosscheck.env"; then
      command_reject "${ENV_FILE_ERRORS[@]}"
      return 2
    fi
    if confirm_stop_take_conn_ref FINAL_DB_CONN_REF; then
      return 0
    fi
  fi
  command_report "$3" "error: management db is not configured run_id=$3"
  return 3
}

# 管理 DB の失敗を 1 行で知らせる
# 引数: rdb_client の戻り値 id 失敗の文言(query|update)
# 戻り値: 6
abort_request_report_db() {
  if [ "$1" -eq "$RDB_CLIENT_STATUS_CONNECTION_FAILED" ]; then
    command_report "$2" "error: management db connection failed run_id=$2 conn_ref=$CONFIRM_STOP_SHOWN_CONN_REF"
  else
    command_report "$2" "error: management db $3 failed run_id=$2"
  fi
  return 6
}

# AbortRequestCommand
# 引数: config_dir role(rapid-crosscheck|final-crosscheck) id yes(true|false)
# 戻り値: コマンドの終了コード
abort_request() {
  local role="$2" id="$3" status=0 from now
  confirm_stop_begin "$id" "$role"
  abort_request_load_config "$1" "$role" "$id" || return
  rdb_client_begin_limit "$CONFIRM_STOP_DB_LIMIT_SEC"
  abort_repo_read_request "$CONFIRM_STOP_CONN_REF" "$role" "$id" || status=$?
  if [ "$status" -eq "$RDB_CLIENT_STATUS_NO_ROWS" ]; then
    command_report "$id" "error: request not found run_id=$id"
    return 3
  elif [ "$status" -ne 0 ]; then
    abort_request_report_db "$status" "$id" query
    return
  fi
  from="$ABORT_REPO_REQUEST_STATUS"
  printf '%s\n' "run_id=$id" "job_id=$ABORT_REPO_REQUEST_JOB_ID" "role=$role" "status=$from" "worker_id=$ABORT_REPO_REQUEST_WORKER_ID" \
    "lease_until=$ABORT_REPO_REQUEST_LEASE_UNTIL" "started_at=$ABORT_REPO_REQUEST_STARTED_AT"
  execution_log_write "$id" INFO "current state status=$from mode=$ABORT_NONE"
  if ! abort_decision_request_is_abortable "$role" "$from"; then
    execution_log_write "$id" INFO "abort rejected reason=status mode=$ABORT_NONE status=$from"
    command_report "$id" "error: request is not abortable run_id=$id role=$role status=$from"
    return 3
  fi
  abort_decision_prompt "$role" ""
  confirm_stop_ask "$id" "$role" "$ABORT_PROMPT" "$from" "$4" || return
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
  now="$RELAY_GATE_CLOCK_TEXT"
  rdb_client_begin_limit "$CONFIRM_STOP_DB_LIMIT_SEC"
  abort_repo_abort_request "$CONFIRM_STOP_CONN_REF" "$role" "$id" "$now" || status=$?
  if [ "$status" -ne 0 ]; then
    abort_request_report_db "$status" "$id" update
    return
  fi
  if [ "$ABORT_REPO_REQUEST_CHANGED" = false ]; then
    execution_log_write "$id" WARN "abort conflict updated_rows=0"
    command_report "$id" \
      "error: request is not abortable (state changed concurrently) run_id=$id role=$role status=${ABORT_REPO_REQUEST_STATUS:-$ABORT_NONE}"
    return 3
  fi
  confirm_stop_log_changed "$id" "$role" "$from"
  confirm_stop_print_aborted "$now"
}
