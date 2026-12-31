#!/usr/bin/env bash
# presentation: background-rerun.sh。
# 仕様: docs/specs/latest/実行復旧業務/background 側リランフロー/リラン対象を検証する/tier-ops.md「コマンド契約」、
#       _cross-cutting/api/cli-command-contract.yaml commands の background-rerun.sh
# 終了コード: 0 リランした / 2 入力・設定エラー / 3 リランできない / 6 起動の失敗・読み書きの失敗
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

RERUN_SCRIPT_NAME="background-rerun.sh"
RERUN_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$RELAY_GATE_HOME/var}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"

# shellcheck source=../domain/visible_text.sh
source "$RERUN_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$RERUN_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/slot_execution.sh
source "$RERUN_SRC_DIR/domain/slot_execution.sh"
# shellcheck source=../domain/remote_record.sh
source "$RERUN_SRC_DIR/domain/remote_record.sh"
# shellcheck source=../domain/execution_spec_reader.sh
source "$RERUN_SRC_DIR/domain/execution_spec_reader.sh"
# shellcheck source=../domain/rerun_decision.sh
source "$RERUN_SRC_DIR/domain/rerun_decision.sh"
# shellcheck source=../domain/restored_spec.sh
source "$RERUN_SRC_DIR/domain/restored_spec.sh"
# shellcheck source=../repository/env_file.sh
source "$RERUN_SRC_DIR/repository/env_file.sh"
# shellcheck source=../gateway/execution_log.sh
source "$RERUN_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$RERUN_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../gateway/filesystem_adapter.sh
source "$RERUN_SRC_DIR/gateway/filesystem_adapter.sh"
# shellcheck source=../gateway/pause.sh
source "$RERUN_SRC_DIR/gateway/pause.sh"
# shellcheck source=../gateway/implementation_process.sh
source "$RERUN_SRC_DIR/gateway/implementation_process.sh"
# shellcheck source=../gateway/local_process.sh
source "$RERUN_SRC_DIR/gateway/local_process.sh"
# shellcheck source=../gateway/ssh_adapter.sh
source "$RERUN_SRC_DIR/gateway/ssh_adapter.sh"
# shellcheck source=../gateway/runner_launcher.sh
source "$RERUN_SRC_DIR/gateway/runner_launcher.sh"
# shellcheck source=../repository/run_state_repo.sh
source "$RERUN_SRC_DIR/repository/run_state_repo.sh"
# shellcheck source=../repository/slot_artifact_repo.sh
source "$RERUN_SRC_DIR/repository/slot_artifact_repo.sh"
# shellcheck source=../repository/rerun_repo.sh
source "$RERUN_SRC_DIR/repository/rerun_repo.sh"
# shellcheck source=../usecase/command_config.sh
source "$RERUN_SRC_DIR/usecase/command_config.sh"
# shellcheck source=../usecase/confirm_stop.sh
source "$RERUN_SRC_DIR/usecase/confirm_stop.sh"
# shellcheck source=../usecase/stop_execution.sh
source "$RERUN_SRC_DIR/usecase/stop_execution.sh"
# shellcheck source=../usecase/rerun_config.sh
source "$RERUN_SRC_DIR/usecase/rerun_config.sh"
# shellcheck source=../usecase/rerun_slot.sh
source "$RERUN_SRC_DIR/usecase/rerun_slot.sh"
# shellcheck source=../usecase/rerun_request.sh
source "$RERUN_SRC_DIR/usecase/rerun_request.sh"

rerun_usage() {
  cat <<USAGE
usage: $RERUN_SCRIPT_NAME --source-run-id <id> --role blue|green|rapid-crosscheck [--verbose] [--help]

Reruns the background slot of a finished run with the settings of that run, under a new run_id.
With --role rapid-crosscheck, only a new comparison request is created; no job is executed.

options:
  --source-run-id <id>  run_id of the run to rerun
  --role <role>         blue, green or rapid-crosscheck
  --verbose             print info lines to stderr
  --help                print this usage and exit 0

exit codes:
  0  the runner started, or the request was created
  2  invalid arguments or configuration
  3  not found, or not rerunnable
  6  the runner did not start, or a file or management db failure
USAGE
}

# 引数: 文言 値の名前 値
rerun_reject() {
  visible_text "$3"
  command_reject "error: $1 $2=$VISIBLE_TEXT" || exit 2
}

rerun_main() {
  local source="" role=""
  rerun_config_read_launch "$RELAY_GATE_HOME/relay-gate.env"
  if ! execution_log_open "$RERUN_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    visible_text "$RELAY_GATE_LOG_DIR"
    printf 'warn: log dir is not writable path: %s\n' "$VISIBLE_TEXT" >&2
  fi
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        rerun_usage
        return 0
        ;;
      --verbose) RERUN_VERBOSE=true ;;
      --source-run-id | --role)
        if [ $# -lt 2 ]; then
          rerun_reject "option required" option "$1"
        fi
        if [ "$1" = --role ]; then
          role="$2"
        else
          source="$2"
        fi
        shift
        ;;
      -*) rerun_reject "unknown option" option "$1" ;;
      *) rerun_reject "unexpected argument" value "$1" ;;
    esac
    shift
  done
  if [ -z "$source" ]; then
    rerun_reject "option required" option --source-run-id
  elif [ -z "$role" ]; then
    rerun_reject "option required" option --role
  elif [[ ! "$source" =~ ^[0-9]{8}T[0-9]{6}-[A-Za-z0-9_-]+-[0-9a-f]{8}$ ]]; then
    rerun_reject "invalid value option=--source-run-id" value "$source"
  fi
  case "$role" in
    blue | green | rapid-crosscheck) ;;
    *) rerun_reject "invalid value option=--role" value "$role" ;;
  esac
  if ! relay_gate_clock_injection_is_valid; then
    rerun_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  CONFIRM_STOP_OPERATOR="$(id -un 2>/dev/null)" || CONFIRM_STOP_OPERATOR="$UID"
  rerun_info "$source" "rerun requested operator=$CONFIRM_STOP_OPERATOR source_run_id=$source role=$role"
  rerun_config_check_launch || return
  rerun_config_load "$RELAY_GATE_CONFIG_DIR" "$role" || return
  stop_execution_load_config "$RELAY_GATE_CONFIG_DIR"
  if [ "$role" = rapid-crosscheck ]; then
    rerun_request "$source"
  else
    rerun_slot "$RELAY_GATE_CONFIG_DIR" "$RELAY_GATE_ARTIFACT_ROOT" "$RELAY_GATE_LOG_DIR" "$source" "$role"
  fi
}

rerun_main "$@"
