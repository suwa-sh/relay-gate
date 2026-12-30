#!/usr/bin/env bash
# presentation: rapid-crosscheck-result.sh。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報比較結果を参照する/tier-rapid-crosscheck.md、
#       _cross-cutting/api/cli-command-contract.yaml commands[rapid-crosscheck-result.sh]
# 終了コード: 0 出力した / 2 入力・設定エラー / 3 依頼が無い・速報クロスチェックを使わない設定 / 6 管理 DB の失敗
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

RAPID_RESULT_SCRIPT_NAME="rapid-crosscheck-result.sh"
RAPID_RESULT_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$RELAY_GATE_HOME/var}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"

# shellcheck source=../domain/visible_text.sh
source "$RAPID_RESULT_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$RAPID_RESULT_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/rapid_run.sh
source "$RAPID_RESULT_SRC_DIR/domain/rapid_run.sh"
# shellcheck source=../repository/env_file.sh
source "$RAPID_RESULT_SRC_DIR/repository/env_file.sh"
# shellcheck source=../gateway/execution_log.sh
source "$RAPID_RESULT_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$RAPID_RESULT_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../repository/rapid_request_repo.sh
source "$RAPID_RESULT_SRC_DIR/repository/rapid_request_repo.sh"
# shellcheck source=../usecase/command_config.sh
source "$RAPID_RESULT_SRC_DIR/usecase/command_config.sh"
# shellcheck source=../usecase/crosscheck_config.sh
source "$RAPID_RESULT_SRC_DIR/usecase/crosscheck_config.sh"
# shellcheck source=../usecase/show_result.sh
source "$RAPID_RESULT_SRC_DIR/usecase/show_result.sh"

rapid_result_usage() {
  cat <<USAGE
usage: $RAPID_RESULT_SCRIPT_NAME --run-id <run_id> [--show-output] [--verbose] [--help]

Shows the comparison result of one run. It is for investigation only.

options:
  --run-id <run_id>    run to show
  --show-output        also print stdout and stderr of the compare tool
  --verbose            accepted for consistency (no additional output)
  --help               print this usage and exit 0

exit codes:
  0  printed
  2  invalid arguments or configuration
  3  no comparison request for the run, or rapid crosscheck is off
  6  management db failure
USAGE
}

# 引数: 文言 値の名前 値
rapid_result_reject() {
  visible_text "$3"
  command_reject "error: $1 $2=$VISIBLE_TEXT" || exit 2
}

rapid_result_main() {
  local run_id="" with_output=false
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        rapid_result_usage
        return 0
        ;;
      --show-output) with_output=true ;;
      --verbose) ;;
      --run-id)
        if [ $# -lt 2 ]; then
          rapid_result_reject "option required" option "$1"
        fi
        run_id="$2"
        shift
        ;;
      -*) rapid_result_reject "unknown option" option "$1" ;;
      *) rapid_result_reject "unexpected argument" value "$1" ;;
    esac
    shift
  done
  if [ -z "$run_id" ]; then
    rapid_result_reject "option required" option --run-id
  elif ! rapid_run_is_run_id "$run_id"; then
    rapid_result_reject "invalid value option=--run-id" value "$run_id"
  fi
  if ! relay_gate_clock_injection_is_valid; then
    rapid_result_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  if ! execution_log_open "$RAPID_RESULT_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    visible_text "$RELAY_GATE_LOG_DIR"
    printf 'warn: log dir is not writable path: %s\n' "$VISIBLE_TEXT" >&2
  fi
  command_config_load_mode "$RELAY_GATE_CONFIG_DIR/feature-flag.env" || return
  if [ "$COMMAND_CONFIG_MODE" = off ]; then
    command_report "$EXECUTION_LOG_NO_RUN_ID" "error: rapid crosscheck is off; no management db to query mode=off"
    return 3
  fi
  crosscheck_config_load "$RELAY_GATE_CONFIG_DIR" RAPID_DB_CONN_REF || return
  printf 'info: rapid result is for investigation only; use final crosscheck for release decision\n' >&2
  show_result "$run_id" "$with_output" "$RELAY_GATE_ARTIFACT_ROOT"
}

rapid_result_main "$@"
