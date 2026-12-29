#!/usr/bin/env bash
# domain: 片付いていない異常(通知済みの印の読み方、一覧から外れる条件、業務処理の状態、再実行の可否、次に行うこと)。
# 仕様: docs/specs/latest/実行監視業務/background 実行監視フロー/片付いていない異常を一覧で見る/spec.md「計算ルール一覧」/ tier-ops.md「UC ロジック」/
#       _cross-cutting/api/cli-command-contract.yaml shared_rules.hang_alert(foreground_kinds.list_removed / notified_mark)・commands[list-anomalies.sh]
# この層は I/O を持たない。結果はグローバル変数で返す(サブシェルを使わない)。
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

ANOMALY_NONE="-"
ANOMALY_UNKNOWN="unknown"
ANOMALY_RUNNING="running"
ANOMALY_STOPPED="stopped"

# 片付いたとみなすまでの秒数(知らせた日時・終了コードが分かった日時から数える。7 日は仮置き)
ANOMALY_KEEP_SEC=$((7 * 86400))
# やり直す操作が無い異常(verification-not-started / compare-missing)は 1 日
ANOMALY_KEEP_SHORT_SEC=86400

ANOMALY_RUN_ID_PATTERN='[0-9]{8}T[0-9]{6}-[A-Za-z0-9_-]+-[0-9a-f]{8}'

# ---- 通知済みの印 ----

# anomaly_parse_mark_name の結果。kind が空の印は、中身から種類を決める(<run_id>.<role> の印)
ANOMALY_MARK_KIND=""
ANOMALY_MARK_RUN_ID=""
ANOMALY_MARK_ROLE=""

# 印のファイル名を読む。role は、run の foreground の role を読まないと決まらない印では `foreground`
# 引数: file_name
# 戻り値: 0 … 印の名前 / 1 … 印でない(.tmp など)
anomaly_parse_mark_name() {
  local LC_ALL=C
  ANOMALY_MARK_KIND=""
  ANOMALY_MARK_RUN_ID="$ANOMALY_NONE"
  ANOMALY_MARK_ROLE="$ANOMALY_NONE"
  if [ "$1" = management-db ]; then
    ANOMALY_MARK_KIND="management-db-unavailable"
    return 0
  fi
  [[ "$1" =~ ^($ANOMALY_RUN_ID_PATTERN)\.(.+)$ ]] || return 1
  ANOMALY_MARK_RUN_ID="${BASH_REMATCH[1]}"
  case "${BASH_REMATCH[2]}" in
    blue | green | rapid-crosscheck) ANOMALY_MARK_ROLE="${BASH_REMATCH[2]}" ;;
    foreground.receiver-lost | foreground.run-vanished | foreground.result-unknown | foreground.stop-unconfirmed)
      ANOMALY_MARK_KIND="${BASH_REMATCH[2]#foreground.}"
      ANOMALY_MARK_ROLE="foreground"
      ;;
    blue.verification-not-started | green.verification-not-started)
      ANOMALY_MARK_KIND="verification-not-started"
      ANOMALY_MARK_ROLE="${BASH_REMATCH[2]%%.*}"
      ;;
    run.compare-missing) ANOMALY_MARK_KIND="compare-missing" ;;
    *) return 1 ;;
  esac
}

# anomaly_parse_mark_content の結果
ANOMALY_MARK_COMPLETED=false
ANOMALY_MARK_SETTLED_CODE=""

# 印の中身を読む(anomaly_parse_mark_name の後に呼ぶ)。<run_id>.<role> の印は、ここで種類が決まる
# 引数: content(ファイルの全体。改行を含む)
# 戻り値: 0 … 規定の値 / 1 … 不正
anomaly_parse_mark_content() {
  local LC_ALL=C
  ANOMALY_MARK_COMPLETED=false
  ANOMALY_MARK_SETTLED_CODE=""
  case "$ANOMALY_MARK_KIND" in
    "")
      case "$ANOMALY_MARK_ROLE:$1" in
        *:HANG_SUSPECTED_NOTIFIED$'\n') ANOMALY_MARK_KIND="hang-suspected" ;;
        *:COMPLETED$'\n')
          # ハング疑いを知らせたあとで、正常終了か中止で終わった
          ANOMALY_MARK_KIND="hang-suspected"
          ANOMALY_MARK_COMPLETED=true
          ;;
        rapid-crosscheck:EXEC_ERROR_NOTIFIED$'\n' | rapid-crosscheck:COMPARE_ERROR_NOTIFIED$'\n')
          ANOMALY_MARK_KIND="rapid-crosscheck-error"
          ;;
        *:EXEC_ERROR_NOTIFIED$'\n') ANOMALY_MARK_KIND="background-exec-error" ;;
        *) return 1 ;;
      esac
      ;;
    run-vanished | result-unknown | stop-unconfirmed)
      if [[ "$1" =~ ^SETTLED\ exit_code=([0-9]{1,3})$'\n'$ ]]; then
        ANOMALY_MARK_SETTLED_CODE="${BASH_REMATCH[1]}"
      else
        [ "$1" = NOTIFIED$'\n' ] || return 1
      fi
      ;;
    *) [ "$1" = NOTIFIED$'\n' ] || return 1 ;;
  esac
}

# run_id の中央の job_id(先頭 15 文字の時刻と末尾 8 文字の乱数を除く)。結果は ANOMALY_JOB_ID
# 引数: run_id(`-` 可)
ANOMALY_JOB_ID=""
anomaly_job_id() {
  ANOMALY_JOB_ID="$ANOMALY_NONE"
  if [ "$1" != "$ANOMALY_NONE" ]; then
    ANOMALY_JOB_ID="${1:16:${#1}-25}"
  fi
}

# ---- 種類ごとの扱い ----

# 本番に関わる異常か(level=error。それ以外は検証側の warning)
# 引数: kind
anomaly_is_production() {
  case "$1" in
    receiver-lost | run-vanished | result-unknown | stop-unconfirmed) return 0 ;;
    *) return 1 ;;
  esac
}

# 業務処理の起動に当たる異常か(当たらなければ process と exit_code は `-`)
# 引数: kind role
anomaly_has_implementation() {
  case "$1" in
    verification-not-started | compare-missing | management-db-unavailable) return 1 ;;
    *) [ "$2" != rapid-crosscheck ] ;;
  esac
}

# 片付いたか(既定の一覧から外れるか)。検証側の slot のリランが成功したかは、リラン(background-rerun.sh)を作る段で加える
# 引数: kind mark_age_sec completed(true|false) settled_code(空可) aborted(true|false)
anomaly_is_closed() {
  if [ "$3" = true ] || [ "$5" = true ]; then
    return 0
  fi
  case "$1" in
    receiver-lost) [ "$2" -ge "$ANOMALY_KEEP_SEC" ] ;;
    run-vanished | result-unknown | stop-unconfirmed) [ -n "$4" ] && [ "$2" -ge "$ANOMALY_KEEP_SEC" ] ;;
    verification-not-started | compare-missing) [ "$2" -ge "$ANOMALY_KEEP_SHORT_SEC" ] ;;
    *) return 1 ;;
  esac
}

# ---- 業務処理の状態 ----

# anomaly_judge_recorded の結果
ANOMALY_PROCESS=""
ANOMALY_EXIT_CODE=""

# 終わった記録だけで、業務処理の状態と終了コードを決める(プロセスを調べず、接続もしない)。
# exitcode.txt は、結果不明・停止未確認(outcome.txt)のときは relay-gate が付けた 6 なので使わない。
# 中止した実行は、止めたときの終了コード(143 など)が記録にあっても `-` とする
# 引数: exit_code(空可) outcome(空可) aborted(true|false) impl_exit_code(空可) settled_code(空可)
# 戻り値: 0 … 決まった / 1 … 記録だけでは決まらない
anomaly_judge_recorded() {
  ANOMALY_PROCESS="$ANOMALY_STOPPED"
  if [ -n "$1" ] && [ -z "$2" ]; then
    ANOMALY_EXIT_CODE="$1"
  elif [ "$3" = true ]; then
    ANOMALY_EXIT_CODE="$ANOMALY_NONE"
  elif [ -n "$4$5" ]; then
    ANOMALY_EXIT_CODE="${4:-$5}"
  else
    ANOMALY_PROCESS="$ANOMALY_UNKNOWN"
    ANOMALY_EXIT_CODE="$ANOMALY_UNKNOWN"
    return 1
  fi
}

# プロセスを調べた答えから、状態と終了コードを決める
# 引数: process(running|stopped|unknown) exit_code(記録の終了コード。空可)
anomaly_judge_probed() {
  ANOMALY_PROCESS="$1"
  ANOMALY_EXIT_CODE="${2:-$ANOMALY_UNKNOWN}"
  if [ "$1" = "$ANOMALY_RUNNING" ]; then
    ANOMALY_EXIT_CODE="$ANOMALY_NONE"
  elif [ -n "$2" ]; then
    ANOMALY_PROCESS="$ANOMALY_STOPPED"
  fi
}

# 業務ジョブを再実行してよいか。結果は ANOMALY_RERUN
# 引数: kind process
ANOMALY_RERUN=""
anomaly_rerun() {
  ANOMALY_RERUN="$ANOMALY_NONE"
  if anomaly_is_production "$1"; then
    ANOMALY_RERUN="check"
    if [ "$2" = "$ANOMALY_RUNNING" ]; then
      ANOMALY_RERUN="wait"
    fi
  fi
}

# 次に使うコマンドか確認先。結果は ANOMALY_NEXT
# 引数: kind role process unresolved(background が結果不明・停止未確認のままか) host(実装の実行先。分からなければ空)
#       artifact_dir(role の成果物) comparison_skipped(true|false)
ANOMALY_NEXT=""
anomaly_next() {
  ANOMALY_NEXT="$ANOMALY_NONE"
  case "$1" in
    result-unknown | run-vanished) ANOMALY_NEXT="${5:-$ANOMALY_NONE}" ;;
    stop-unconfirmed)
      if [ "$2" != "$ANOMALY_NONE" ]; then
        ANOMALY_NEXT="abort-$2.sh"
      fi
      ;;
    receiver-lost)
      ANOMALY_NEXT="$6"
      if [ "$3" = "$ANOMALY_RUNNING" ]; then
        ANOMALY_NEXT="wait"
      fi
      ;;
    hang-suspected) ANOMALY_NEXT="abort-$2.sh" ;;
    background-exec-error)
      ANOMALY_NEXT="background-rerun.sh"
      if [ "$4" = true ]; then
        ANOMALY_NEXT="abort-$2.sh"
      fi
      ;;
    rapid-crosscheck-error) ANOMALY_NEXT="background-rerun.sh" ;;
    verification-not-started) ANOMALY_NEXT="validate-config.sh" ;;
    compare-missing)
      if [ "$7" = false ]; then
        ANOMALY_NEXT="background-rerun.sh"
      fi
      ;;
    management-db-unavailable) ANOMALY_NEXT="management-db" ;;
  esac
}
