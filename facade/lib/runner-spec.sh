# shellcheck shell=bash source-path=SCRIPTDIR
# 共通ライブラリ「execution-spec 保存」の入口。標準の slot runner と自作の runner が source する
# (呼び方の正本は cli-command-contract.yaml commands「$BLUE_RUNNER / $GREEN_RUNNER」の standard_runner.runner_spec_library)。
# 解決のライブラリ(lib/runner-resolve.sh と同じ関数)が未読み込みなら一緒に読み込み、読み込み済みなら読み直さない。
# 本体は配置ディレクトリの src/usecase/runner_spec.sh。source した側のシェルの設定(set / trap)を変えず、何も出力しない。
# shellcheck source=../src/usecase/runner_spec.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../src/usecase/runner_spec.sh"
