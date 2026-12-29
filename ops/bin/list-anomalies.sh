#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: list-anomalies.sh。運用者が直接起動する)。
# 本体は src/presentation/list-anomalies.sh。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
LIST_ANOMALIES_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$LIST_ANOMALIES_BIN_DIR}"
export RELAY_GATE_HOME
exec "$LIST_ANOMALIES_BIN_DIR/../src/presentation/list-anomalies.sh" "$@"
