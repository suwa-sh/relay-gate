#!/usr/bin/env bash
# usecase: 確報比較の依頼を取り出して比較する(1 回だけ、または止められるまで)。
# 仕様: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/確報比較依頼を claim する/tier-final-crosscheck.md「poll サイクル」
# 依存: domain(relay_gate_clock)、repository(final_request_repo)、gateway(execution_log / rdb_client)、
#       usecase(command_config / final_config / execute_comparison)

RUN_WORKER_ID=""
RUN_WORKER_COMPARE_COMMAND=""
RUN_WORKER_LEASE_MINUTES=10
RUN_WORKER_POLL_INTERVAL_SEC=30
# TERM / INT を受けたか。比較の途中なら、結果を残してから終わる
RUN_WORKER_STOPPED=false

# 引数: config_dir
# 戻り値: 0 / 2 … 設定エラー
run_worker_load_config() {
  final_config_load "$1" FINAL_DB_CONN_REF FINAL_COMPARE_COMMAND || return 2
  RUN_WORKER_COMPARE_COMMAND="${ENV_FILE_VALUES[kFINAL_COMPARE_COMMAND]}"
  final_config_positive FINAL_LEASE_MINUTES RUN_WORKER_LEASE_MINUTES || return 2
  final_config_positive FINAL_WORKER_POLL_INTERVAL_SEC RUN_WORKER_POLL_INTERVAL_SEC || return 2
}

# 補助の 1 行を実行ログに残す(verbose なら標準エラーにも出す)
# 引数: run_id verbose(true|false) 標準エラーに出す行 [実行ログだけに足す部分]
run_worker_info() {
  execution_log_write "$1" INFO "$3${4:-}"
  if [ "$2" = true ]; then
    printf 'info: %s\n' "$3" >&2
  fi
}

# 依頼を 1 件取り出して比較する
# 引数: verbose(true|false)
# 戻り値: 0 … 1 件処理した / 1 … 依頼が無い / 6 … 失敗
run_worker_cycle() {
  local now lease_until id status=0
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$((RELAY_GATE_CLOCK_EPOCH + RUN_WORKER_LEASE_MINUTES * 60))"
  lease_until="$RELAY_GATE_CLOCK_TEXT"
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
  now="$RELAY_GATE_CLOCK_TEXT"
  rdb_client_begin_limit "$FINAL_CONFIG_DB_LIMIT_SEC"
  final_request_repo_claim "$FINAL_CONFIG_CONN_REF" "$RUN_WORKER_ID" "$now" "$lease_until" || status=$?
  if [ "$status" -eq "$RDB_CLIENT_STATUS_CONNECTION_FAILED" ]; then
    command_report "$EXECUTION_LOG_NO_RUN_ID" \
      "error: management db connection failed worker_id=$RUN_WORKER_ID conn_ref=$FINAL_CONFIG_SHOWN_CONN_REF"
    return 6
  elif [ "$status" -ne 0 ]; then
    command_report "$EXECUTION_LOG_NO_RUN_ID" "error: management db query failed worker_id=$RUN_WORKER_ID"
    return 6
  fi
  if [ "$FINAL_REQUEST_REPO_RELEASED" -gt 0 ]; then
    execution_log_write "$EXECUTION_LOG_NO_RUN_ID" WARN "lease expired requests reset count=$FINAL_REQUEST_REPO_RELEASED"
  fi
  id="$FINAL_REQUEST_REPO_ID"
  if [ -z "$id" ]; then
    run_worker_info "$EXECUTION_LOG_NO_RUN_ID" "$1" "no request to claim worker_id=$RUN_WORKER_ID"
    return 1
  fi
  run_worker_info "$id" "$1" "claimed final_crosscheck_id=$id worker_id=$RUN_WORKER_ID" " lease_until=$lease_until"
  execute_comparison "$RUN_WORKER_ID" "$RUN_WORKER_COMPARE_COMMAND" "$id"
}

# 止められるまで繰り返す。1 件処理したら続けて次を見て、依頼が無いときと失敗したときだけ間隔をあける
# 引数: verbose(true|false)
run_worker_loop() {
  while [ "$RUN_WORKER_STOPPED" = false ]; do
    if ! run_worker_cycle "$1" && [ "$RUN_WORKER_STOPPED" = false ]; then
      # 待っているあいだに止められたら、すぐに終わる
      sleep "$RUN_WORKER_POLL_INTERVAL_SEC" &
      wait "$!" || kill "$!" 2>/dev/null || true
    fi
  done
}
