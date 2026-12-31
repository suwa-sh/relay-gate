#!/usr/bin/env bash
# usecase: 速報比較の依頼の作り直し(業務ジョブは動かさない。比較は worker が通常どおり行う)。
# 仕様: docs/specs/latest/実行復旧業務/background 側リランフロー/速報比較依頼だけを新規作成する/tier-ops.md「UC ロジック」
# 依存: domain(rerun_decision)、repository(rerun_repo)、gateway(execution_log / rdb_client)、usecase(command_config / confirm_stop / rerun_slot)

# 管理 DB の参照の失敗を 1 行で知らせる
# 引数: rdb_client の戻り値 source_run_id
# 戻り値: 6
rerun_request_report_query_failed() {
  if [ "$1" -eq "$RDB_CLIENT_STATUS_CONNECTION_FAILED" ]; then
    command_report "$2" "error: management db connection failed run_id=$2 role=rapid-crosscheck conn_ref=$CONFIRM_STOP_SHOWN_CONN_REF"
  else
    command_report "$2" "error: management db query failed run_id=$2"
  fi
  return 6
}

# 引数: source_run_id
# 戻り値: 0 / 3 … 作り直せない / 6 … 管理 DB の失敗
rerun_request_precheck() {
  local source="$1" status=0 fields="source_run_id=$1 role=rapid-crosscheck mode=-"
  if [ "$COMMAND_CONFIG_MODE" = off ]; then
    execution_log_write "$source" INFO "rerun rejected reason=management_db_not_configured $fields status=-"
    command_report "$source" "error: management db is not configured (RAPID_CROSSCHECK_MODE=off) run_id=$source role=rapid-crosscheck"
    return 3
  fi
  rerun_repo_read_request "$CONFIRM_STOP_CONN_REF" "$source" || status=$?
  if [ "$status" -ne 0 ]; then
    rerun_request_report_query_failed "$status" "$source"
    return
  fi
  if ! rerun_decision_check_request "$source" "$RERUN_REPO_REQUEST_STATUS"; then
    execution_log_write "$source" INFO "rerun rejected reason=$RERUN_DECISION_REASON $fields status=${RERUN_REPO_REQUEST_STATUS:--}"
    if [ -z "$RERUN_REPO_REQUEST_STATUS" ]; then
      command_report "$source" "error: source request not found run_id=$source role=rapid-crosscheck"
    else
      command_report "$source" "error: source request is not rerunnable run_id=$source role=rapid-crosscheck status=$RERUN_REPO_REQUEST_STATUS"
    fi
    printf '%s\n' "$RERUN_DECISION_HINT" >&2
    return 3
  fi
  rerun_info "$source" "precheck passed $fields status=$RERUN_REPO_REQUEST_STATUS"
}

# RerunRequestCommand
# 引数: source_run_id
# 戻り値: コマンドの終了コード
rerun_request() {
  local source="$1" attempt status=0 issued=false
  rdb_client_begin_limit "$CONFIRM_STOP_DB_LIMIT_SEC"
  rerun_request_precheck "$source" || return
  for ((attempt = 0; attempt < RERUN_ISSUE_ATTEMPTS; attempt++)); do
    rerun_generate_run_id "$RERUN_REPO_REQUEST_JOB_ID" || continue
    rerun_repo_check_run "$CONFIRM_STOP_CONN_REF" "$RERUN_RUN_ID" || status=$?
    if [ "$status" -ne 0 ]; then
      rerun_request_report_query_failed "$status" "$source"
      return
    elif [ "$RERUN_REPO_RUN_EXISTS" = false ]; then
      issued=true
      break
    fi
  done
  if [ "$issued" = false ]; then
    command_report "$source" "error: run_id is not issued source_run_id=$source"
    return 6
  fi
  rerun_now
  if ! rerun_repo_recreate_request "$CONFIRM_STOP_CONN_REF" "$RERUN_RUN_ID" "$source" "$RERUN_NOW"; then
    rerun_report_insert_failed "$RERUN_RUN_ID" "$RERUN_REPO_FAILED_TABLE"
    return
  fi
  rerun_info "$RERUN_RUN_ID" \
    "rapid request recreated operator=$CONFIRM_STOP_OPERATOR source_run_id=$source new_run_id=$RERUN_RUN_ID job_id=$RERUN_REPO_REQUEST_JOB_ID"
  printf '%s\n' "role=rapid-crosscheck" "job_id=$RERUN_REPO_REQUEST_JOB_ID" "request_status=REQUESTED" "run_id=$RERUN_RUN_ID" "parent_run_id=$source"
}
