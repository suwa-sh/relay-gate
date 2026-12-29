#!/usr/bin/env bash
# usecase: 速報比較の依頼を取り出して比較する(1 回だけ、または止められるまで)。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報比較依頼を claim する/tier-rapid-crosscheck.md「イベント処理仕様」
# 依存: domain(visible_text / relay_gate_clock)、repository(rapid_request_repo)、gateway(execution_log / rdb_client)、
#       usecase(command_config / crosscheck_config / execute_comparison)

RUN_WORKER_ID=""
RUN_WORKER_COMPARE_COMMAND=""
RUN_WORKER_LEASE_SEC=600
RUN_WORKER_POLL_INTERVAL_SEC=30
# TERM / INT を受けたか。比較の途中なら、結果を残してから終わる
RUN_WORKER_STOPPED=false

# 使うキーを検査して読む
# 引数: config_dir
# 戻り値: 0 / 2 … 設定エラー
run_worker_load_config() {
  local key
  crosscheck_config_load "$1" RAPID_DB_CONN_REF RAPID_COMPARE_COMMAND || return 2
  RUN_WORKER_COMPARE_COMMAND="${ENV_FILE_VALUES[kRAPID_COMPARE_COMMAND]}"
  for key in LEASE_SEC POLL_INTERVAL_SEC; do
    if [ -n "${ENV_FILE_VALUES["kRAPID_$key"]+x}" ]; then
      command_config_check_positive "RAPID_$key" "${ENV_FILE_VALUES["kRAPID_$key"]}" "$ENV_FILE_SHOWN" || return 2
      printf -v "RUN_WORKER_$key" '%s' "${ENV_FILE_VALUES["kRAPID_$key"]}"
    fi
  done
}

# 依頼を 1 件取り出して比較する
# 引数: print(true … 結果を標準出力に出す) verbose(true|false)
# 戻り値: 0 … 1 件処理した / 1 … 依頼が無い / 6 … 失敗
run_worker_cycle() {
  local now lease_until run_id job_id status=0
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$((RELAY_GATE_CLOCK_EPOCH + RUN_WORKER_LEASE_SEC))"
  lease_until="$RELAY_GATE_CLOCK_TEXT"
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
  now="$RELAY_GATE_CLOCK_TEXT"
  rdb_client_begin_limit "$EXECUTE_COMPARISON_DB_LIMIT_SEC"
  rapid_request_repo_claim "$CROSSCHECK_CONFIG_CONN_REF" "$RUN_WORKER_ID" "$now" "$lease_until" || status=$?
  if [ "$status" -eq "$RDB_CLIENT_STATUS_CONNECTION_FAILED" ]; then
    visible_text "$CROSSCHECK_CONFIG_CONN_REF"
    command_report "$EXECUTION_LOG_NO_RUN_ID" "error: management db connection failed worker_id=$RUN_WORKER_ID conn_ref=$VISIBLE_TEXT"
    return 6
  elif [ "$status" -ne 0 ]; then
    command_report "$EXECUTION_LOG_NO_RUN_ID" "error: management db claim failed worker_id=$RUN_WORKER_ID"
    return 6
  fi
  if [ "$RAPID_REQUEST_REPO_RELEASED" -gt 0 ]; then
    execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO "lease expired released count=$RAPID_REQUEST_REPO_RELEASED"
  fi
  if [ -z "$RAPID_REQUEST_REPO_RUN_ID" ]; then
    execution_log_write "$EXECUTION_LOG_NO_RUN_ID" DEBUG "no request to claim"
    if [ "$2" = true ]; then
      printf 'info: no request to claim worker_id=%s\n' "$RUN_WORKER_ID" >&2
    fi
    return 1
  fi
  run_id="$RAPID_REQUEST_REPO_RUN_ID"
  job_id="$RAPID_REQUEST_REPO_JOB_ID"
  execution_log_write "$run_id" INFO "claimed run_id=$run_id worker_id=$RUN_WORKER_ID lease_until=$lease_until"
  if [ "$1" = true ]; then
    visible_text "$job_id"
    printf '%s\n' "run_id=$run_id" "job_id=$VISIBLE_TEXT" "worker_id=$RUN_WORKER_ID" "lease_until=$lease_until"
  fi
  execute_comparison "$CROSSCHECK_CONFIG_CONN_REF" "$RUN_WORKER_ID" "$RUN_WORKER_COMPARE_COMMAND" "$run_id" "$job_id" || status=$?
  if [ "$1" = true ] && [ -n "$EXECUTE_COMPARISON_STATUS" ]; then
    printf '%s\n' "request_status=$EXECUTE_COMPARISON_STATUS" "exit_code=$EXECUTE_COMPARISON_EXIT_CODE"
  fi
  return "$status"
}

# 止められるまで繰り返す。1 件処理したら続けて次を見て、依頼が無いときと失敗したときだけ間隔をあける
# 引数: verbose(true|false)
run_worker_loop() {
  while [ "$RUN_WORKER_STOPPED" = false ]; do
    if ! run_worker_cycle false "$1" && [ "$RUN_WORKER_STOPPED" = false ]; then
      # 待っているあいだに止められたら、すぐに終わる
      sleep "$RUN_WORKER_POLL_INTERVAL_SEC" &
      wait "$!" || kill "$!" 2>/dev/null || true
    fi
  done
}
