#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: background-rerun.sh)。
# 本体は src/presentation/background-rerun.sh。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
RERUN_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$RERUN_BIN_DIR}"
export RELAY_GATE_HOME
exec "$RERUN_BIN_DIR/../src/presentation/background-rerun.sh" "$@"
