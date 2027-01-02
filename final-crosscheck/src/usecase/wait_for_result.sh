#!/usr/bin/env bash
# usecase: 確報比較の依頼を登録し、終わるまで待って、保存された結果をそのまま返す。
# 仕様: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/確報比較依頼を登録して終端状態まで待機する/tier-final-crosscheck.md /
#       同 保存済みの確報結果をジョブスケジューラへ返す/tier-final-crosscheck.md
# 依頼の状態は変えない。待っているあいだは標準出力・標準エラーに何も出さない。
# 依存: domain(relay_gate_clock / final_crosscheck)、repository(final_request_repo)、gateway(execution_log / rdb_client)、
#       usecase(command_config / final_config / wait_for_background)

WAIT_FOR_RESULT_INTERVAL_SEC=60
WAIT_FOR_RESULT_LIMIT_SEC=604800
# 続けて失敗してよい読み取りの回数(仮置き)
WAIT_FOR_RESULT_RETRIES=3

# 引数: config_dir
# 戻り値: 0 / 2 … 設定エラー
wait_for_result_load_config() {
  final_config_load "$1" FINAL_DB_CONN_REF || return 2
  final_config_positive FINAL_POLL_INTERVAL_SEC WAIT_FOR_RESULT_INTERVAL_SEC || return 2
  final_config_positive FINAL_POLL_LIMIT_SEC WAIT_FOR_RESULT_LIMIT_SEC || return 2
  wait_for_background_load_config || return 2
}

# 依頼を登録する。識別子は FINAL_CROSSCHECK_ID
# 戻り値: 0 / 6 … 登録できない
wait_for_result_register() {
  local random status=0
  random="$(LC_ALL=C od -An -N4 -tx1 /dev/urandom 2>/dev/null)" || random=""
  relay_gate_clock_now
  relay_gate_clock_format_run_id_time "$RELAY_GATE_CLOCK_EPOCH"
  if ! final_crosscheck_build_id "$RELAY_GATE_CLOCK_TEXT" "${random//[$' \t\n']/}"; then
    command_report "$EXECUTION_LOG_NO_RUN_ID" "error: random number is not available path: /dev/urandom"
    return 6
  fi
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
  rdb_client_begin_limit "$FINAL_CONFIG_DB_LIMIT_SEC"
  final_request_repo_insert "$FINAL_CONFIG_CONN_REF" "$FINAL_CROSSCHECK_ID" "$RELAY_GATE_CLOCK_TEXT" || status=$?
  if [ "$status" -eq "$RDB_CLIENT_STATUS_CONNECTION_FAILED" ]; then
    command_report "$FINAL_CROSSCHECK_ID" "error: management db connection failed conn_ref=$FINAL_CONFIG_SHOWN_CONN_REF"
    return 6
  elif [ "$status" -ne 0 ]; then
    command_report "$FINAL_CROSSCHECK_ID" "error: management db query failed final_crosscheck_id=$FINAL_CROSSCHECK_ID"
    return 6
  fi
  execution_log_write "$FINAL_CROSSCHECK_ID" INFO "request registered final_crosscheck_id=$FINAL_CROSSCHECK_ID status=REQUESTED"
}

# 管理 DB を読む。失敗したら、間隔をあけてやり直す
# 引数: 読む関数(final_request_repo_read_status / final_request_repo_read_result)
# 戻り値: 0 / 6 … 続けて失敗した
wait_for_result_read() {
  local tries
  for ((tries = 0; tries <= WAIT_FOR_RESULT_RETRIES; tries++)); do
    if [ "$tries" -gt 0 ]; then
      execution_log_write "$FINAL_CROSSCHECK_ID" WARN "management db query failed final_crosscheck_id=$FINAL_CROSSCHECK_ID retry=$tries"
      sleep "$WAIT_FOR_RESULT_INTERVAL_SEC"
    fi
    rdb_client_begin_limit "$FINAL_CONFIG_DB_LIMIT_SEC"
    if "$1" "$FINAL_CONFIG_CONN_REF" "$FINAL_CROSSCHECK_ID"; then
      return 0
    fi
  done
  command_report "$FINAL_CROSSCHECK_ID" "error: management db query failed final_crosscheck_id=$FINAL_CROSSCHECK_ID"
  return 6
}

# 依頼が終わるまで待つ
# 戻り値: 0 … 終わった / 6 … 上限を超えた・読めない
wait_for_result_poll() {
  local started="$SECONDS" elapsed
  while :; do
    sleep "$WAIT_FOR_RESULT_INTERVAL_SEC"
    wait_for_result_read final_request_repo_read_status || return 6
    if final_crosscheck_is_terminal "$FINAL_REQUEST_REPO_STATUS"; then
      return 0
    fi
    elapsed=$((SECONDS - started))
    execution_log_write "$FINAL_CROSSCHECK_ID" INFO \
      "polling final_crosscheck_id=$FINAL_CROSSCHECK_ID status=$FINAL_REQUEST_REPO_STATUS elapsed_minutes=$((elapsed / 60))"
    if [ "$elapsed" -gt "$WAIT_FOR_RESULT_LIMIT_SEC" ]; then
      command_report "$FINAL_CROSSCHECK_ID" \
        "error: polling limit exceeded final_crosscheck_id=$FINAL_CROSSCHECK_ID status=$FINAL_REQUEST_REPO_STATUS limit_sec=$WAIT_FOR_RESULT_LIMIT_SEC"
      command_report "$FINAL_CROSSCHECK_ID" \
        "hint: the request is left unchanged; check final-crosscheck-worker.sh, then abort with abort-final-crosscheck.sh --run-id $FINAL_CROSSCHECK_ID if needed"
      return 6
    fi
  done
}

# 保存された出力をそのまま出し、保存された終了コードを返す(状態名や説明は足さない)
# 戻り値: 保存された終了コード / 6 … 終了コードが無い・終了コードにできない値・読めない
wait_for_result_relay() {
  local LC_ALL=C exit_code
  wait_for_result_read final_request_repo_read_result || return 6
  exit_code="$FINAL_REQUEST_REPO_EXIT_CODE"
  execution_log_write "$FINAL_CROSSCHECK_ID" INFO "relay final_crosscheck_id=$FINAL_CROSSCHECK_ID status=$FINAL_REQUEST_REPO_STATUS \
exit_code=${exit_code:--} stdout_bytes=${#FINAL_REQUEST_REPO_STDOUT} stderr_bytes=${#FINAL_REQUEST_REPO_STDERR}"
  if [ -z "$exit_code" ]; then
    execution_log_write "$FINAL_CROSSCHECK_ID" WARN \
      "relay without stored exit_code final_crosscheck_id=$FINAL_CROSSCHECK_ID status=$FINAL_REQUEST_REPO_STATUS"
    exit_code=6
  elif ! final_crosscheck_is_exit_code "$exit_code"; then
    execution_log_write "$FINAL_CROSSCHECK_ID" ERROR "exit_code out of range value=$exit_code"
    exit_code=6
  fi
  # 出力の受け手が先に閉じても、比較の終了コードを返す
  trap '' PIPE
  if ! { printf '%s' "$FINAL_REQUEST_REPO_STDOUT"; } 2>/dev/null || ! printf '%s' "$FINAL_REQUEST_REPO_STDERR" >&2; then
    execution_log_write "$FINAL_CROSSCHECK_ID" WARN "relay output failed final_crosscheck_id=$FINAL_CROSSCHECK_ID"
  fi
  return "$exit_code"
}
