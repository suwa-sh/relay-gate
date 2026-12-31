#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: housekeep.sh。ジョブスケジューラなどが 1 日 1 回起動する)。
# 本体は src/presentation/housekeep.sh。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
HOUSEKEEP_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$HOUSEKEEP_BIN_DIR}"
export RELAY_GATE_HOME
exec "$HOUSEKEEP_BIN_DIR/../src/presentation/housekeep.sh" "$@"
