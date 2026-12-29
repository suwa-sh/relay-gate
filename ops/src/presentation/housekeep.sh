#!/usr/bin/env bash
# presentation: housekeep.sh [--verbose] [--help]。
# 仕様: docs/specs/latest/ハウスキープ業務/ハウスキープフロー/保持日数を過ぎた終了済みの実行と確報比較依頼を判定する/tier-ops.md、
#       _cross-cutting/api/cli-command-contract.yaml commands[housekeep.sh]
# 終了コード: 0 失敗なし(件数 0・warn だけを含む)/ 2 入力・設定エラー(何も消さない)/ 6 失敗が 1 件以上(消せたものは消した)
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

HOUSEKEEP_SCRIPT_NAME="housekeep.sh"
HOUSEKEEP_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$RELAY_GATE_HOME/var}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"

# shellcheck source=../domain/visible_text.sh
source "$HOUSEKEEP_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$HOUSEKEEP_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/local_time.sh
source "$HOUSEKEEP_SRC_DIR/domain/local_time.sh"
# shellcheck source=../domain/execution_spec_reader.sh
source "$HOUSEKEEP_SRC_DIR/domain/execution_spec_reader.sh"
# shellcheck source=../domain/anomaly.sh
source "$HOUSEKEEP_SRC_DIR/domain/anomaly.sh"
# shellcheck source=../domain/housekeep_unit.sh
source "$HOUSEKEEP_SRC_DIR/domain/housekeep_unit.sh"
# shellcheck source=../repository/env_file.sh
source "$HOUSEKEEP_SRC_DIR/repository/env_file.sh"
# shellcheck source=../repository/notified_mark_repo.sh
source "$HOUSEKEEP_SRC_DIR/repository/notified_mark_repo.sh"
# shellcheck source=../repository/slot_artifact_repo.sh
source "$HOUSEKEEP_SRC_DIR/repository/slot_artifact_repo.sh"
# shellcheck source=../repository/housekeep_artifact_repo.sh
source "$HOUSEKEEP_SRC_DIR/repository/housekeep_artifact_repo.sh"
# shellcheck source=../repository/housekeep_db_repo.sh
source "$HOUSEKEEP_SRC_DIR/repository/housekeep_db_repo.sh"
# shellcheck source=../gateway/execution_log.sh
source "$HOUSEKEEP_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/local_process.sh
source "$HOUSEKEEP_SRC_DIR/gateway/local_process.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$HOUSEKEEP_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../usecase/command_config.sh
source "$HOUSEKEEP_SRC_DIR/usecase/command_config.sh"
# shellcheck source=../usecase/housekeep_config.sh
source "$HOUSEKEEP_SRC_DIR/usecase/housekeep_config.sh"
# shellcheck source=../usecase/housekeep.sh
source "$HOUSEKEEP_SRC_DIR/usecase/housekeep.sh"

housekeep_usage() {
  cat <<USAGE
usage: $HOUSEKEEP_SCRIPT_NAME [--verbose] [--help]

options:
  --verbose    also print why each unit was kept or deleted to stderr
  --help       print this usage and exit 0

exit codes:
  0  no failure (including nothing to delete)
  2  invalid arguments or configuration (nothing is deleted)
  6  at least one failure (everything else was still processed)
USAGE
}

# 引数: 文言 値の名前 値
housekeep_reject() {
  visible_text "$3"
  command_reject "error: $1 $2=$VISIBLE_TEXT" || exit 2
}

housekeep_main() {
  local verbose=false
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        housekeep_usage
        return 0
        ;;
      --verbose) verbose=true ;;
      -*) housekeep_reject "unknown option" option "$1" ;;
      *) housekeep_reject "unexpected argument" value "$1" ;;
    esac
    shift
  done
  if ! relay_gate_clock_injection_is_valid; then
    housekeep_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  if ! execution_log_open "$HOUSEKEEP_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    visible_text "$RELAY_GATE_LOG_DIR"
    printf 'warn: log dir is not writable path: %s\n' "$VISIBLE_TEXT" >&2
  fi
  housekeep_config_load "$RELAY_GATE_CONFIG_DIR" "$RELAY_GATE_ARTIFACT_ROOT" || return
  housekeep_run "$RELAY_GATE_ARTIFACT_ROOT" "$verbose"
}

housekeep_main "$@"
