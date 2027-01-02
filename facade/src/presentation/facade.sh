#!/usr/bin/env bash
# presentation: facade.sh(JobLaunchRequest)。
# 書式: facade.sh [--run-id <run_id>] [--only foreground|background] [--verbose] [--help] JOB_ID [PARAM...]
# 業務ジョブの入口は bin/relay-gate.sh で、facade.sh はその部品(--run-id と --only は起動スクリプトが付ける)
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/slot 実行モードを選択して runner を起動する/tier-facade.md
#       「コマンド契約」(引数・オプション)「出力契約」/ _cross-cutting/api/cli-command-contract.yaml commands の facade.sh
#       (option_placement: オプションは JOB_ID より前にだけ置ける。JOB_ID 以降はすべて PARAM として runner へ渡す)
# 終了コード: foreground の exitcode.txt の値 / 2 入力・設定の検証エラー / 6 実行エラー(1 は set -e の予期しない終了として区別する)
# stdout: facade 自身は出力しない(--help を除く。foreground の stdout.log をそのまま中継する)
# 引数の検証エラーは usecase の launch_slots_reject_arguments で stderr と実行ログ(run_id 未確定の `-`)に出す
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

FACADE_SCRIPT_NAME="facade.sh"
FACADE_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# 既定の置き場(契約 conventions.environment_variables。RELAY_GATE_HOME の既定はスクリプト自身のディレクトリ。
# bin/ の入口から起動される場合は入口が設定する)
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$RELAY_GATE_HOME/var}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"
export RELAY_GATE_HOME RELAY_GATE_CONFIG_DIR RELAY_GATE_ARTIFACT_ROOT RELAY_GATE_LOG_DIR

# shellcheck source=../domain/cli_field.sh
source "$FACADE_SRC_DIR/domain/cli_field.sh"
# shellcheck source=../domain/feature_flag.sh
source "$FACADE_SRC_DIR/domain/feature_flag.sh"
# shellcheck source=../domain/job_map.sh
source "$FACADE_SRC_DIR/domain/job_map.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$FACADE_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/slot_launch_plan.sh
source "$FACADE_SRC_DIR/domain/slot_launch_plan.sh"
# shellcheck source=../domain/parallel_run.sh
source "$FACADE_SRC_DIR/domain/parallel_run.sh"
# shellcheck source=../domain/slot_execution.sh
source "$FACADE_SRC_DIR/domain/slot_execution.sh"
# shellcheck source=../domain/operator_status_line.sh
source "$FACADE_SRC_DIR/domain/operator_status_line.sh"
# shellcheck source=../repository/job_map_repo.sh
source "$FACADE_SRC_DIR/repository/job_map_repo.sh"
# shellcheck source=../repository/feature_flag_config.sh
source "$FACADE_SRC_DIR/repository/feature_flag_config.sh"
# shellcheck source=../repository/rapid_crosscheck_env.sh
source "$FACADE_SRC_DIR/repository/rapid_crosscheck_env.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$FACADE_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../repository/parallel_run_repo.sh
source "$FACADE_SRC_DIR/repository/parallel_run_repo.sh"
# shellcheck source=../repository/slot_execution_repo.sh
source "$FACADE_SRC_DIR/repository/slot_execution_repo.sh"
# shellcheck source=../gateway/runner_process_adapter.sh
source "$FACADE_SRC_DIR/gateway/runner_process_adapter.sh"
# shellcheck source=../gateway/execution_log.sh
source "$FACADE_SRC_DIR/gateway/execution_log.sh"
# shellcheck source=../gateway/filesystem_adapter.sh
source "$FACADE_SRC_DIR/gateway/filesystem_adapter.sh"
# shellcheck source=../gateway/pause.sh
source "$FACADE_SRC_DIR/gateway/pause.sh"
# shellcheck source=../gateway/run_lock.sh
source "$FACADE_SRC_DIR/gateway/run_lock.sh"
# shellcheck source=../gateway/implementation_process.sh
source "$FACADE_SRC_DIR/gateway/implementation_process.sh"
# shellcheck source=../repository/run_state_repo.sh
source "$FACADE_SRC_DIR/repository/run_state_repo.sh"
# shellcheck source=../repository/job_runtime_config.sh
source "$FACADE_SRC_DIR/repository/job_runtime_config.sh"
# shellcheck source=../repository/background_progress.sh
source "$FACADE_SRC_DIR/repository/background_progress.sh"
# shellcheck source=../usecase/validate_job_map.sh
source "$FACADE_SRC_DIR/usecase/validate_job_map.sh"
# shellcheck source=../usecase/validate_feature_flag.sh
source "$FACADE_SRC_DIR/usecase/validate_feature_flag.sh"
# shellcheck source=../usecase/validate_rapid_crosscheck.sh
source "$FACADE_SRC_DIR/usecase/validate_rapid_crosscheck.sh"
# shellcheck source=../repository/runner_result_repo.sh
source "$FACADE_SRC_DIR/repository/runner_result_repo.sh"
# shellcheck source=scheduler_response.sh
source "$FACADE_SRC_DIR/presentation/scheduler_response.sh"
# shellcheck source=../usecase/relay_foreground_result.sh
source "$FACADE_SRC_DIR/usecase/relay_foreground_result.sh"
# shellcheck source=../usecase/relay_result.sh
source "$FACADE_SRC_DIR/usecase/relay_result.sh"
# shellcheck source=../usecase/order_background.sh
source "$FACADE_SRC_DIR/usecase/order_background.sh"
# shellcheck source=../usecase/run_verification.sh
source "$FACADE_SRC_DIR/usecase/run_verification.sh"
# shellcheck source=../usecase/runner_notify.sh
source "$FACADE_SRC_DIR/usecase/runner_notify.sh"
# shellcheck source=../usecase/launch_slots.sh
source "$FACADE_SRC_DIR/usecase/launch_slots.sh"

facade_usage() {
  cat <<USAGE
usage: $FACADE_SCRIPT_NAME [--run-id <run_id>] [--only foreground|background] [--verbose] [--help] JOB_ID [PARAM...]

arguments:
  JOB_ID      business job id (letters, digits, _ and - only)
  PARAM...    passed to the slot runners after -- in the same order

options (only before JOB_ID):
  --run-id    run_id issued by relay-gate.sh (default: issue a new one)
  --only      foreground: run the foreground slot and relay its result
              background: run the verification part only (requires --run-id)
  --verbose   write info lines to the execution log (not to stderr)
  --help      print this usage and exit 0

exit codes:
  foreground slot exitcode.txt value  relayed result
  2  invalid arguments / config validation error (no runner started)
  6  execution error, or the foreground was stopped / its result is unknown
     (see the last stderr line: relay-gate: status=...)
USAGE
}

facade_main() {
  local verbose=false run_id="" only=""
  # オプションは JOB_ID より前にだけ置ける(最初の `--` 始まりでない引数が JOB_ID。それ以降はすべて PARAM)
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        facade_usage
        return 0
        ;;
      --verbose)
        verbose=true
        shift
        ;;
      --run-id | --only)
        if [ $# -lt 2 ] || [ -z "$2" ]; then
          launch_slots_reject_arguments "option required option=$1"
          return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
        fi
        if [ "$1" = --run-id ]; then
          run_id="$2"
        else
          only="$2"
        fi
        shift 2
        ;;
      --*)
        cli_field_safe_text "$1"
        launch_slots_reject_arguments "unknown option option=$CLI_FIELD_SAFE_TEXT"
        return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
        ;;
      *) break ;;
    esac
  done

  if [ $# -eq 0 ] || [ -z "$1" ]; then
    launch_slots_reject_arguments "JOB_ID required" "usage: $FACADE_SCRIPT_NAME JOB_ID [PARAM...]"
    return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
  fi
  if ! slot_launch_job_id_is_valid "$1"; then
    cli_field_safe_text "$1"
    launch_slots_reject_arguments "invalid value key=JOB_ID value=$CLI_FIELD_SAFE_TEXT"
    return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
  fi

  case "$only" in
    "" | foreground | background) ;;
    *)
      cli_field_safe_text "$only"
      launch_slots_reject_arguments "invalid value option=--only value=$CLI_FIELD_SAFE_TEXT"
      return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
      ;;
  esac
  if [ "$only" = background ] && [ -z "$run_id" ]; then
    launch_slots_reject_arguments "option required option=--run-id"
    return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
  fi
  if [ -n "$run_id" ] && ! slot_launch_run_id_is_valid "$run_id" "$1"; then
    cli_field_safe_text "$run_id"
    launch_slots_reject_arguments "invalid value option=--run-id value=$CLI_FIELD_SAFE_TEXT"
    return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
  fi

  launch_slots "$verbose" "$run_id" "$only" "$@"
}

# 予期しない終了(未定義の変数の参照など)を 6 に変える(契約 exit_code_notes。1 は使わない)
FACADE_FINISHED=false
# shellcheck disable=SC2317,SC2329  # trap から呼ばれる
facade_on_exit() {
  if [ "$FACADE_FINISHED" = false ] && [ "$1" -ne "$LAUNCH_SLOTS_EXIT_EXECUTION_ERROR" ]; then
    execution_log_write "${LAUNCH_SLOTS_RUN_ID:-$EXECUTION_LOG_NO_RUN_ID}" ERROR "unexpected exit exit_code=$1" || true
    exit "$LAUNCH_SLOTS_EXIT_EXECUTION_ERROR"
  fi
}
trap 'facade_on_exit "$?"' EXIT

# TERM / INT は停止の要求として usecase が扱う。HUP(端末の切断など)では止めない。
# 標準出力・標準エラーの受け取り手が閉じても、本番の終了コードを返す(SIGPIPE で終わらない)。
# どれも無視ではなく空の処理にする(無視の設定は子へ引き継がれ、実装のシグナルの受け方を変えてしまうため)
# shellcheck disable=SC2034  # usecase/launch_slots.sh が読む
trap 'LAUNCH_SLOTS_STOP_SIGNALED=true' TERM INT
trap : HUP PIPE
# shellcheck disable=SC2034  # repository/job_map_repo.sh が読む
JOB_MAP_REPO_DEFERS_SIGNALS=true

# 検証の受け持ちとして、自分自身を別のプロセスで起動するときのパス
# shellcheck disable=SC2034  # usecase/launch_slots.sh が読む
LAUNCH_SLOTS_SELF="$FACADE_SRC_DIR/presentation/facade.sh"

facade_status=0
facade_main "$@" || facade_status=$?
# shellcheck disable=SC2034  # EXIT の trap が読む
FACADE_FINISHED=true
exit "$facade_status"
