#!/usr/bin/env bash
# presentation: hang-detector.sh [--verbose] [--help]。
# 仕様: docs/specs/latest/実行監視業務/background 実行監視フロー/background 実行の経過時間と終了状態を判定する/tier-ops.md、
#       _cross-cutting/api/cli-command-contract.yaml commands[hang-detector.sh]
# 終了コード: 0 新たな異常が無い(検証側だけの回は BACKGROUND_ALERT_EXIT_CODE)/ 2 入力・設定エラー / 6 本番に関わる異常・見回り自身の失敗
# 標準出力には何も出さない。
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

HANG_DETECTOR_SCRIPT_NAME="hang-detector.sh"
HANG_DETECTOR_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$RELAY_GATE_HOME/var}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"

# shellcheck source=../domain/visible_text.sh
source "$HANG_DETECTOR_SRC_DIR/domain/visible_text.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$HANG_DETECTOR_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/local_time.sh
source "$HANG_DETECTOR_SRC_DIR/domain/local_time.sh"
# shellcheck source=../domain/execution_spec_reader.sh
source "$HANG_DETECTOR_SRC_DIR/domain/execution_spec_reader.sh"
# shellcheck source=../domain/anomaly.sh
source "$HANG_DETECTOR_SRC_DIR/domain/anomaly.sh"
# shellcheck source=../domain/remote_status.sh
source "$HANG_DETECTOR_SRC_DIR/domain/remote_status.sh"
# shellcheck source=../domain/hang_judgement.sh
source "$HANG_DETECTOR_SRC_DIR/domain/hang_judgement.sh"
# shellcheck source=../repository/env_file.sh
source "$HANG_DETECTOR_SRC_DIR/repository/env_file.sh"
# shellcheck source=../repository/notified_mark_repo.sh
source "$HANG_DETECTOR_SRC_DIR/repository/notified_mark_repo.sh"
# shellcheck source=../repository/slot_artifact_repo.sh
source "$HANG_DETECTOR_SRC_DIR/repository/slot_artifact_repo.sh"
# shellcheck source=../gateway/execution_log.sh
source "$HANG_DETECTOR_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/implementation_process.sh
source "$HANG_DETECTOR_SRC_DIR/gateway/implementation_process.sh"
# shellcheck source=../gateway/local_process.sh
source "$HANG_DETECTOR_SRC_DIR/gateway/local_process.sh"
# shellcheck source=../gateway/ssh_probe.sh
source "$HANG_DETECTOR_SRC_DIR/gateway/ssh_probe.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$HANG_DETECTOR_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../gateway/notify_command.sh
source "$HANG_DETECTOR_SRC_DIR/gateway/notify_command.sh"
# shellcheck source=../usecase/command_config.sh
source "$HANG_DETECTOR_SRC_DIR/usecase/command_config.sh"
# shellcheck source=../usecase/hang_detector_config.sh
source "$HANG_DETECTOR_SRC_DIR/usecase/hang_detector_config.sh"
# shellcheck source=../repository/monitor_record_repo.sh
source "$HANG_DETECTOR_SRC_DIR/repository/monitor_record_repo.sh"
# shellcheck source=../usecase/record_monitor.sh
source "$HANG_DETECTOR_SRC_DIR/usecase/record_monitor.sh"
# shellcheck source=../usecase/detect_hang.sh
source "$HANG_DETECTOR_SRC_DIR/usecase/detect_hang.sh"

hang_detector_usage() {
  cat <<USAGE
usage: $HANG_DETECTOR_SCRIPT_NAME [--verbose] [--help]

options:
  --verbose    also print every judgement and already notified anomalies to stderr
  --help       print this usage and exit 0

exit codes:
  0  no new anomaly (or only verification-side anomalies; see BACKGROUND_ALERT_EXIT_CODE)
  2  invalid arguments or configuration (nothing is scanned)
  3  only verification-side anomalies, when BACKGROUND_ALERT_EXIT_CODE=3
  6  a new anomaly affects production, or the patrol itself failed
USAGE
}

# 引数: 文言 値の名前 値
hang_detector_reject() {
  visible_text "$3"
  command_reject "error: $1 $2=$VISIBLE_TEXT" || exit 2
}

hang_detector_main() {
  local verbose=false
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        hang_detector_usage
        return 0
        ;;
      --verbose) verbose=true ;;
      -*) hang_detector_reject "unknown option" option "$1" ;;
      *) hang_detector_reject "unexpected argument" value "$1" ;;
    esac
    shift
  done
  if ! relay_gate_clock_injection_is_valid; then
    hang_detector_reject "invalid value env=$RELAY_GATE_CLOCK_ENV" value "$RELAY_GATE_NOW"
  fi
  if ! execution_log_open "$HANG_DETECTOR_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    visible_text "$RELAY_GATE_LOG_DIR"
    printf 'warn: log dir is not writable path: %s\n' "$VISIBLE_TEXT" >&2
  fi
  hang_detector_config_load "$RELAY_GATE_CONFIG_DIR" "$RELAY_GATE_ARTIFACT_ROOT" || return
  detect_hang_run "$RELAY_GATE_ARTIFACT_ROOT" "$verbose"
}

hang_detector_main "$@"
