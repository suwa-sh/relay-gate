#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: hang-detect-trend.sh)。
# 本体は src/presentation/hang-detect-trend.sh。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
TREND_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$TREND_BIN_DIR}"
export RELAY_GATE_HOME
exec "$TREND_BIN_DIR/../src/presentation/hang-detect-trend.sh" "$@"
