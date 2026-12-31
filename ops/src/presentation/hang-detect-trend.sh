#!/usr/bin/env bash
# presentation: hang-detect-trend.sh。
# 仕様: docs/specs/latest/実行監視業務/background 実行監視フロー/hang_detect_limit_minutes をジョブごとに調整する/tier-ops.md「コマンド契約」、
#       _cross-cutting/api/cli-command-contract.yaml commands の hang-detect-trend.sh
# 終了コード: 0 出力した / 2 入力・設定エラー / 3 管理 DB が無い / 6 管理 DB の失敗
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

TREND_SCRIPT_NAME="hang-detect-trend.sh"
TREND_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"

# shellcheck source=../domain/visible_text.sh
source "$TREND_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$TREND_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../repository/env_file.sh
source "$TREND_SRC_DIR/repository/env_file.sh"
# shellcheck source=../gateway/execution_log.sh
source "$TREND_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$TREND_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../repository/history_repo.sh
source "$TREND_SRC_DIR/repository/history_repo.sh"
# shellcheck source=../usecase/command_config.sh
source "$TREND_SRC_DIR/usecase/command_config.sh"
# shellcheck source=../usecase/confirm_stop.sh
source "$TREND_SRC_DIR/usecase/confirm_stop.sh"
# shellcheck source=../usecase/show_history.sh
source "$TREND_SRC_DIR/usecase/show_history.sh"

hang_detect_trend_usage() {
  cat <<USAGE
usage: $TREND_SCRIPT_NAME [--job-id <id>] [--role blue|green|rapid-crosscheck] [--since <datetime>] [--limit N] [--all] [--verbose] [--help]

Prints how long the alerted runs took, per job and role, as TSV. Use it to tune hang_detect_limit_minutes.

options:
  --job-id <id>       only this job
  --role <role>       only this role
  --since <datetime>  start of the period in local time, such as 2026-06-01T00:00:00 (default: 3 months ago)
  --limit N           maximum number of rows (default 100)
  --all               also print jobs without a hang alert
  --verbose           print info lines to stderr
  --help              print this usage and exit 0

exit codes:
  0  printed
  2  invalid arguments or configuration
  3  no management db
  6  management db failure
USAGE
}

# 引数: 文言 値の名前 値
hang_detect_trend_reject() {
  visible_text "$3"
  command_reject "error: $1 $2=$VISIBLE_TEXT" || exit 2
}

hang_detect_trend_main() {
  local job_id="" role="" since="" all=false limit=100
  if ! execution_log_open "$TREND_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    visible_text "$RELAY_GATE_LOG_DIR"
    printf 'warn: log dir is not writable path: %s\n' "$VISIBLE_TEXT" >&2
  fi
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        hang_detect_trend_usage
        return 0
        ;;
      --verbose) SHOW_HISTORY_VERBOSE=true ;;
      --all) all=true ;;
      --job-id | --role | --since | --limit)
        if [ $# -lt 2 ]; then
          hang_detect_trend_reject "option required" option "$1"
        fi
        if [ -z "$2" ]; then
          hang_detect_trend_reject "invalid value option=$1" value ""
        fi
        case "$1" in
          --job-id) job_id="$2" ;;
          --role) role="$2" ;;
          --since) since="$2" ;;
          --limit) limit="$2" ;;
        esac
        shift
        ;;
      -*) hang_detect_trend_reject "unknown option" option "$1" ;;
      *) hang_detect_trend_reject "unexpected argument" value "$1" ;;
    esac
    shift
  done
  if [[ ! "$job_id" =~ ^[A-Za-z0-9_-]*$ ]]; then
    hang_detect_trend_reject "invalid value option=--job-id" value "$job_id"
  fi
  case "$role" in
    "" | blue | green | rapid-crosscheck) ;;
    *) hang_detect_trend_reject "invalid value option=--role" value "$role" ;;
  esac
  if [ -n "$since" ] && ! relay_gate_clock_parse_utc "${since}Z"; then
    hang_detect_trend_reject "invalid value option=--since" value "$since"
  fi
  if [[ ! "$limit" =~ ^[1-9][0-9]{0,8}$ ]]; then
    hang_detect_trend_reject "invalid value option=--limit" value "$limit"
  fi
  if ! relay_gate_clock_injection_is_valid; then
    hang_detect_trend_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  show_history_trend "$RELAY_GATE_CONFIG_DIR" "$since" "$job_id" "$role" "$all" "$limit"
}

hang_detect_trend_main "$@"
