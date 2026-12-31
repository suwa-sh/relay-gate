#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: rapid-crosscheck-runner.sh。完了通知として、slot runner と検証の受け持ちが起動する)。
# 本体は src/presentation/rapid-crosscheck-runner.sh。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
RAPID_RUNNER_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$RAPID_RUNNER_BIN_DIR}"
export RELAY_GATE_HOME
exec "$RAPID_RUNNER_BIN_DIR/../src/presentation/rapid-crosscheck-runner.sh" "$@"
