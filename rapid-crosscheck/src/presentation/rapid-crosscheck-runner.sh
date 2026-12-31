#!/usr/bin/env bash
# presentation: rapid-crosscheck-runner.sh。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報クロスチェック runner へ完了通知を送信する/tier-rapid-crosscheck.md、
#       _cross-cutting/api/cli-command-contract.yaml commands[rapid-crosscheck-runner.sh]
# 終了コード: 0 登録した(依頼を作ったかを問わない)/ 2 入力・設定エラー / 3 速報実行の行が無い / 6 管理 DB の失敗
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

RAPID_RUNNER_SCRIPT_NAME="rapid-crosscheck-runner.sh"
RAPID_RUNNER_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"

# shellcheck source=../domain/visible_text.sh
source "$RAPID_RUNNER_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$RAPID_RUNNER_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/rapid_run.sh
source "$RAPID_RUNNER_SRC_DIR/domain/rapid_run.sh"
# shellcheck source=../repository/env_file.sh
source "$RAPID_RUNNER_SRC_DIR/repository/env_file.sh"
# shellcheck source=../gateway/execution_log.sh
source "$RAPID_RUNNER_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$RAPID_RUNNER_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../repository/rapid_run_repo.sh
source "$RAPID_RUNNER_SRC_DIR/repository/rapid_run_repo.sh"
# shellcheck source=../usecase/command_config.sh
source "$RAPID_RUNNER_SRC_DIR/usecase/command_config.sh"
# shellcheck source=../usecase/crosscheck_config.sh
source "$RAPID_RUNNER_SRC_DIR/usecase/crosscheck_config.sh"
# shellcheck source=../usecase/register_completion.sh
source "$RAPID_RUNNER_SRC_DIR/usecase/register_completion.sh"

rapid_runner_usage() {
  cat <<USAGE
usage: $RAPID_RUNNER_SCRIPT_NAME blue-completed|green-completed --run-id <run_id> --job-id <job_id> --exit-code <n> [--verbose] [--help]

Registers the result of one side, and creates a comparison request when both sides succeeded.
Running it again with the same arguments is safe: the first registered result is kept.

options:
  --run-id <run_id>    run to register
  --job-id <job_id>    job id of the run
  --exit-code <n>      value of exitcode.txt (0-255)
  --verbose            also print info lines to stderr
  --help               print this usage and exit 0

exit codes:
  0  registered (whether or not a comparison request was created)
  2  invalid arguments or configuration
  3  the run is not registered in the management db
  6  management db failure (nothing is registered)
USAGE
}

# 引数: 文言 値の名前 値
rapid_runner_reject() {
  visible_text "$3"
  command_reject "error: $1 $2=$VISIBLE_TEXT" || exit 2
}

rapid_runner_main() {
  local role="" run_id="" job_id="" exit_code="" verbose=false
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        rapid_runner_usage
        return 0
        ;;
      --verbose) verbose=true ;;
      --run-id | --job-id | --exit-code)
        if [ $# -lt 2 ]; then
          rapid_runner_reject "option required" option "$1"
        fi
        case "$1" in
          --run-id) run_id="$2" ;;
          --job-id) job_id="$2" ;;
          --exit-code) exit_code="$2" ;;
        esac
        shift
        ;;
      -*) rapid_runner_reject "unknown option" option "$1" ;;
      blue-completed | green-completed)
        if [ -n "$role" ]; then
          rapid_runner_reject "unexpected argument" value "$1"
        fi
        role="${1%-completed}"
        ;;
      *) rapid_runner_reject "unknown subcommand" subcommand "$1" ;;
    esac
    shift
  done
  if [ -z "$role" ]; then
    rapid_runner_reject "option required" option subcommand
  elif [ -z "$run_id" ]; then
    rapid_runner_reject "option required" option --run-id
  elif [ -z "$job_id" ]; then
    rapid_runner_reject "option required" option --job-id
  elif [ -z "$exit_code" ]; then
    rapid_runner_reject "option required" option --exit-code
  elif ! rapid_run_is_run_id "$run_id"; then
    rapid_runner_reject "invalid value option=--run-id" value "$run_id"
  elif ! rapid_run_is_job_id "$job_id"; then
    rapid_runner_reject "invalid value option=--job-id" value "$job_id"
  elif ! rapid_run_is_exit_code "$exit_code"; then
    rapid_runner_reject "invalid exit_code" value "$exit_code"
  fi
  if ! relay_gate_clock_injection_is_valid; then
    rapid_runner_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  if ! execution_log_open "$RAPID_RUNNER_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    visible_text "$RELAY_GATE_LOG_DIR"
    printf 'warn: log dir is not writable path: %s\n' "$VISIBLE_TEXT" >&2
  fi
  crosscheck_config_load "$RELAY_GATE_CONFIG_DIR" RAPID_DB_CONN_REF || return
  register_completion "$run_id" "$role" "$job_id" "$exit_code" "$verbose"
}

rapid_runner_main "$@"
