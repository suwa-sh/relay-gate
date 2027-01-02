#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: run-lineage.sh)。
# 本体は src/presentation/run-lineage.sh。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
LINEAGE_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$LINEAGE_BIN_DIR}"
export RELAY_GATE_HOME
exec "$LINEAGE_BIN_DIR/../src/presentation/run-lineage.sh" "$@"
