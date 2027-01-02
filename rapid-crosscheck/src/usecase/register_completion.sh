#!/usr/bin/env bash
# usecase: 完了通知を受けて自系統の結果を登録し、両系成功なら比較の依頼を作る。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報クロスチェック runner へ完了通知を送信する/tier-rapid-crosscheck.md /
#       同 両系成功時に速報比較依頼を作成する/tier-rapid-crosscheck.md「出力契約」
# 依存: domain(visible_text / relay_gate_clock / rapid_run)、repository(rapid_run_repo)、gateway(execution_log / rdb_client)、
#       usecase(command_config / crosscheck_config)

# 引数: run_id role job_id exit_code verbose(true|false)
# 戻り値: 0 / 3 … 速報実行の行が無い / 6 … 管理 DB の失敗
register_completion() {
  local run_id="$1" role="$2" status=0 now slot_status request_status="-" requested_at="-" line shown_ref
  rapid_run_status "$4"
  slot_status="$RAPID_RUN_STATUS"
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
  now="$RELAY_GATE_CLOCK_TEXT"
  rapid_run_repo_complete "$CROSSCHECK_CONFIG_CONN_REF" "$run_id" "$role" "$slot_status" "$now" || status=$?
  if [ "$status" -eq "$RDB_CLIENT_STATUS_CONNECTION_FAILED" ]; then
    visible_text "$CROSSCHECK_CONFIG_CONN_REF"
    shown_ref="$VISIBLE_TEXT"
    command_report "$run_id" "error: management db connection failed run_id=$run_id conn_ref=$shown_ref"
    return 6
  elif [ "$status" -ne 0 ] && [ "$RAPID_RUN_REPO_STEP" = update ]; then
    command_report "$run_id" "error: management db update failed run_id=$run_id role=$role"
    return 6
  elif [ "$status" -ne 0 ]; then
    command_report "$run_id" "error: management db transaction failed run_id=$run_id"
    return 6
  fi
  if [ "${#RAPID_RUN_REPO_RESULT[@]}" -eq 0 ]; then
    command_report "$run_id" "error: rapid run not found run_id=$run_id"
    return 3
  fi

  if [ "${RAPID_RUN_REPO_RESULT[job_id]}" != "$3" ]; then
    visible_text "${RAPID_RUN_REPO_RESULT[job_id]}"
    command_report "$run_id" "warn: job_id mismatch run_id=$run_id notified=$3 recorded=$VISIBLE_TEXT"
  fi
  if [ "${RAPID_RUN_REPO_RESULT[registered]}" = t ]; then
    execution_log_write "$run_id" INFO "completion registered run_id=$run_id role=$role slot_status=$slot_status"
  else
    execution_log_write "$run_id" INFO "completion already registered run_id=$run_id role=$role"
  fi
  if [ "${RAPID_RUN_REPO_RESULT[from]}" != "${RAPID_RUN_REPO_RESULT[to]}" ]; then
    execution_log_write "$run_id" INFO \
      "completion status updated run_id=$run_id from=${RAPID_RUN_REPO_RESULT[from]} to=${RAPID_RUN_REPO_RESULT[to]}"
  fi
  if [ "${RAPID_RUN_REPO_RESULT[created]}" = t ]; then
    request_status=REQUESTED
    requested_at="$now"
    visible_text "${RAPID_RUN_REPO_RESULT[job_id]}"
    execution_log_write "$run_id" INFO "request created run_id=$run_id job_id=$VISIBLE_TEXT"
  elif [ "${RAPID_RUN_REPO_RESULT[exists]}" = t ]; then
    line="request already exists run_id=$run_id"
    if [ "$5" = true ]; then
      printf 'info: %s\n' "$line" >&2
    fi
    execution_log_write "$run_id" INFO "$line"
  elif [ "${RAPID_RUN_REPO_RESULT[to]}" = BOTH_SUCCEEDED ]; then
    if [ "${RAPID_RUN_REPO_RESULT[aborted]}" = parallel_run ]; then
      command_report "$run_id" "warn: rapid request not created run_id=$run_id reason=parallel_run_aborted"
    else
      command_report "$run_id" "warn: rapid request not created run_id=$run_id role=$role reason=slot_execution_aborted"
    fi
  fi
  printf '%s\n' "run_id=$run_id" "job_id=$3" "role=$role" "slot_status=$slot_status" \
    "completion_status=${RAPID_RUN_REPO_RESULT[to]}" "request_status=$request_status" "requested_at=$requested_at"
}
