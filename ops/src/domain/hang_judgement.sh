#!/usr/bin/env bash
# domain: 見回りの判定(経過時間、background の判定表、再通知しない規則)。
# 仕様: docs/specs/latest/実行監視業務/background 実行監視フロー/background 実行の経過時間と終了状態を判定する/tier-ops.md「判定表」/
#       ハング疑い・実行エラー・比較異常を通知する/tier-ops.md「再通知しない規則」/ cli-command-contract.yaml shared_rules.hang_alert・state_codes
# この層は I/O を持たない。結果はグローバル変数で返す(サブシェルを使わない)。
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

# 速報比較の依頼の判定。結果は HANG_JUDGEMENT
# 引数: status(依頼の状態) elapsed_minutes limit_minutes
hang_judgement_request() {
  case "$1" in
    FAILED) HANG_JUDGEMENT=COMPARE_ERROR ;;
    SUCCEEDED | ABORTED) HANG_JUDGEMENT=COMPLETED ;;
    *)
      HANG_JUDGEMENT=MONITORING
      if [ "$1" = RUNNING ] && [ "$2" -gt "$3" ]; then
        HANG_JUDGEMENT=HANG_SUSPECTED
      fi
      ;;
  esac
}

# 監視記録の状態が終端か(終わった対象は、もう判定しない)
# 引数: monitor_status(空可)
hang_judgement_is_terminal() {
  case "$1" in
    EXEC_ERROR_NOTIFIED | COMPARE_ERROR_NOTIFIED | COMPLETED | NOT_MONITORED) return 0 ;;
  esac
  return 1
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
    COMPARE_ERROR)
      HANG_STATUS=COMPARE_ERROR_NOTIFIED
      HANG_KIND=rapid-crosscheck-error
      ;;
  esac
}

# 新たに知らせるか(知らせる状態で、いまの状態と違い、いまの状態が終端でない)
# 引数: 判定の状態(空可) いまの状態(印が無い・不正なら MONITORING)
hang_judgement_should_alert() {
  [ -n "$1" ] && [ "$1" != "$2" ] && ! hang_judgement_is_terminal "$2"
}
