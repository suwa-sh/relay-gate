#!/usr/bin/env bash
# presentation: abort-blue.sh / abort-green.sh / abort-rapid-crosscheck.sh / abort-final-crosscheck.sh(4 つに共通)。
# 引数: role(エントリポイントが渡す) コマンドの引数...
# 仕様: docs/specs/latest/実行復旧業務/実行中止フロー/現在状態を確認して停止確認に応答する/tier-ops.md「コマンド契約」、
#       _cross-cutting/api/cli-command-contract.yaml commands の 4 つの abort-*.sh
# 終了コード: 0 中止した / 2 入力・設定エラー / 3 対象が無い・中止できない・応答が yes 以外 / 6 停止未確認・読み書きの失敗
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

ABORT_ROLE="$1"
shift
ABORT_SCRIPT_NAME="abort-$ABORT_ROLE.sh"
ABORT_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$RELAY_GATE_HOME/var}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"

# shellcheck source=../domain/visible_text.sh
source "$ABORT_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$ABORT_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/slot_execution.sh
source "$ABORT_SRC_DIR/domain/slot_execution.sh"
# shellcheck source=../domain/remote_record.sh
source "$ABORT_SRC_DIR/domain/remote_record.sh"
# shellcheck source=../domain/execution_spec_reader.sh
source "$ABORT_SRC_DIR/domain/execution_spec_reader.sh"
# shellcheck source=../domain/abort_decision.sh
source "$ABORT_SRC_DIR/domain/abort_decision.sh"
# shellcheck source=../repository/env_file.sh
source "$ABORT_SRC_DIR/repository/env_file.sh"
# shellcheck source=../gateway/execution_log.sh
source "$ABORT_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$ABORT_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../gateway/filesystem_adapter.sh
source "$ABORT_SRC_DIR/gateway/filesystem_adapter.sh"
# shellcheck source=../gateway/pause.sh
source "$ABORT_SRC_DIR/gateway/pause.sh"
# shellcheck source=../gateway/implementation_process.sh
source "$ABORT_SRC_DIR/gateway/implementation_process.sh"
# shellcheck source=../gateway/local_process.sh
source "$ABORT_SRC_DIR/gateway/local_process.sh"
# shellcheck source=../gateway/ssh_adapter.sh
source "$ABORT_SRC_DIR/gateway/ssh_adapter.sh"
# shellcheck source=../repository/run_state_repo.sh
source "$ABORT_SRC_DIR/repository/run_state_repo.sh"
# shellcheck source=../repository/slot_artifact_repo.sh
source "$ABORT_SRC_DIR/repository/slot_artifact_repo.sh"
# shellcheck source=../repository/abort_repo.sh
source "$ABORT_SRC_DIR/repository/abort_repo.sh"
# shellcheck source=../usecase/command_config.sh
source "$ABORT_SRC_DIR/usecase/command_config.sh"
# shellcheck source=../usecase/confirm_stop.sh
source "$ABORT_SRC_DIR/usecase/confirm_stop.sh"
# shellcheck source=../usecase/stop_execution.sh
source "$ABORT_SRC_DIR/usecase/stop_execution.sh"
# shellcheck source=../usecase/abort_slot.sh
source "$ABORT_SRC_DIR/usecase/abort_slot.sh"
# shellcheck source=../usecase/abort_request.sh
source "$ABORT_SRC_DIR/usecase/abort_request.sh"

abort_usage() {
  local target="Stops the $ABORT_ROLE slot of a run, confirms that it stopped and records the run as ABORTED."
  if [ "$ABORT_ROLE" = rapid-crosscheck ] || [ "$ABORT_ROLE" = final-crosscheck ]; then
    target="Records a comparison request as ABORTED. It does not stop the compare tool; stop it before answering yes."
  fi
  cat <<USAGE
usage: $ABORT_SCRIPT_NAME --run-id <id> [--yes] [--verbose] [--help]

$target

options:
  --run-id <id>   run_id (final_crosscheck_id for abort-final-crosscheck.sh)
  --yes           do not ask for confirmation
  --verbose       print info lines to stderr
  --help          print this usage and exit 0

exit codes:
  0  aborted
  2  invalid arguments or configuration
  3  not found, not abortable, or not confirmed with yes
  6  the stop is not confirmed, or a file or management db failure
USAGE
}

# 引数: 文言 値の名前 値
abort_reject() {
  visible_text "$3"
  command_reject "error: $1 $2=$VISIBLE_TEXT" || exit 2
}

abort_main() {
  local run_id="" yes=false verbose=false middle='.+'
  if ! execution_log_open "$ABORT_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    visible_text "$RELAY_GATE_LOG_DIR"
    printf 'warn: log dir is not writable path: %s\n' "$VISIBLE_TEXT" >&2
  fi
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        abort_usage
        return 0
        ;;
      --yes) yes=true ;;
      --verbose) verbose=true ;;
      --run-id)
        if [ $# -lt 2 ]; then
          abort_reject "option required" option "$1"
        fi
        run_id="$2"
        shift
        ;;
      -*) abort_reject "unknown option" option "$1" ;;
      *) abort_reject "unexpected argument" value "$1" ;;
    esac
    shift
  done
  if [ -z "$run_id" ]; then
    abort_reject "option required" option --run-id
  fi
  if [ "$ABORT_ROLE" = final-crosscheck ]; then
    middle=final
  fi
  if [[ ! "$run_id" =~ ^[0-9]{8}T[0-9]{6}-[A-Za-z0-9_-]+-[0-9a-f]{8}$ ]] || [[ ! "${run_id:16:${#run_id}-25}" =~ ^$middle$ ]]; then
    abort_reject "invalid value option=--run-id" value "$run_id"
  fi
  if ! relay_gate_clock_injection_is_valid; then
    abort_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  if [ "$yes" = false ] && [ ! -t 0 ]; then
    command_reject "error: interactive confirmation required (use --yes for non-interactive)" || return 2
  fi
  case "$ABORT_ROLE" in
    blue | green) abort_slot "$RELAY_GATE_CONFIG_DIR" "$RELAY_GATE_ARTIFACT_ROOT" "$ABORT_ROLE" "$run_id" "$yes" "$verbose" ;;
    *) abort_request "$RELAY_GATE_CONFIG_DIR" "$ABORT_ROLE" "$run_id" "$yes" ;;
  esac
}

abort_main "$@"
