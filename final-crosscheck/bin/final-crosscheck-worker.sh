#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: final-crosscheck-worker.sh。ジョブスケジューラなどの定期起動(--once)、または常駐)。
# 本体は src/presentation/final-crosscheck-worker.sh。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
FINAL_WORKER_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$FINAL_WORKER_BIN_DIR}"
export RELAY_GATE_HOME
exec "$FINAL_WORKER_BIN_DIR/../src/presentation/final-crosscheck-worker.sh" "$@"
