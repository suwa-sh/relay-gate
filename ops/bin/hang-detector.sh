#!/usr/bin/env bash
# エントリポイント(cli-command-contract.yaml: hang-detector.sh。ジョブスケジューラなどが 5 分ごとに起動する)。
# 本体は src/presentation/hang-detector.sh。RELAY_GATE_HOME の既定は本スクリプトのディレクトリ。
set -euo pipefail
HANG_DETECTOR_BIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$HANG_DETECTOR_BIN_DIR}"
export RELAY_GATE_HOME
exec "$HANG_DETECTOR_BIN_DIR/../src/presentation/hang-detector.sh" "$@"
