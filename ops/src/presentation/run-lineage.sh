#!/usr/bin/env bash
# presentation: run-lineage.sh。
# 仕様: docs/specs/latest/実行復旧業務/background 側リランフロー/リラン結果を parent_run_id で追跡する/tier-ops.md「コマンド契約」、
#       _cross-cutting/api/cli-command-contract.yaml commands の run-lineage.sh
# 終了コード: 0 出力した / 2 入力・設定エラー / 3 run が無い・管理 DB が無い / 6 管理 DB の失敗・循環
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

LINEAGE_SCRIPT_NAME="run-lineage.sh"
LINEAGE_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$RELAY_GATE_HOME/var}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"

# shellcheck source=../domain/visible_text.sh
source "$LINEAGE_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$LINEAGE_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../repository/env_file.sh
source "$LINEAGE_SRC_DIR/repository/env_file.sh"
# shellcheck source=../gateway/execution_log.sh
source "$LINEAGE_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$LINEAGE_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../repository/history_repo.sh
source "$LINEAGE_SRC_DIR/repository/history_repo.sh"
# shellcheck source=../usecase/command_config.sh
source "$LINEAGE_SRC_DIR/usecase/command_config.sh"
# shellcheck source=../usecase/confirm_stop.sh
source "$LINEAGE_SRC_DIR/usecase/confirm_stop.sh"
# shellcheck source=../usecase/show_history.sh
source "$LINEAGE_SRC_DIR/usecase/show_history.sh"

run_lineage_usage() {
  cat <<USAGE
usage: $LINEAGE_SCRIPT_NAME --run-id <id> [--limit N] [--verbose] [--help]

Prints the original run and all of its reruns as TSV, the latest rerun first.

options:
  --run-id <id>  any run_id of the lineage
  --limit N      maximum number of rows (default 100)
  --verbose      print the artifact directory of each run to stderr
  --help         print this usage and exit 0

exit codes:
  0  printed
  2  invalid arguments or configuration
  3  run not found, or no management db
  6  management db failure, or a cycle in the lineage
USAGE
}

# 引数: 文言 値の名前 値
run_lineage_reject() {
  visible_text "$3"
  command_reject "error: $1 $2=$VISIBLE_TEXT" || exit 2
}

run_lineage_main() {
  local run_id="" limit=100
  if ! execution_log_open "$LINEAGE_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    visible_text "$RELAY_GATE_LOG_DIR"
    printf 'warn: log dir is not writable path: %s\n' "$VISIBLE_TEXT" >&2
  fi
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        run_lineage_usage
        return 0
        ;;
      --verbose) SHOW_HISTORY_VERBOSE=true ;;
      --run-id | --limit)
        if [ $# -lt 2 ]; then
          run_lineage_reject "option required" option "$1"
        fi
        case "$1" in
          --run-id) run_id="$2" ;;
          --limit) limit="$2" ;;
        esac
        shift
        ;;
      -*) run_lineage_reject "unknown option" option "$1" ;;
      *) run_lineage_reject "unexpected argument" value "$1" ;;
    esac
    shift
  done
  if [ -z "$run_id" ]; then
    run_lineage_reject "option required" option --run-id
  elif [[ ! "$run_id" =~ ^[0-9]{8}T[0-9]{6}-[A-Za-z0-9_-]+-[0-9a-f]{8}$ ]]; then
    run_lineage_reject "invalid value option=--run-id" value "$run_id"
  fi
  if [[ ! "$limit" =~ ^[1-9][0-9]{0,8}$ ]]; then
    run_lineage_reject "invalid value option=--limit" value "$limit"
  fi
  if ! relay_gate_clock_injection_is_valid; then
    run_lineage_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  show_history_lineage "$RELAY_GATE_CONFIG_DIR" "$RELAY_GATE_ARTIFACT_ROOT" "$run_id" "$limit"
}

run_lineage_main "$@"
