#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: abort-rapid-crosscheck.sh)。
# 本体は src/presentation/abort.sh(4 つの中止のコマンドに共通)。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
ABORT_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$ABORT_BIN_DIR}"
export RELAY_GATE_HOME
exec "$ABORT_BIN_DIR/../src/presentation/abort.sh" rapid-crosscheck "$@"
