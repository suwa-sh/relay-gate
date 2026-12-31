#!/usr/bin/env bash
# usecase: 参照系のコマンド(run-lineage.sh / hang-detect-trend.sh)。状態を変えない。
# 仕様: docs/specs/latest/実行復旧業務/background 側リランフロー/リラン結果を parent_run_id で追跡する/tier-ops.md、
#       同 実行監視業務/background 実行監視フロー/hang_detect_limit_minutes をジョブごとに調整する/tier-ops.md、
#       _cross-cutting/ux-ui/data-visualization.md(列の定義)
# 依存: domain(visible_text / relay_gate_clock)、repository(history_repo)、gateway(execution_log / rdb_client)、usecase(command_config / confirm_stop)

SHOW_HISTORY_VERBOSE=false

# 設定を読む
# 引数: config_dir 実行ログに書く run_id
# 戻り値: 0 / 2 … 設定エラー / 3 … 管理 DB を使わない設置
show_history_load_config() {
  confirm_stop_load_rapid_config "$1" || return
  if [ -z "$CONFIRM_STOP_CONN_REF" ]; then
    command_report "$2" "error: management db is not configured (RAPID_CROSSCHECK_MODE=off)"
    return 3
  fi
  rdb_client_begin_limit "$CONFIRM_STOP_DB_LIMIT_SEC"
}

# 管理 DB の失敗を 1 行で知らせる
# 引数: rdb_client の戻り値 実行ログに書く run_id 値の並び(空可。前に空白を付ける)
# 戻り値: 6
show_history_report_db() {
  if [ "$1" -eq "$RDB_CLIENT_STATUS_CONNECTION_FAILED" ]; then
    command_report "$2" "error: management db connection failed$3 conn_ref=$CONFIRM_STOP_SHOWN_CONN_REF"
  else
    command_report "$2" "error: management db query failed${3:- conn_ref=$CONFIRM_STOP_SHOWN_CONN_REF}"
  fi
  return 6
}

# HISTORY_REPO_ROWS を見出しつきで出す。上限を超えていれば切り詰めて知らせる
# 引数: 実行ログに書く run_id 上限の行数 列名...
show_history_print() {
  local run_id="$1" limit="$2" IFS=$'\t' truncated=false
  shift 2
  if [ "${#HISTORY_REPO_ROWS[@]}" -gt "$limit" ]; then
    truncated=true
    HISTORY_REPO_ROWS=("${HISTORY_REPO_ROWS[@]:0:$limit}")
  fi
  printf '%s\n' "$*" ${HISTORY_REPO_ROWS[@]+"${HISTORY_REPO_ROWS[@]}"}
  if [ "$truncated" = true ]; then
    command_report "$run_id" "warn: output truncated limit=$limit"
  fi
}

# 引数: config_dir artifact_root run_id limit
# 戻り値: コマンドの終了コード
show_history_lineage() {
  local artifact_root="$2" run_id="$3" limit="$4" status=0 row id
  show_history_load_config "$1" "$run_id" || return
  history_repo_find_root "$CONFIRM_STOP_CONN_REF" "$run_id" || status=$?
  if [ "$status" -eq 0 ] && [ -n "$HISTORY_REPO_CYCLE" ]; then
    command_report "$run_id" "error: lineage cycle detected run_id=$HISTORY_REPO_CYCLE"
    return 6
  elif [ "$status" -eq 0 ] && [ -z "$HISTORY_REPO_ROOT" ]; then
    command_report "$run_id" "error: run not found run_id=$run_id"
    return 3
  elif [ "$status" -eq 0 ]; then
    history_repo_read_lineage "$CONFIRM_STOP_CONN_REF" "$HISTORY_REPO_ROOT" "$limit" || status=$?
  fi
  if [ "$status" -ne 0 ]; then
    show_history_report_db "$status" "$run_id" " run_id=$run_id"
    return
  fi
  show_history_print "$run_id" "$limit" depth run_id parent_run_id job_id role run_status requested_at completed_at
  if [ "$SHOW_HISTORY_VERBOSE" = true ]; then
    for row in "${HISTORY_REPO_ROWS[@]}"; do
      IFS=$'\t' read -r _ id _ <<<"$row"
      visible_text "$artifact_root/facade/$id"
      printf 'info: artifact_dir: %s run_id=%s\n' "$VISIBLE_TEXT" "$id" >&2
    done
  fi
  execution_log_write "$run_id" INFO "lineage queried rows=${#HISTORY_REPO_ROWS[@]} root_run_id=$HISTORY_REPO_ROOT"
}

# 引数: config_dir since(空可) job_id(空可) role(空可) all(true|false) limit
# 戻り値: コマンドの終了コード
show_history_trend() {
  local status=0 message
  show_history_load_config "$1" "$EXECUTION_LOG_NO_RUN_ID" || return
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
  history_repo_read_trend "$CONFIRM_STOP_CONN_REF" "$2" "$RELAY_GATE_CLOCK_TEXT" "$3" "$4" "$5" "$6" || status=$?
  if [ "$status" -ne 0 ]; then
    show_history_report_db "$status" "$EXECUTION_LOG_NO_RUN_ID" ""
    return
  fi
  show_history_print "$EXECUTION_LOG_NO_RUN_ID" "$6" job_id role run_count hang_suspected_count completed_after_alert_count \
    max_elapsed_minutes_at_alert last_elapsed_minutes_at_alert current_limit_minutes
  message="query since=$HISTORY_REPO_SINCE job_id=${3:--} role=${4:--} rows=${#HISTORY_REPO_ROWS[@]}"
  execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO "$message"
  if [ "$SHOW_HISTORY_VERBOSE" = true ]; then
    printf 'info: %s\n' "$message" >&2
  fi
}
