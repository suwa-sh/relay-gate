#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: final-crosscheck-runner.sh。ジョブスケジューラの確報ジョブが起動する)。
# 本体は src/presentation/final-crosscheck-runner.sh。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
FINAL_RUNNER_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$FINAL_RUNNER_BIN_DIR}"
export RELAY_GATE_HOME
exec "$FINAL_RUNNER_BIN_DIR/../src/presentation/final-crosscheck-runner.sh" "$@"
