#!/usr/bin/env bash
# usecase: slot の中止(abort-blue.sh / abort-green.sh)。処理を止めて停止を確かめてから、成果物と管理 DB に記録する。
# 仕様: docs/specs/latest/実行復旧業務/実行中止フロー/現在状態を確認して停止確認に応答する/tier-ops.md / 同 実行を ABORTED へ遷移させる/tier-ops.md
# 状態の正本は成果物。管理 DB を読めない・書けないことを理由に、停止をやめない。
# 依存: domain(abort_decision / execution_spec_reader / relay_gate_clock / slot_execution / visible_text)、
#       repository(abort_repo / slot_artifact_repo)、gateway(execution_log / rdb_client)、usecase(command_config / confirm_stop / stop_execution)

ABORT_SLOT_RUN_DIR=""
ABORT_SLOT_JOB_ID=""
ABORT_SLOT_FOREGROUND=""
declare -gA ABORT_SLOT_MODES=()

# execution-spec.json から、job_id と slot ごとの mode を読む
# 引数: artifact_root run_id role
# 戻り値: 0 / 3 … run が無い / 6 … 読めない
abort_slot_read_spec() {
  local file="$1/facade/$2/execution-spec.json" role
  ABORT_SLOT_RUN_DIR="$1/facade/$2"
  if [ ! -e "$file" ]; then
    command_report "$2" "error: run not found run_id=$2 role=$3"
    return 3
  fi
  slot_artifact_repo_read_spec "$ABORT_SLOT_RUN_DIR"
  if [ "$SLOT_ARTIFACT_SPEC_READ" = false ]; then
    visible_text "$file"
    command_report "$2" "error: execution-spec is not readable run_id=$2 path: $VISIBLE_TEXT"
    return 6
  fi
  execution_spec_read_get job_id
  ABORT_SLOT_JOB_ID="$EXECUTION_SPEC_READ_VALUE"
  for role in blue green; do
    execution_spec_read_get slots "$role" mode
    ABORT_SLOT_MODES[$role]="${EXECUTION_SPEC_READ_VALUE:-off}"
    if [ "$EXECUTION_SPEC_READ_VALUE" = foreground ]; then
      ABORT_SLOT_FOREGROUND="$role"
    fi
  done
}

# 日時 1 行(UTC、Z 付き)のファイルを、ローカル時刻で ABORT_SLOT_TIME に載せる(無い・読めなければ `-`)
# 引数: file
ABORT_SLOT_TIME=""
abort_slot_read_time() {
  ABORT_SLOT_TIME="$ABORT_NONE"
  slot_artifact_repo_read_line "$1"
  if relay_gate_clock_parse_utc "$SLOT_ARTIFACT_LINE"; then
    relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
    ABORT_SLOT_TIME="$RELAY_GATE_CLOCK_TEXT"
  fi
}

# 今の状態を 8 行で出す
# 引数: run_id role status pid
abort_slot_print_state() {
  abort_slot_read_time "$ABORT_SLOT_RUN_DIR/$2/started-at.txt"
  visible_text "$ABORT_SLOT_RUN_DIR/$2"
  printf '%s\n' "run_id=$1" "job_id=$ABORT_SLOT_JOB_ID" "role=$2" "mode=${ABORT_SLOT_MODES[$2]}" "status=$3" "pid=$4" \
    "started_at=$ABORT_SLOT_TIME" "artifact_dir: $VISIBLE_TEXT"
  execution_log_write "$1" INFO "current state status=$3 mode=${ABORT_SLOT_MODES[$2]}"
}

# 引数: run_id role status
# 戻り値: 3
abort_slot_reject() {
  local reason=status
  if [ "${ABORT_SLOT_MODES[$2]}" = off ]; then
    reason=mode
  fi
  execution_log_write "$1" INFO "abort rejected reason=$reason mode=${ABORT_SLOT_MODES[$2]} status=$3"
  command_report "$1" "error: run is not abortable run_id=$1 role=$2 mode=${ABORT_SLOT_MODES[$2]} status=$3"
  return 3
}

# 中止を管理 DB に記録する(使わない設置では何もしない)
# 引数: run_id role verbose(true|false)
# 戻り値: 0 / 6 … 記録できない(成果物の中止は成り立っている)
abort_slot_save() {
  abort_slot_read_time "$ABORT_SLOT_RUN_DIR/$2/aborted.txt"
  if [ -z "$CONFIRM_STOP_CONN_REF" ]; then
    confirm_stop_log_changed "$1" "$2" RUNNING
    return 0
  fi
  rdb_client_begin_limit "$CONFIRM_STOP_DB_LIMIT_SEC"
  if [ "$ABORT_SLOT_TIME" = "$ABORT_NONE" ] || ! abort_repo_abort_slot "$CONFIRM_STOP_CONN_REF" "$1" "$2" "$ABORT_SLOT_TIME"; then
    command_report "$1" "error: management db update failed run_id=$1 role=$2 conn_ref=$CONFIRM_STOP_SHOWN_CONN_REF"
    command_report "$1" "hint: rerun abort-$2.sh --run-id $1 to reapply"
    return 6
  fi
  if [ "$ABORT_REPO_SLOT_CHANGED" = true ]; then
    confirm_stop_log_changed "$1" "$2" RUNNING
  else
    execution_log_write "$1" WARN "management db not updated run_id=$1 role=$2"
  fi
  if [ "$ABORT_REPO_REQUEST_CHANGED" = true ]; then
    execution_log_write "$1" INFO \
      "rapid request aborted run_id=$1 from=REQUESTED to=ABORTED operator=$CONFIRM_STOP_OPERATOR answer=$CONFIRM_STOP_ANSWER"
    if [ "$3" = true ]; then
      printf 'info: rapid request aborted run_id=%s\n' "$1" >&2
    fi
  fi
}

# 動いている slot を止めて、中止を記録する。本番の slot なら、同じ run の検証の slot も止める
# 引数: run_id role verbose(true|false) killed(true … 運用者が、処理を強制終了してあると答えた)
# 戻り値: コマンドの終了コード
abort_slot_stop() {
  local run_id="$1" role="$2" other="" status=0 result=0 is_foreground=false
  stop_execution_read_status "$ABORT_SLOT_RUN_DIR/$role"
  if [ "$SLOT_EXECUTION_STATUS" != RUNNING ]; then
    result=1
  else
    if [ "${ABORT_SLOT_MODES[$role]}" = foreground ]; then
      is_foreground=true
      other=blue
      [ "$role" = green ] || other=green
      stop_execution_read_status "$ABORT_SLOT_RUN_DIR/$other"
      if [ "$SLOT_EXECUTION_STATUS" = "" ]; then
        # まだ始まっていなければ、始めさせない(検証の受け持ちが stop-requested.txt を見る)
        run_state_repo_request_stop "$ABORT_SLOT_RUN_DIR" "$other"
        other=""
      elif [ "$SLOT_EXECUTION_STATUS" != RUNNING ]; then
        other=""
      fi
    fi
    if [ "$3" = true ]; then
      printf 'info: stop requested run_id=%s role=%s\n' "$run_id" "$role" >&2
    fi
    stop_execution_request "$ABORT_SLOT_RUN_DIR" "$run_id" "$ABORT_SLOT_FOREGROUND" "$role" ${other:+"$other"}
    stop_execution_settle "$ABORT_SLOT_RUN_DIR" "$run_id" "$role" "$is_foreground" "$4" || result=$?
  fi
  case "$result" in
    0)
      execution_log_write "$run_id" INFO "aborted.txt published run_id=$run_id role=$role"
      abort_slot_save "$run_id" "$role" "$3" || status=6
      if [ "$status" -eq 0 ]; then
        confirm_stop_print_aborted "$ABORT_SLOT_TIME"
      fi
      ;;
    1)
      execution_log_write "$run_id" WARN "abort conflict status=$SLOT_EXECUTION_STATUS"
      command_report "$run_id" "error: run is not abortable (state changed concurrently) run_id=$run_id role=$role"
      status=3
      ;;
    2)
      command_report "$run_id" "error: stop not confirmed run_id=$run_id role=$role"
      status=6
      ;;
    *)
      visible_text "$ABORT_SLOT_RUN_DIR/$role/aborted.txt"
      command_report "$run_id" "error: aborted.txt is not saved run_id=$run_id role=$role path: $VISIBLE_TEXT"
      status=6
      ;;
  esac
  [ -n "$other" ] || return "$status"
  result=0
  stop_execution_settle "$ABORT_SLOT_RUN_DIR" "$run_id" "$other" false false || result=$?
  case "$result" in
    0)
      execution_log_write "$run_id" INFO "aborted.txt published run_id=$run_id role=$other"
      abort_slot_save "$run_id" "$other" "$3" || status=6
      ;;
    1) ;;
    *)
      command_report "$run_id" "error: stop not confirmed run_id=$run_id role=$other"
      status=6
      ;;
  esac
  return "$status"
}

# 成果物では中止済みの slot: 管理 DB だけが取り残されていれば、管理 DB だけを合わせる
# 引数: run_id role yes verbose
# 戻り値: コマンドの終了コード
abort_slot_reapply() {
  if [ -z "$CONFIRM_STOP_CONN_REF" ] \
    || { [ "$ABORT_REPO_SLOT_STATUS" != RUNNING ] && [ "$ABORT_REPO_RUN_STATUS" != STARTED ] && [ "$ABORT_REPO_RUN_STATUS" != RUNNING ]; }; then
    abort_slot_reject "$1" "$2" ABORTED
    return
  fi
  abort_decision_prompt "$2" ""
  confirm_stop_ask "$1" "$2" "$ABORT_PROMPT" ABORTED "$3" || return
  abort_slot_save "$1" "$2" "$4" || return
  command_report "$1" "warn: aborted.txt already published; management db updated"
  confirm_stop_print_aborted "$ABORT_SLOT_TIME"
}

# AbortSlotCommand
# 引数: config_dir artifact_root role(blue|green) run_id yes(true|false) verbose(true|false)
# 戻り値: コマンドの終了コード
abort_slot() {
  local role="$3" run_id="$4" status outcome killed=false db_status=0
  confirm_stop_begin "$run_id" "$role"
  confirm_stop_load_rapid_config "$1" || return 2
  stop_execution_load_config "$1"
  abort_slot_read_spec "$2" "$run_id" "$role" || return
  status="$ABORT_NONE"
  outcome=""
  if [ "${ABORT_SLOT_MODES[$role]}" != off ]; then
    stop_execution_read_status "$ABORT_SLOT_RUN_DIR/$role"
    status="${SLOT_EXECUTION_STATUS:-$ABORT_NONE}"
    outcome="$SLOT_ARTIFACT_OUTCOME"
  fi
  if [ -n "$CONFIRM_STOP_CONN_REF" ]; then
    rdb_client_begin_limit "$CONFIRM_STOP_DB_LIMIT_SEC"
    abort_repo_read_slot "$CONFIRM_STOP_CONN_REF" "$run_id" "$role" || db_status=$?
    if [ "$db_status" -ne 0 ]; then
      # 停止には要らない(番号の表示だけに使う)
      execution_log_write "$run_id" WARN "management db is not readable run_id=$run_id role=$role conn_ref=$CONFIRM_STOP_SHOWN_CONN_REF"
    fi
  fi
  abort_slot_print_state "$run_id" "$role" "$status" "${ABORT_REPO_PID:-$ABORT_NONE}"
  if [ "$status" = ABORTED ]; then
    if [ "$db_status" -ne 0 ]; then
      command_report "$run_id" "error: management db connection failed run_id=$run_id role=$role conn_ref=$CONFIRM_STOP_SHOWN_CONN_REF"
      return 6
    fi
    abort_slot_reapply "$run_id" "$role" "$5" "$6"
    return
  fi
  if ! abort_decision_slot_is_abortable "${ABORT_SLOT_MODES[$role]}" "$status"; then
    abort_slot_reject "$run_id" "$role" "$status"
    return
  fi
  abort_decision_prompt "$role" "$outcome"
  confirm_stop_ask "$run_id" "$role" "$ABORT_PROMPT" "$status" "$5" || return
  if [ "$outcome" = "$SLOT_EXECUTION_OUTCOME_STOP_UNCONFIRMED" ]; then
    killed=true
  fi
  abort_slot_stop "$run_id" "$role" "$6" "$killed"
}
