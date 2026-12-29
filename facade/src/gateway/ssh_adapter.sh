#!/usr/bin/env bash
# gateway: SshAdapter(実装スクリプトの起動。SSH 実行と、host / user が null の slot のローカル実行)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/
#       spec.md「データフロー」gateway 行・「計算ルール一覧」(SSH コマンド)/ tier-facade.md「出力契約」(実行方式)「設定契約」/
#       _cross-cutting/api/cli-command-contract.yaml commands「$BLUE_RUNNER / $GREEN_RUNNER」standard_runner.ssh_launch /
#       credential_ref_usage、notes(ローカル実行の起動形式)、external_interfaces「SSH(実装スクリプトの実行)」
# 実装の stdout / stderr は呼び出し元が用意したファイルへそのまま流す(この層は内容に触れない。メッセージも出さない)。
# 実装の標準入力は閉じる(SSH は -n、ローカル実行は /dev/null)。

SSH_ADAPTER_COMMAND="ssh"

# ssh を起動できるか(PATH にあるか)
ssh_adapter_is_available() {
  command -v "$SSH_ADAPTER_COMMAND" >/dev/null 2>&1
}

# 接続のオプション(付けるのはこれだけ)。鍵・ポート・踏み台などの接続の設定は runner のプロセスユーザーの SSH 設定に任せる
# (credential_ref は使わない)
SSH_ADAPTER_OPTIONS=(-n -o BatchMode=yes -o ConnectTimeout=30 -o ServerAliveInterval=15 -o ServerAliveCountMax=4)

# SSH 実行の起動引数を組み立てる: `ssh <オプション> <user>@<host> '<remote_command>'`。
# 結果は SSH_ADAPTER_ARGV(実装の起動と待ちは gateway/implementation_process.sh)
# 引数: user host remote_command(接続先のシェルへ渡す 1 つの文字列)
SSH_ADAPTER_ARGV=()
ssh_adapter_build_argv() {
  # shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
  SSH_ADAPTER_ARGV=("$SSH_ADAPTER_COMMAND" "${SSH_ADAPTER_OPTIONS[@]}" "$1@$2" "$3")
}

# relay-gate 自身の用事(記録の置き場の確認・停止・片づけ)で短く接続し、標準出力を受け取る。
# running.lock などのファイル記述子は渡さない
# 引数: limit_sec(0 なら打ち切らない) stderr_file user host remote_command
# 戻り値: ssh の終了コード(打ち切ったときは 124 か 137)。標準出力は SSH_ADAPTER_OUTPUT
SSH_ADAPTER_OUTPUT=""
ssh_adapter_run() {
  local limit="$1" stderr_file="$2" lock_fd="${RELAY_GATE_RUNNING_LOCK_FD:-}"
  ssh_adapter_build_argv "$3" "$4" "$5"
  # shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
  SSH_ADAPTER_OUTPUT="$(
    if [ -n "$lock_fd" ]; then
      exec {lock_fd}>&-
    fi
    exec timeout -k 2 "$limit" "${SSH_ADAPTER_ARGV[@]}" 2>"$stderr_file"
  )"
}

# ssh の標準出力に、指定した行があるか(接続先のログインの案内などの行は無視する)
# 引数: line
ssh_adapter_output_has() {
  [[ $'\n'"$SSH_ADAPTER_OUTPUT"$'\n' == *$'\n'"$1"$'\n'* ]]
}
