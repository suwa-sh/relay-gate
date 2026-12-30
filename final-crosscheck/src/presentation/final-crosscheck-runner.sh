#!/usr/bin/env bash
# presentation: final-crosscheck-runner.sh。
# 仕様: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/確報比較依頼を登録して終端状態まで待機する/tier-final-crosscheck.md、
#       _cross-cutting/api/cli-command-contract.yaml commands[final-crosscheck-runner.sh]
# 終了コード: 比較ツールの終了コード(そのまま)/ 2 入力・設定エラー / 6 管理 DB の失敗・待つ上限を超えた・比較の終了コードが無い
# feature flag は読まない。
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

FINAL_RUNNER_SCRIPT_NAME="final-crosscheck-runner.sh"
FINAL_RUNNER_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$RELAY_GATE_HOME/var}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"

# shellcheck source=../domain/visible_text.sh
source "$FINAL_RUNNER_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$FINAL_RUNNER_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/final_crosscheck.sh
source "$FINAL_RUNNER_SRC_DIR/domain/final_crosscheck.sh"
# shellcheck source=../repository/env_file.sh
source "$FINAL_RUNNER_SRC_DIR/repository/env_file.sh"
# shellcheck source=../gateway/execution_log.sh
source "$FINAL_RUNNER_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$FINAL_RUNNER_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../repository/final_request_repo.sh
source "$FINAL_RUNNER_SRC_DIR/repository/final_request_repo.sh"
# shellcheck source=../repository/background_progress.sh
source "$FINAL_RUNNER_SRC_DIR/repository/background_progress.sh"
# shellcheck source=../usecase/command_config.sh
source "$FINAL_RUNNER_SRC_DIR/usecase/command_config.sh"
# shellcheck source=../usecase/final_config.sh
source "$FINAL_RUNNER_SRC_DIR/usecase/final_config.sh"
# shellcheck source=../usecase/wait_for_background.sh
source "$FINAL_RUNNER_SRC_DIR/usecase/wait_for_background.sh"
# shellcheck source=../usecase/wait_for_result.sh
source "$FINAL_RUNNER_SRC_DIR/usecase/wait_for_result.sh"

final_runner_usage() {
  cat <<USAGE
usage: $FINAL_RUNNER_SCRIPT_NAME [--verbose] [--help]

Waits for the running background slots, requests the daily full comparison, waits until it ends, and returns its stdout,
stderr and exit code as they are. Background slots that are not succeeded are listed on stderr as warn: lines.

options:
  --verbose    accepted for consistency (details are in the execution log)
  --help       print this usage and exit 0

exit codes:
  *  exit code of the compare tool (0: match, 3: difference, 6: could not compare)
  2  invalid arguments or configuration
  6  management db failure, waited too long, or the comparison was aborted
USAGE
}

# 引数: 文言 値の名前 値
final_runner_reject() {
  visible_text "$3"
  command_reject "error: $1 $2=$VISIBLE_TEXT" || exit 2
}

final_runner_main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        final_runner_usage
        return 0
        ;;
      --verbose) ;;
      # 業務上の引数は受け付けない(オプションでない値も同じ文言)
      *) final_runner_reject "unknown option" option "$1" ;;
    esac
    shift
  done
  if ! relay_gate_clock_injection_is_valid; then
    final_runner_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  if ! execution_log_open "$FINAL_RUNNER_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    visible_text "$RELAY_GATE_LOG_DIR"
    printf 'warn: log dir is not writable path: %s\n' "$VISIBLE_TEXT" >&2
  fi
  wait_for_result_load_config "$RELAY_GATE_CONFIG_DIR" || return
  wait_for_background "$RELAY_GATE_ARTIFACT_ROOT"
  wait_for_result_register || return
  wait_for_result_poll || return
  wait_for_background_print
  wait_for_result_relay
}

final_runner_main "$@"
