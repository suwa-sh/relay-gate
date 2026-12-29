#!/usr/bin/env bash
# presentation: list-anomalies.sh [--all] [--limit N] [--help]。
# 仕様: docs/specs/latest/実行監視業務/background 実行監視フロー/片付いていない異常を一覧で見る/tier-ops.md、
#       _cross-cutting/api/cli-command-contract.yaml commands[list-anomalies.sh]
# 終了コード: 0 一覧を出した / 2 入力エラー / 6 成果物の置き場を読めない・通知済みの印の不正
# 読み取りだけを行う。管理 DB に接続せず、実行ログも残さない。
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

LIST_ANOMALIES_SCRIPT_NAME="list-anomalies.sh"
LIST_ANOMALIES_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$RELAY_GATE_HOME/var}"

# shellcheck source=../domain/visible_text.sh
source "$LIST_ANOMALIES_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$LIST_ANOMALIES_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/execution_spec_reader.sh
source "$LIST_ANOMALIES_SRC_DIR/domain/execution_spec_reader.sh"
# shellcheck source=../domain/anomaly.sh
source "$LIST_ANOMALIES_SRC_DIR/domain/anomaly.sh"
# shellcheck source=../domain/remote_status.sh
source "$LIST_ANOMALIES_SRC_DIR/domain/remote_status.sh"
# shellcheck source=../repository/notified_mark_repo.sh
source "$LIST_ANOMALIES_SRC_DIR/repository/notified_mark_repo.sh"
# shellcheck source=../repository/slot_artifact_repo.sh
source "$LIST_ANOMALIES_SRC_DIR/repository/slot_artifact_repo.sh"
# shellcheck source=../gateway/implementation_process.sh
source "$LIST_ANOMALIES_SRC_DIR/gateway/implementation_process.sh"
# shellcheck source=../gateway/local_process.sh
source "$LIST_ANOMALIES_SRC_DIR/gateway/local_process.sh"
# shellcheck source=../gateway/ssh_probe.sh
source "$LIST_ANOMALIES_SRC_DIR/gateway/ssh_probe.sh"
# shellcheck source=../usecase/list_anomalies.sh
source "$LIST_ANOMALIES_SRC_DIR/usecase/list_anomalies.sh"

list_anomalies_usage() {
  cat <<USAGE
usage: $LIST_ANOMALIES_SCRIPT_NAME [--all] [--limit N] [--help]

options:
  --all        also list anomalies that are already settled
  --limit N    maximum number of anomalies to print (default: no limit)
  --help       print this usage and exit 0

exit codes:
  0  listed (even when there is no anomaly)
  2  invalid arguments
  6  artifact root is not readable / a notified mark is invalid (the rest is still listed)
USAGE
}

# 入力エラーを 1 行出して終わる
# 引数: 文言 値の名前 値
list_anomalies_reject() {
  visible_text "$3"
  printf 'error: %s %s=%s\n' "$1" "$2" "$VISIBLE_TEXT" >&2
  exit 2
}

list_anomalies_main() {
  local all=false limit=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        list_anomalies_usage
        return 0
        ;;
      --all)
        all=true
        shift
        ;;
      --limit)
        if [ $# -lt 2 ] || [[ "$2" == --* ]]; then
          list_anomalies_reject "option required" option "$1"
        fi
        if [[ ! "$2" =~ ^[1-9][0-9]{0,8}$ ]]; then
          list_anomalies_reject "invalid value option=--limit" value "$2"
        fi
        limit="$2"
        shift 2
        ;;
      -*) list_anomalies_reject "unknown option" option "$1" ;;
      *) list_anomalies_reject "unexpected argument" value "$1" ;;
    esac
  done
  if ! relay_gate_clock_injection_is_valid; then
    list_anomalies_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  list_anomalies_query "$RELAY_GATE_ARTIFACT_ROOT" "$all" "$limit"
}

list_anomalies_main "$@"
