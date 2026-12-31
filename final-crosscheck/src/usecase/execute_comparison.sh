#!/usr/bin/env bash
# usecase: 取り出した確報比較の依頼の比較ツールを動かし、結果を依頼に残す。
# 仕様: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/比較ツールで日次全量比較を実行して結果を保存する/tier-final-crosscheck.md
# 比較ツールの非 0 は結果であり、worker の失敗にしない。成果物のファイルは作らない。
# 依存: domain(visible_text / relay_gate_clock / final_crosscheck)、repository(final_request_repo)、
#       gateway(execution_log / rdb_client / compare_tool)、usecase(command_config / final_config)

# 結果を残せないときのやり直しの回数と間隔(仮置き)
EXECUTE_COMPARISON_SAVE_TRIES=3
EXECUTE_COMPARISON_SAVE_INTERVAL_SEC=5

# 依頼を終わらせる(結果を残せなければ、間隔をあけてやり直す)
# 引数: final_crosscheck_id status exit_code error_summary [stdout_file stderr_file]
# 戻り値: 0 … 残した、または依頼がすでに終わっていた / 6 … 残せない
execute_comparison_finish() {
  local id="$1" tries
  shift
  for ((tries = 1; tries <= EXECUTE_COMPARISON_SAVE_TRIES; tries++)); do
    if [ "$tries" -gt 1 ]; then
      sleep "$EXECUTE_COMPARISON_SAVE_INTERVAL_SEC"
    fi
    relay_gate_clock_now
    relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
    rdb_client_begin_limit "$FINAL_CONFIG_DB_LIMIT_SEC"
    if final_request_repo_finish "$FINAL_CONFIG_CONN_REF" "$id" "$RELAY_GATE_CLOCK_TEXT" "$@"; then
      if [ "$FINAL_REQUEST_REPO_CHANGED" = true ]; then
        execution_log_write "$id" INFO "request completed final_crosscheck_id=$id status=$1 exit_code=$2"
      else
        execution_log_write "$id" WARN "request already terminal final_crosscheck_id=$id status=$FINAL_REQUEST_REPO_STATUS"
      fi
      return 0
    fi
  done
  command_report "$id" "error: management db update failed final_crosscheck_id=$id"
  return 6
}

# 引数: worker_id compare_command final_crosscheck_id
# 戻り値: 0 … 依頼を終わりまで処理した / 6 … 起動できない・管理 DB の失敗
execute_comparison() {
  local id="$3" started command
  local -a argv=()
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
  rdb_client_begin_limit "$FINAL_CONFIG_DB_LIMIT_SEC"
  if ! final_request_repo_start "$FINAL_CONFIG_CONN_REF" "$id" "$1" "$RELAY_GATE_CLOCK_TEXT"; then
    command_report "$id" "error: management db update failed final_crosscheck_id=$id"
    return 6
  fi
  if [ "$FINAL_REQUEST_REPO_CHANGED" = false ]; then
    execution_log_write "$id" WARN "request not claimable status changed final_crosscheck_id=$id"
    return 0
  fi
  execution_log_write "$id" INFO "comparison started final_crosscheck_id=$id"
  # 空白で分けるだけで、シェルの記法は解釈しない(shared_rules.compare_command_argv)
  IFS=$' \t' read -r -a argv <<<"$2"
  visible_text "${argv[0]}"
  command="$VISIBLE_TEXT"
  execution_log_write "$id" INFO "compare tool started command=$command"
  started="${EPOCHREALTIME//[!0-9]/}"
  if ! compare_tool_run "${argv[@]}"; then
    command_report "$id" "error: compare tool launch failed final_crosscheck_id=$id command=$command"
    execute_comparison_finish "$id" FAILED 6 "launch failed" || true
    return 6
  fi
  execution_log_write "$id" INFO \
    "compare tool finished exit_code=$COMPARE_TOOL_EXIT_CODE duration_ms=$(((${EPOCHREALTIME//[!0-9]/} - started) / 1000))"
  final_crosscheck_status "$COMPARE_TOOL_EXIT_CODE"
  execute_comparison_finish "$id" "$FINAL_CROSSCHECK_STATUS" "$COMPARE_TOOL_EXIT_CODE" "" "$COMPARE_TOOL_DIR/stdout.text" "$COMPARE_TOOL_DIR/stderr.text"
}
