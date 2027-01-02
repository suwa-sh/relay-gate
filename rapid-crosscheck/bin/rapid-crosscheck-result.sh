#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: rapid-crosscheck-result.sh。運用者が直接起動する)。
# 本体は src/presentation/rapid-crosscheck-result.sh。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
RAPID_RESULT_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$RAPID_RESULT_BIN_DIR}"
export RELAY_GATE_HOME
exec "$RAPID_RESULT_BIN_DIR/../src/presentation/rapid-crosscheck-result.sh" "$@"
