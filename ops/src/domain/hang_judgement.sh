#!/usr/bin/env bash
# domain: 見回りの判定(経過時間、background の判定表、再通知しない規則、run_id の日時)。
# 仕様: docs/specs/latest/実行監視業務/background 実行監視フロー/background 実行の経過時間と終了状態を判定する/tier-ops.md「判定表」/
#       ハング疑い・実行エラー・比較異常を通知する/tier-ops.md「再通知しない規則」/ cli-command-contract.yaml shared_rules.hang_alert・state_codes
# この層は I/O を持たない。結果はグローバル変数で返す(サブシェルを使わない)。
# 依存: domain/relay_gate_clock.sh
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 経過分(1 分未満は切り捨て。時計のずれで始まりが先になったときは 0)。結果は HANG_ELAPSED_MINUTES
# 引数: now_epoch started_epoch
HANG_ELAPSED_MINUTES=0
hang_judgement_elapsed() {
  HANG_ELAPSED_MINUTES=$((($1 - $2) / 60))
  if [ "$1" -lt "$2" ]; then
    HANG_ELAPSED_MINUTES=0
  fi
}

# run_id の先頭の日時(ローカル時刻)を epoch 秒にする。結果は HANG_RUN_ID_EPOCH
# 引数: run_id
# 戻り値: 0 … 変換した / 1 … 暦に無い日時
HANG_RUN_ID_EPOCH=""
hang_judgement_run_id_epoch() {
  local id="$1" offset utc
  relay_gate_clock_parse_utc "${id:0:4}-${id:4:2}-${id:6:2}T${id:9:2}:${id:11:2}:${id:13:2}Z" || return 1
  utc="$RELAY_GATE_CLOCK_EPOCH"
  HANG_RUN_ID_EPOCH="$utc"
  # その日時の UTC との差を引く(差は、求めた時刻でもう一度確かめる)
  for _ in 1 2; do
    printf -v offset '%(%z)T' "$HANG_RUN_ID_EPOCH"
    HANG_RUN_ID_EPOCH=$((utc - (${offset:0:1}1) * (10#${offset:1:2} * 3600 + 10#${offset:3:2} * 60)))
  done
}

# background の slot 実行の判定。結果は HANG_JUDGEMENT(state_codes.hang_judgement)
# 引数: exit_code(exitcode.txt の 1 行目。ファイルが無ければ none) outcome(空可) aborted(true|false) elapsed_minutes limit_minutes
HANG_JUDGEMENT=""
hang_judgement_background() {
  if [ -n "$2" ]; then
    # 結果不明・停止未確認。exitcode.txt は relay-gate が付けた 6
    HANG_JUDGEMENT=EXEC_ERROR
    if [ "$3" = true ]; then
      HANG_JUDGEMENT=COMPLETED
    fi
  elif [ "$1" != none ]; then
    HANG_JUDGEMENT=EXEC_ERROR
    if [[ "$1" =~ ^0+$ ]]; then
      HANG_JUDGEMENT=COMPLETED
    fi
  elif [ "$3" = true ]; then
    HANG_JUDGEMENT=COMPLETED
  elif [ "$4" -gt "$5" ]; then
    HANG_JUDGEMENT=HANG_SUSPECTED
  else
    HANG_JUDGEMENT=MONITORING
  fi
}

# 判定に対応する通知済み状態と異常の種類。知らせない判定では HANG_STATUS が空
# 引数: judgement
HANG_STATUS=""
HANG_KIND=""
hang_judgement_status() {
  HANG_STATUS=""
  HANG_KIND=""
  case "$1" in
    HANG_SUSPECTED)
      HANG_STATUS=HANG_SUSPECTED_NOTIFIED
      HANG_KIND=hang-suspected
      ;;
    EXEC_ERROR)
      HANG_STATUS=EXEC_ERROR_NOTIFIED
      HANG_KIND=background-exec-error
      ;;
  esac
}

# 新たに知らせるか(知らせる状態で、いまの状態と違い、いまの状態が終端でない)
# 引数: 判定の状態(空可) いまの状態(印が無い・不正なら MONITORING)
hang_judgement_should_alert() {
  [ -n "$1" ] && [ "$1" != "$2" ] || return 1
  case "$2" in
    EXEC_ERROR_NOTIFIED | COMPARE_ERROR_NOTIFIED | COMPLETED | NOT_MONITORED) return 1 ;;
  esac
}
