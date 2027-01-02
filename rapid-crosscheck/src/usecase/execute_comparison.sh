#!/usr/bin/env bash
# usecase: 取り出した依頼の比較ツールを動かし、結果を依頼に残す。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/比較ツールでジョブ単位比較を実行して結果を登録する/tier-rapid-crosscheck.md「処理フロー」
# 比較ツールの非 0 は結果であり、worker の失敗にしない。
# 依存: domain(visible_text / relay_gate_clock / rapid_run / compare_command)、repository(rapid_request_repo)、
#       gateway(execution_log / rdb_client / compare_tool)、usecase(command_config)

# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)

# 結果を残せないときのやり直しの回数と間隔、管理 DB の 1 回の処理を打ち切る秒数(仮置き)
EXECUTE_COMPARISON_SAVE_TRIES=3
EXECUTE_COMPARISON_SAVE_INTERVAL_SEC=5
EXECUTE_COMPARISON_DB_LIMIT_SEC=30

# 依頼の最後の状態(標準出力の 2 行に使う)
EXECUTE_COMPARISON_STATUS=""
EXECUTE_COMPARISON_EXIT_CODE="-"

# 今のローカル日時を RELAY_GATE_CLOCK_TEXT に載せる
execute_comparison_now() {
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
}

# 依頼を終わらせる(結果を残せなければ、間隔をあけてやり直す)
# 引数: conn_ref run_id worker_id status exit_code error_summary [stdout_file stderr_file]
# 戻り値: 0 … 残した、または依頼がすでに終わっていた / 6 … 残せない
execute_comparison_finish() {
  local conn_ref="$1" run_id="$2" worker_id="$3" tries
  shift 3
  for ((tries = 1; tries <= EXECUTE_COMPARISON_SAVE_TRIES; tries++)); do
    if [ "$tries" -gt 1 ]; then
      sleep "$EXECUTE_COMPARISON_SAVE_INTERVAL_SEC"
    fi
    execute_comparison_now
    rdb_client_begin_limit "$EXECUTE_COMPARISON_DB_LIMIT_SEC"
    if rapid_request_repo_finish "$conn_ref" "$run_id" "$worker_id" "$RELAY_GATE_CLOCK_TEXT" "$@"; then
      EXECUTE_COMPARISON_STATUS="$RAPID_REQUEST_REPO_STATUS"
      if [ "$RAPID_REQUEST_REPO_FINISHED" = false ]; then
        execution_log_write "$run_id" WARN "request already terminal run_id=$run_id status=$RAPID_REQUEST_REPO_STATUS"
        return 0
      fi
      EXECUTE_COMPARISON_EXIT_CODE="$2"
      if [ "$RAPID_REQUEST_REPO_RUN_COMPLETED" = true ]; then
        execution_log_write "$run_id" INFO "parallel_run status changed from=RUNNING to=COMPLETED run_id=$run_id"
      fi
      return 0
    fi
  done
  command_report "$run_id" "error: management db update failed run_id=$run_id"
  return 6
}

# 引数: conn_ref worker_id compare_command run_id job_id
# 戻り値: 0 … 依頼を終わりまで処理した / 6 … 起動できない・値が不正・管理 DB の失敗。
#         EXECUTE_COMPARISON_STATUS が空なら、依頼の状態を決められなかった
execute_comparison() {
  local conn_ref="$1" worker_id="$2" run_id="$4" started command
  EXECUTE_COMPARISON_STATUS=""
  EXECUTE_COMPARISON_EXIT_CODE="-"
  execute_comparison_now
  rdb_client_begin_limit "$EXECUTE_COMPARISON_DB_LIMIT_SEC"
  if ! rapid_request_repo_start "$conn_ref" "$run_id" "$worker_id" "$RELAY_GATE_CLOCK_TEXT"; then
    command_report "$run_id" "error: management db update failed run_id=$run_id"
    return 6
  fi
  if [ "$RAPID_REQUEST_REPO_STARTED" = false ]; then
    EXECUTE_COMPARISON_STATUS="$RAPID_REQUEST_REPO_STATUS"
    if [ "$RAPID_REQUEST_REPO_STATUS" = ABORTED ]; then
      execution_log_write "$run_id" WARN "comparison not started run_id=$run_id worker_id=$worker_id reason=request_aborted"
    else
      execution_log_write "$run_id" WARN "request not owned run_id=$run_id status=$RAPID_REQUEST_REPO_STATUS"
    fi
    return 0
  fi

  if ! compare_command_build "$3" "$run_id" "$5" "$RAPID_REQUEST_REPO_PARAMETERS" \
    "$RAPID_REQUEST_REPO_BLUE_EXIT_CODE" "$RAPID_REQUEST_REPO_GREEN_EXIT_CODE"; then
    command_report "$run_id" "error: compare request value is invalid run_id=$run_id field=$COMPARE_COMMAND_INVALID_FIELD"
    execute_comparison_finish "$conn_ref" "$run_id" "$worker_id" FAILED 6 "invalid request value: $COMPARE_COMMAND_INVALID_FIELD" || true
    return 6
  fi
  visible_text "${COMPARE_COMMAND_ARGV[0]}"
  command="$VISIBLE_TEXT"
  execution_log_write "$run_id" INFO "compare started run_id=$run_id command=$command"
  started="${EPOCHREALTIME//[!0-9]/}"
  if ! compare_tool_run "${COMPARE_COMMAND_ARGV[@]}"; then
    command_report "$run_id" "error: compare tool launch failed run_id=$run_id command=$command"
    execute_comparison_finish "$conn_ref" "$run_id" "$worker_id" FAILED 6 "launch failed" || true
    return 6
  fi
  execution_log_write "$run_id" INFO \
    "compare finished run_id=$run_id exit_code=$COMPARE_TOOL_EXIT_CODE duration_ms=$(((${EPOCHREALTIME//[!0-9]/} - started) / 1000))"
  rapid_run_status "$COMPARE_TOOL_EXIT_CODE"
  execute_comparison_finish "$conn_ref" "$run_id" "$worker_id" "$RAPID_RUN_STATUS" "$COMPARE_TOOL_EXIT_CODE" "" \
    "$COMPARE_TOOL_DIR/stdout.text" "$COMPARE_TOOL_DIR/stderr.text"
}
