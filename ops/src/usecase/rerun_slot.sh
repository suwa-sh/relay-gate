#!/usr/bin/env bash
# usecase: background の slot のリラン(検証 → 元の実行設定の復元 → 新しい run_id で runner を起動)。
# 仕様: docs/specs/latest/実行復旧業務/background 側リランフロー/リラン対象を検証する/tier-ops.md、
#       同 元の execution-spec.json から復元して新しい run_id で起動する/tier-ops.md「UC ロジック」
# 依存: domain(rerun_decision / restored_spec / execution_spec_reader / relay_gate_clock / visible_text)、
#       repository(slot_artifact_repo / run_state_repo / rerun_repo)、gateway(execution_log / filesystem_adapter / rdb_client / runner_launcher)、
#       usecase(command_config / confirm_stop / stop_execution / rerun_config)

# 新しい run_id を決める試行の回数
RERUN_ISSUE_ATTEMPTS=3
RERUN_VERBOSE=false

# 途中の経過を実行ログに残す(--verbose なら標準エラーにも出す)
# 引数: run_id message
rerun_info() {
  execution_log_write "$1" INFO "$2"
  if [ "$RERUN_VERBOSE" = true ]; then
    printf 'info: %s\n' "$2" >&2
  fi
}

# 今の日時(ローカル)を RERUN_NOW に載せる
RERUN_NOW=""
rerun_now() {
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
  RERUN_NOW="$RELAY_GATE_CLOCK_TEXT"
}

# run_id の候補を RERUN_RUN_ID に載せる
# 引数: job_id
RERUN_RUN_ID=""
rerun_generate_run_id() {
  local hex
  hex="$(LC_ALL=C od -An -N4 -tx1 /dev/urandom 2>/dev/null)" || return 1
  hex="${hex//[$' \t\n']/}"
  [[ "$hex" =~ ^[0-9a-f]{8}$ ]] || return 1
  relay_gate_clock_now
  relay_gate_clock_format_run_id_time "$RELAY_GATE_CLOCK_EPOCH"
  RERUN_RUN_ID="$RELAY_GATE_CLOCK_TEXT-$1-$hex"
}

# 元の slot を確かめる
# 引数: artifact_root source_run_id role
# 戻り値: 0 … リランできる(元の文書は RERUN_SLOT_DOCUMENT)/ 3 … できない / 6 … 元の実行設定を読めない
RERUN_SLOT_DOCUMENT=""
rerun_slot_precheck() {
  local source="$2" role="$3" run_dir="$1/facade/$2" spec mode status fields
  spec="$run_dir/execution-spec.json"
  visible_text "$spec"
  if [ ! -e "$spec" ]; then
    execution_log_write "$source" INFO "rerun rejected reason=source_not_found source_run_id=$source role=$role mode=- status=-"
    command_report "$source" "error: execution-spec not found run_id=$source path: $VISIBLE_TEXT"
    return 3
  fi
  RERUN_SLOT_DOCUMENT=""
  if ! filesystem_adapter_read_text "$spec" || ! execution_spec_read "$FILESYSTEM_ADAPTER_TEXT"; then
    command_report "$source" "error: execution-spec is not readable run_id=$source path: $VISIBLE_TEXT"
    return 6
  fi
  RERUN_SLOT_DOCUMENT="$FILESYSTEM_ADAPTER_TEXT"
  execution_spec_read_get slots "$role"
  if [ "$EXECUTION_SPEC_READ_TYPE" != o ]; then
    mode=off
    status="-"
  else
    execution_spec_read_get slots "$role" mode
    mode="$EXECUTION_SPEC_READ_VALUE"
    case "$mode" in
      foreground | background) ;;
      *)
        command_report "$source" "error: execution-spec is not readable run_id=$source path: $VISIBLE_TEXT missing=slots.$role.mode"
        return 6
        ;;
    esac
    stop_execution_read_status "$run_dir/$role"
    status="${SLOT_EXECUTION_STATUS:--}"
  fi
  if ! rerun_decision_check_slot "$source" "$role" "$mode" "$status"; then
    execution_log_write "$source" INFO "rerun rejected reason=$RERUN_DECISION_REASON source_run_id=$source role=$role mode=$mode status=$status"
    fields="mode=$mode status=$status"
    [ "$RERUN_DECISION_REASON" != source_running ] || fields="status=$status"
    command_report "$source" "error: source run is not rerunnable run_id=$source role=$role $fields"
    printf '%s\n' "$RERUN_DECISION_HINT" >&2
    return 3
  fi
  if ! restored_spec_check_keys "$role"; then
    command_report "$source" "error: execution-spec is not readable run_id=$source path: $VISIBLE_TEXT missing=${RESTORED_SPEC_MISSING// /,}"
    return 6
  fi
  rerun_info "$source" "precheck passed source_run_id=$source role=$role mode=$mode status=$status"
}

# 引数: new_run_id 表の名前
# 戻り値: 6
rerun_report_insert_failed() {
  command_report "$1" "error: management db insert failed table=$2 run_id=$1"
  return 6
}

# 引数: new_run_id 書けない場所
# 戻り値: 6
rerun_slot_report_unwritable() {
  visible_text "$2"
  command_report "$1" "error: artifact dir is not writable path: $VISIBLE_TEXT"
  return 6
}

# 起動できなかった slot の成果物と記録を残す
# 引数: new_run_id role role_dir
# 戻り値: 6
rerun_slot_close_failed() {
  local message
  visible_text "$RERUN_CONFIG_RUNNER"
  message="error: runner failed to start run_id=$1 role=$2 runner=$VISIBLE_TEXT"
  command_report "$1" "$message"
  if ! run_state_repo_publish_time "$3/$FILESYSTEM_ADAPTER_STARTED_AT_FILE" || ! filesystem_adapter_publish_failure "$3" 6 "$message"; then
    execution_log_write "$1" ERROR "runner result write failed run_id=$1 role=$2"
  fi
  if [ -n "$CONFIRM_STOP_CONN_REF" ]; then
    rerun_now
    rdb_client_begin_limit "$CONFIRM_STOP_DB_LIMIT_SEC"
    if ! rerun_repo_mark_failed "$CONFIRM_STOP_CONN_REF" "$1" "$2" "$RERUN_NOW"; then
      execution_log_write "$1" ERROR "management db update failed table=slot_executions run_id=$1"
    fi
  fi
  return 6
}

# RerunSlotCommand
# 引数: config_dir artifact_root log_dir source_run_id role
# 戻り値: コマンドの終了コード
rerun_slot() {
  local artifact_root="$2" source="$4" role="$5" other=blue job_id attempt run_dir="" role_dir spec
  rerun_slot_precheck "$artifact_root" "$source" "$role" || return
  [ "$role" = green ] || other=green
  execution_spec_read_get job_id
  job_id="$EXECUTION_SPEC_READ_VALUE"
  for ((attempt = 0; attempt < RERUN_ISSUE_ATTEMPTS; attempt++)); do
    if rerun_generate_run_id "$job_id" && [ ! -e "$artifact_root/facade/$RERUN_RUN_ID" ]; then
      run_dir="$artifact_root/facade/$RERUN_RUN_ID"
      break
    fi
  done
  if [ -z "$run_dir" ]; then
    command_report "$source" "error: run_id is not issued source_run_id=$source"
    return 6
  fi
  role_dir="$run_dir/$role"
  spec="$run_dir/execution-spec.json"
  relay_gate_clock_now
  relay_gate_clock_format_utc "$RELAY_GATE_CLOCK_EPOCH"
  if ! restored_spec_build "$RERUN_SLOT_DOCUMENT" "$RERUN_RUN_ID" "$source" "$RELAY_GATE_CLOCK_TEXT"; then
    visible_text "$artifact_root/facade/$source/execution-spec.json"
    command_report "$source" "error: execution-spec is not readable run_id=$source path: $VISIBLE_TEXT"
    return 6
  fi

  rdb_client_begin_limit "$CONFIRM_STOP_DB_LIMIT_SEC"
  rerun_now
  if [ -n "$CONFIRM_STOP_CONN_REF" ]; then
    if ! rerun_repo_create_run "$CONFIRM_STOP_CONN_REF" "$RERUN_RUN_ID" "$source" "$job_id" "$RESTORED_SPEC_PARAMS" "$spec" "$RERUN_NOW" "$other"; then
      rerun_report_insert_failed "$RERUN_RUN_ID" "$RERUN_REPO_FAILED_TABLE"
      return
    fi
    rerun_info "$RERUN_RUN_ID" "management db inserted table=parallel_runs,rapid_runs run_id=$RERUN_RUN_ID"
    if [ "$RERUN_REPO_PARENT_RECORDED" = false ]; then
      execution_log_write "$RERUN_RUN_ID" WARN "source run is not in management db; parent_run_id is not recorded run_id=$RERUN_RUN_ID source_run_id=$source"
    fi
  fi
  if ! mkdir -p -- "$role_dir" 2>/dev/null; then
    rerun_slot_report_unwritable "$RERUN_RUN_ID" "$run_dir"
    return
  fi
  if [ -e "$spec" ] || ! filesystem_adapter_publish_file_with_mode 0640 "$spec" "$RESTORED_SPEC_DOCUMENT"; then
    rerun_slot_report_unwritable "$RERUN_RUN_ID" "$run_dir"
    return
  fi
  if [ -n "$CONFIRM_STOP_CONN_REF" ]; then
    if ! rerun_repo_create_slot "$CONFIRM_STOP_CONN_REF" "$RERUN_RUN_ID" "$role" "$role_dir" "$RERUN_NOW"; then
      rerun_report_insert_failed "$RERUN_RUN_ID" slot_executions
      return
    fi
    rerun_info "$RERUN_RUN_ID" "management db inserted table=slot_executions run_id=$RERUN_RUN_ID"
  fi

  # 一覧がリランの結果を見るための記録。書けなくてもリランは続ける(一覧に元の異常が残るだけ)
  if ! filesystem_adapter_publish_file "$artifact_root/facade/$source/$role/$SLOT_ARTIFACT_RERUN_FILE" "$RERUN_RUN_ID"; then
    execution_log_write "$RERUN_RUN_ID" WARN "rerun link is not saved source_run_id=$source role=$role run_id=$RERUN_RUN_ID"
  fi
  rerun_config_build_runner_env "$1" "$artifact_root" "$3"
  if ! rerun_config_start_runner "$role" "$RERUN_RUN_ID" "$role_dir" --run-id "$RERUN_RUN_ID" --job-id "$job_id" --role "$role" --mode background \
    --execution-spec "$spec"; then
    rerun_slot_close_failed "$RERUN_RUN_ID" "$role" "$role_dir"
    return
  fi
  rerun_info "$RERUN_RUN_ID" \
    "rerun started operator=$CONFIRM_STOP_OPERATOR source_run_id=$source role=$role new_run_id=$RERUN_RUN_ID pid=${RUNNER_LAUNCHER_PID:--}"
  # ここから先の失敗は、runner がもう動いているため終了コードに含めない
  if [ -n "$CONFIRM_STOP_CONN_REF" ]; then
    rdb_client_begin_limit "$CONFIRM_STOP_DB_LIMIT_SEC"
    if [ -n "$RUNNER_LAUNCHER_PID" ] && ! rerun_repo_set_pid "$CONFIRM_STOP_CONN_REF" "$RERUN_RUN_ID" "$role" "$RUNNER_LAUNCHER_PID"; then
      execution_log_write "$RERUN_RUN_ID" ERROR "management db update failed table=slot_executions run_id=$RERUN_RUN_ID"
    fi
    if ! rerun_repo_mark_running "$CONFIRM_STOP_CONN_REF" "$RERUN_RUN_ID"; then
      execution_log_write "$RERUN_RUN_ID" ERROR "management db update failed table=parallel_runs run_id=$RERUN_RUN_ID"
    fi
  fi
  printf '%s\n' "role=$role" "mode=background" "pid=${RUNNER_LAUNCHER_PID:--}" "artifact_dir: $role_dir" "execution_spec: $spec" \
    "run_id=$RERUN_RUN_ID" "parent_run_id=$source"
}
