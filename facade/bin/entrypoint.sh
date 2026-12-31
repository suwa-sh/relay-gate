#!/bin/sh
# コンテナの最初のプロセス(番人。cli-command-contract.yaml: entrypoint.sh)。relay-gate.sh がコンテナの --entrypoint に指定する。
# 本体は src/presentation/entrypoint.sh。業務処理のイメージに bash が無くても、同梱した bash を使えるように、ここは POSIX の sh で書く。
# relay-gate のコマンドを同梱した構成(tools/bin がある)だけ、PATH の先頭に同梱先を足し、元の値を RELAY_GATE_JOB_PATH に残す
# (実装を起動する直前に、gateway/implementation_process.sh が元へ戻す)。
set -eu
bin_dir="$(CDPATH='' cd -- "${0%/*}" && pwd)"
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$bin_dir}"
export RELAY_GATE_HOME
if [ -d "$bin_dir/../../tools/bin" ]; then
  RELAY_GATE_JOB_PATH="${PATH:-}"
  PATH="$(CDPATH='' cd -- "$bin_dir/../../tools/bin" && pwd)${PATH:+:$PATH}"
  export PATH RELAY_GATE_JOB_PATH
fi
exec "$bin_dir/../src/presentation/entrypoint.sh" "$@"
