#!/usr/bin/env bash
# gateway: 任意の通知コマンドの起動。
# 仕様: _cross-cutting/api/cli-command-contract.yaml config_files の hang-detector.env NOTIFY_COMMAND
#       (引数の無い絶対パス 1 つ。標準入力に渡して 1 回起動し、上限 30 秒。再送しない)
# 通知コマンドの出力は捨てる(hang-detector.sh の標準出力と標準エラーの形を変えない)。この層はメッセージを出さない。
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

NOTIFY_COMMAND_LIMIT_SEC=30

# 引数: command 標準入力に渡す行...
# 戻り値: 常に 0。終了コードは NOTIFY_COMMAND_EXIT_CODE(時間切れは 124 か 137)
NOTIFY_COMMAND_EXIT_CODE=0
notify_command_run() {
  local command="$1" input
  shift
  printf -v input '%s\n' "$@"
  NOTIFY_COMMAND_EXIT_CODE=0
  timeout -k 5 "$NOTIFY_COMMAND_LIMIT_SEC" "$command" <<<"${input%$'\n'}" >/dev/null 2>&1 || NOTIFY_COMMAND_EXIT_CODE=$?
}
