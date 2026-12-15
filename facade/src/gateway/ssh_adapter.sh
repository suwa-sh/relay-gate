#!/usr/bin/env bash
# gateway: SshAdapter(実装スクリプトの起動。SSH 実行と、host / user が null の slot のローカル実行)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/
#       spec.md「データフロー」gateway 行・「計算ルール一覧」(SSH コマンド)/ tier-facade.md「出力契約」(実行方式)「設定契約」/
#       _cross-cutting/api/cli-command-contract.yaml commands「$BLUE_RUNNER / $GREEN_RUNNER」standard_runner.ssh_launch /
#       credential_ref_usage、notes(ローカル実行の起動形式)、external_interfaces「SSH(実装スクリプトの実行)」
# 実装の stdout / stderr は呼び出し元が用意したファイルへそのまま流す(この層は内容に触れない。メッセージも出さない)。
# 実装の標準入力は閉じる(SSH は -n、ローカル実行は /dev/null)。

SSH_ADAPTER_COMMAND="ssh"

# ssh_adapter_run_remote / ssh_adapter_run_local の結果(起動したコマンドの終了コード)
SSH_ADAPTER_EXIT_CODE=""

# ssh を起動できるか(PATH にあるか)
ssh_adapter_is_available() {
  command -v "$SSH_ADAPTER_COMMAND" >/dev/null 2>&1
}

# SSH 実行: `ssh -n -o BatchMode=yes <user>@<host> '<remote_command>'`。付けるオプションはこの 2 つだけで、
# 鍵・ポート・踏み台などの接続の設定は runner のプロセスユーザーの SSH 設定に任せる(credential_ref は使わない)
# 引数: stdout_file stderr_file user host remote_command(接続先のシェルへ渡す 1 つの文字列)
# 結果: SSH_ADAPTER_EXIT_CODE(ssh の終了コード。リモートの実装の終了コード、または ssh 自身の失敗の 255)
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
ssh_adapter_run_remote() {
  local status=0
  "$SSH_ADAPTER_COMMAND" -n -o BatchMode=yes "$3@$4" "$5" >"$1" 2>"$2" </dev/null || status=$?
  SSH_ADAPTER_EXIT_CODE="$status"
}

# ローカル実行: SSH せず、runner のプロセスユーザーで `cd <work_dir> && <script> <arg...>` を直接起動する。
# サブシェルの中で作業ディレクトリを移してから実装に置き換わる(runner 自身の作業ディレクトリは変えない)
# 引数: stdout_file stderr_file work_dir script [arg...]
# 結果: SSH_ADAPTER_EXIT_CODE(実装の終了コード。cd できない・起動できないときはシェルの終了コード 1 / 126 / 127)
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
ssh_adapter_run_local() {
  local stdout_file="$1" stderr_file="$2" work_dir="$3" script="$4" status=0
  shift 4
  (CDPATH='' cd -- "$work_dir" && exec "$script" "$@") >"$stdout_file" 2>"$stderr_file" </dev/null || status=$?
  SSH_ADAPTER_EXIT_CODE="$status"
}
