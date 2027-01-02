#!/usr/bin/env bash
# presentation: entrypoint.sh(コンテナの最初のプロセス。番人)。
# 書式: entrypoint.sh [facade.sh と同じ引数]
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/コンテナで業務ジョブを見届ける/tier-facade.md /
#       _cross-cutting/api/cli-command-contract.yaml commands の entrypoint.sh
# 引数はそのまま facade.sh に渡し、番人も読むのは --run-id と --only だけ。引数の誤りは facade.sh の検査に任せる。
# 終了コード: facade.sh の終了コード / facade が先に消えたら foreground の終了コード / 6 結果不明・停止未確認・中断
# shellcheck source-path=SCRIPTDIR
# 途中のコマンドの失敗では終わらない(本番の結果を返し損ねないため、errexit を使わない)
set -uo pipefail

FACADE_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 6
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$FACADE_SRC_DIR/../bin" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$RELAY_GATE_HOME/var}"
RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$RELAY_GATE_HOME/log}"
export RELAY_GATE_HOME RELAY_GATE_CONFIG_DIR RELAY_GATE_ARTIFACT_ROOT RELAY_GATE_LOG_DIR

# shellcheck source=../domain/cli_field.sh
source "$FACADE_SRC_DIR/domain/cli_field.sh"
# shellcheck source=../domain/job_map.sh
source "$FACADE_SRC_DIR/domain/job_map.sh"
# shellcheck source=../domain/relay_gate_clock.sh
source "$FACADE_SRC_DIR/domain/relay_gate_clock.sh"
# shellcheck source=../domain/slot_launch_plan.sh
source "$FACADE_SRC_DIR/domain/slot_launch_plan.sh"
# shellcheck source=../domain/slot_execution.sh
source "$FACADE_SRC_DIR/domain/slot_execution.sh"
# shellcheck source=../domain/operator_status_line.sh
source "$FACADE_SRC_DIR/domain/operator_status_line.sh"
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
# shellcheck source=../gateway/runner_process_adapter.sh
source "$FACADE_SRC_DIR/gateway/runner_process_adapter.sh"
# shellcheck source=../repository/run_state_repo.sh
source "$FACADE_SRC_DIR/repository/run_state_repo.sh"
# shellcheck source=../repository/job_runtime_config.sh
source "$FACADE_SRC_DIR/repository/job_runtime_config.sh"
# shellcheck source=../usecase/watch_run.sh
source "$FACADE_SRC_DIR/usecase/watch_run.sh"

# facade.sh と同じ引数から、番人が使う run_id・only・JOB_ID を読む(結果は ENTRYPOINT_*)
ENTRYPOINT_RUN_ID=""
ENTRYPOINT_ONLY=""
ENTRYPOINT_JOB_ID=""
entrypoint_read_arguments() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --run-id) ENTRYPOINT_RUN_ID="${2:-}" ;;
      --only) ENTRYPOINT_ONLY="${2:-}" ;;
      --*)
        shift
        continue
        ;;
      *)
        ENTRYPOINT_JOB_ID="$1"
        return 0
        ;;
    esac
    shift
    [ $# -eq 0 ] || shift
  done
}

# TERM / INT は停止の要求として usecase が扱う。HUP(端末の切断など)では止めない。
# どれも無視ではなく空の処理にする(無視の設定は子へ引き継がれ、実装のシグナルの受け方を変えてしまうため)
trap 'watch_run_on_stop_signal' TERM INT
trap : HUP PIPE

entrypoint_read_arguments "$@"
if [ -z "$ENTRYPOINT_RUN_ID" ] && slot_launch_job_id_is_valid "$ENTRYPOINT_JOB_ID" && watch_run_issue_run_id "$ENTRYPOINT_JOB_ID"; then
  ENTRYPOINT_RUN_ID="$SLOT_LAUNCH_RUN_ID"
  set -- --run-id "$ENTRYPOINT_RUN_ID" "$@"
fi
if [ -z "$ENTRYPOINT_ONLY" ]; then
  # 1 つのコンテナで検証を動かすと、本番の結果をすぐに返せないか、検証が途中で消えるため、検証を動かさない
  ENTRYPOINT_ONLY=foreground
  export RELAY_GATE_VERIFICATION=single-container
  set -- --only foreground "$@"
fi
watch_run "$RELAY_GATE_HOME/facade.sh" "$ENTRYPOINT_RUN_ID" "$ENTRYPOINT_ONLY" "$@"
exit $?
