#!/usr/bin/env bash
# presentation: rapid-crosscheck-worker.sh。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報比較依頼を claim する/tier-rapid-crosscheck.md、
#       _cross-cutting/api/cli-command-contract.yaml commands[rapid-crosscheck-worker.sh]
# 終了コード: 0 依頼を終わりまで処理した・依頼が無い・止められた / 2 入力・設定エラー / 3 速報クロスチェックを使わない設定 / 6 起動・管理 DB の失敗
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

RAPID_WORKER_SCRIPT_NAME="rapid-crosscheck-worker.sh"
RAPID_WORKER_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"

# shellcheck source=../domain/visible_text.sh
source "$RAPID_WORKER_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$RAPID_WORKER_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/rapid_run.sh
source "$RAPID_WORKER_SRC_DIR/domain/rapid_run.sh"
# shellcheck source=../domain/execution_spec_reader.sh
source "$RAPID_WORKER_SRC_DIR/domain/execution_spec_reader.sh"
# shellcheck source=../domain/compare_command.sh
source "$RAPID_WORKER_SRC_DIR/domain/compare_command.sh"
# shellcheck source=../repository/env_file.sh
source "$RAPID_WORKER_SRC_DIR/repository/env_file.sh"
# shellcheck source=../gateway/execution_log.sh
source "$RAPID_WORKER_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$RAPID_WORKER_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../gateway/compare_tool.sh
source "$RAPID_WORKER_SRC_DIR/gateway/compare_tool.sh"
# shellcheck source=../repository/rapid_request_repo.sh
source "$RAPID_WORKER_SRC_DIR/repository/rapid_request_repo.sh"
# shellcheck source=../usecase/command_config.sh
source "$RAPID_WORKER_SRC_DIR/usecase/command_config.sh"
# shellcheck source=../usecase/crosscheck_config.sh
source "$RAPID_WORKER_SRC_DIR/usecase/crosscheck_config.sh"
# shellcheck source=../usecase/execute_comparison.sh
source "$RAPID_WORKER_SRC_DIR/usecase/execute_comparison.sh"
# shellcheck source=../usecase/run_worker.sh
source "$RAPID_WORKER_SRC_DIR/usecase/run_worker.sh"

rapid_worker_usage() {
  cat <<USAGE
usage: $RAPID_WORKER_SCRIPT_NAME [--once] [--worker-id <id>] [--verbose] [--help]

Takes comparison requests from the management db, runs RAPID_COMPARE_COMMAND and saves its result.

options:
  --once              process at most one request and exit (default: keep polling until TERM)
  --worker-id <id>    name recorded in the request (default: <hostname>-<pid>)
  --verbose           also print info lines to stderr
  --help              print this usage and exit 0

exit codes:
  0  processed a request (even if the comparison failed), nothing to do, or stopped by TERM
  2  invalid arguments or configuration
  3  rapid crosscheck is off
  6  the compare tool could not be started, or management db failure
USAGE
}

# 引数: 文言 値の名前 値
rapid_worker_reject() {
  visible_text "$3"
  command_reject "error: $1 $2=$VISIBLE_TEXT" || exit 2
}

rapid_worker_main() {
  local once=false verbose=false worker_id="" status=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        rapid_worker_usage
        return 0
        ;;
      --once) once=true ;;
      --verbose) verbose=true ;;
      --worker-id)
        if [ $# -lt 2 ]; then
          rapid_worker_reject "option required" option "$1"
        fi
        worker_id="$2"
        if [[ ! "$worker_id" =~ ^[A-Za-z0-9_-]{1,64}$ ]]; then
          rapid_worker_reject "invalid worker_id" value "$worker_id"
        fi
        shift
        ;;
      -*) rapid_worker_reject "unknown option" option "$1" ;;
      *) rapid_worker_reject "unexpected argument" value "$1" ;;
    esac
    shift
  done
  if ! relay_gate_clock_injection_is_valid; then
    rapid_worker_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  if ! execution_log_open "$RAPID_WORKER_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    visible_text "$RELAY_GATE_LOG_DIR"
    printf 'warn: log dir is not writable path: %s\n' "$VISIBLE_TEXT" >&2
  fi
  command_config_load_mode "$RELAY_GATE_CONFIG_DIR/feature-flag.env" || return
  if [ "$COMMAND_CONFIG_MODE" = off ]; then
    command_report "$EXECUTION_LOG_NO_RUN_ID" "error: management db is not configured mode=off"
    return 3
  fi
  run_worker_load_config "$RELAY_GATE_CONFIG_DIR" || return
  if [ -z "$worker_id" ]; then
    worker_id="${HOSTNAME//[!A-Za-z0-9_-]/-}-$$"
  fi
  # shellcheck disable=SC2034  # usecase/run_worker.sh が読む
  RUN_WORKER_ID="$worker_id"
  # 依頼を取り出す前に、出力を受ける場所があることを確かめる
  if ! compare_tool_open; then
    visible_text "${TMPDIR:-/tmp}"
    command_report "$EXECUTION_LOG_NO_RUN_ID" "error: temporary directory is not writable path: $VISIBLE_TEXT"
    return 6
  fi
  trap compare_tool_close EXIT
  # shellcheck disable=SC2034  # usecase/run_worker.sh が読む
  trap 'RUN_WORKER_STOPPED=true' TERM INT
  if [ "$once" = false ]; then
    run_worker_loop "$verbose"
    return 0
  fi
  run_worker_cycle true "$verbose" || status=$?
  if [ "$status" -eq 1 ]; then
    return 0
  fi
  return "$status"
}

rapid_worker_main "$@"
