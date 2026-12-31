#!/usr/bin/env bash
# usecase: 見回りの判定を監視記録に残す(RecordMonitorCommand)。
# 仕様: docs/specs/latest/実行監視業務/background 実行監視フロー/監視記録を保存する/tier-ops.md「記録規則」「出力契約」
# 知らせ終わってから、まとめて保存する(管理 DB の遅れで、知らせるのを遅らせない)。保存できなくても、見回りの終了コードは変えない。
# 依存: domain(relay_gate_clock / hang_judgement)、repository(monitor_record)、gateway(execution_log / rdb_client)、usecase(command_config)

RECORD_MONITOR_DB_LIMIT_SEC=30
# 1 回の SQL で渡す行の数(引数の長さの上限より十分に小さくする)
RECORD_MONITOR_CHUNK=200

# 1 件ずつの値(同じ添字)。_TARGETS は `<run_id> <role> <job_id> <target_type>`
RECORD_MONITOR_TARGETS=()
RECORD_MONITOR_LINES=()

# 引数: epoch(空可)。結果は RELAY_GATE_CLOCK_TEXT(空なら `-`)
record_monitor_datetime() {
  RELAY_GATE_CLOCK_TEXT="-"
  if [ -n "$1" ]; then
    relay_gate_clock_format_datetime "$1"
  fi
}

# 1 件の記録を組み立てて実行ログに残し、保存する行に加える
# 引数: run_id role job_id target_type judgement started_epoch limit_minutes now_epoch
#       alerted(この回に知らせたか。true|false) status(この回に知らせた状態、または印の状態。無ければ空)
#       mark_status(見回る前の印の状態。無ければ空) mark_epoch(見回る前の印の日時。無ければ空) logged(true|false)
record_monitor_add() {
  local status suspected="" alerted="" at_alert="-" started_at suspected_at alerted_at judged_at elapsed
  hang_judgement_elapsed "$8" "$6"
  elapsed="$HANG_ELAPSED_MINUTES"
  case "$5" in
    NOT_TARGET) status=NOT_MONITORED ;;
    COMPLETED) status=COMPLETED ;;
    *) status="${10:-MONITORING}" ;;
  esac
  # 前に知らせた日時は印の日時で分かる(前の回に保存できていなければ、ここで補う)
  if [[ "${11}" == *_NOTIFIED ]]; then
    alerted="${12}"
    if [ "${11}" = HANG_SUSPECTED_NOTIFIED ]; then
      suspected="${12}"
    fi
    hang_judgement_elapsed "${12}" "$6"
    at_alert="$HANG_ELAPSED_MINUTES"
  fi
  if [ "$9" = true ]; then
    alerted="$8"
    if [ "$status" = HANG_SUSPECTED_NOTIFIED ]; then
      suspected="$8"
    fi
    if [ "$at_alert" = "-" ]; then
      at_alert="$elapsed"
    fi
  fi
  record_monitor_datetime "$6"
  started_at="$RELAY_GATE_CLOCK_TEXT"
  record_monitor_datetime "$suspected"
  suspected_at="$RELAY_GATE_CLOCK_TEXT"
  record_monitor_datetime "$alerted"
  alerted_at="$RELAY_GATE_CLOCK_TEXT"
  record_monitor_datetime "$8"
  judged_at="$RELAY_GATE_CLOCK_TEXT"
  if [ "${13}" = true ]; then
    execution_log_write "$1" INFO "monitor record run_id=$1 role=$2 job_id=$3 target_type=$4 monitor_status=$status started_at=$started_at \
elapsed_minutes=$elapsed limit_minutes=$7 hang_suspected_at=$suspected_at alerted_at=$alerted_at elapsed_minutes_at_alert=$at_alert judged_at=$judged_at"
  fi
  RECORD_MONITOR_TARGETS+=("$1 $2")
  RECORD_MONITOR_LINES+=("$1	$2	$3	$4	$status	$started_at	$elapsed	$7	$suspected_at	$alerted_at	$at_alert	$judged_at")
}

# 保存する。まとめて保存できなければ 1 件ずつ保存し、保存できなかった対象ごとに warn を出す
# 引数: conn_ref
record_monitor_save() {
  local first index status target total="${#RECORD_MONITOR_LINES[@]}"
  rdb_client_begin_limit "$RECORD_MONITOR_DB_LIMIT_SEC"
  for ((first = 0; first < total; first += RECORD_MONITOR_CHUNK)); do
    status=0
    monitor_record_repo_save "$1" "${RECORD_MONITOR_LINES[@]:first:RECORD_MONITOR_CHUNK}" || status=$?
    if [ "$status" -eq 0 ]; then
      continue
    fi
    for ((index = first; index < total && index < first + RECORD_MONITOR_CHUNK; index++)); do
      if [ "$status" -eq "$RDB_CLIENT_STATUS_SQL_FAILED" ] && monitor_record_repo_save "$1" "${RECORD_MONITOR_LINES[index]}"; then
        continue
      fi
      target="${RECORD_MONITOR_TARGETS[index]}"
      command_report "${target% *}" "warn: monitor record save failed run_id=${target% *} role=${target#* }"
    done
  done
}
