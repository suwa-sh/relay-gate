#!/usr/bin/env bash
# gateway: 複数の接続先へ同時に接続し、それぞれの答えを受け取る。
# 仕様: _cross-cutting/api/cli-command-contract.yaml commands[list-anomalies.sh].notes(接続先ごとに 1 回、同時に 8 まで、
#       BatchMode=yes と ConnectTimeout=5、全体で 10 秒。値は仮置き)・shared_rules.hang_alert.foreground_kinds.follow_up
#       (見回りは ConnectTimeout=30、全体で 60 秒)。時間の値は usecase が書き換えられる
# 鍵・ポート・踏み台などの接続の設定は、起動したユーザーの SSH 設定に任せる。一時ファイルを作らない。この層はメッセージを出さない。
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

SSH_PROBE_CONNECT_TIMEOUT_SEC=5
SSH_PROBE_PARALLEL=8
SSH_PROBE_LIMIT_SEC=10

# ssh_probe_run の入力(同じ添字): 接続先 `<user>@<host>` と、接続先のコマンドの標準入力に渡す文字列
SSH_PROBE_TARGETS=()
SSH_PROBE_INPUTS=()
# ssh_probe_run の結果(同じ添字): 標準出力と、失敗の理由(connect … つながらない / limit … 時間切れ / 空 … つながった)
SSH_PROBE_OUTPUTS=()
SSH_PROBE_REASONS=()

# 接続先に聞く 1 行を加える。同じ接続先の分は 1 つにまとめる。加えた接続先の添字は SSH_PROBE_INDEX
# 引数: target line
SSH_PROBE_INDEX=""
ssh_probe_add() {
  for SSH_PROBE_INDEX in ${SSH_PROBE_TARGETS[@]+"${!SSH_PROBE_TARGETS[@]}"}; do
    if [ "${SSH_PROBE_TARGETS[SSH_PROBE_INDEX]}" = "$1" ]; then
      SSH_PROBE_INPUTS[SSH_PROBE_INDEX]+="$2"$'\n'
      return 0
    fi
  done
  SSH_PROBE_INDEX="${#SSH_PROBE_TARGETS[@]}"
  SSH_PROBE_TARGETS+=("$1")
  SSH_PROBE_INPUTS+=("$2"$'\n')
}

# 1 つの接続先へ接続し、出力の最後に ssh の終了コードの行を足す
# 引数: limit_sec target input remote_command
ssh_probe_connect() {
  local status=0
  timeout -k 1 "$1" ssh -o BatchMode=yes -o "ConnectTimeout=$SSH_PROBE_CONNECT_TIMEOUT_SEC" "$2" "$4" < <(printf '%s' "$3") 2>/dev/null || status=$?
  printf '\nrelay-gate-ssh-exit=%s\n' "$status"
}

# ssh の終了コードから、失敗の理由を決める
# 引数: index
ssh_probe_finish() {
  local status="${SSH_PROBE_OUTPUTS[$1]##*relay-gate-ssh-exit=}"
  case "${status%$'\n'}" in
    0) SSH_PROBE_REASONS[$1]="" ;;
    124 | 137) SSH_PROBE_REASONS[$1]=limit ;;
    *) SSH_PROBE_REASONS[$1]=connect ;;
  esac
}

# すべての接続先で同じコマンドを動かし、答えを集める
# 引数: remote_command
ssh_probe_run() {
  local LC_ALL=C deadline=$((SECONDS + SSH_PROBE_LIMIT_SEC)) next=0 index fd chunk status
  local -a active=() rest=() fds=()
  SSH_PROBE_OUTPUTS=()
  SSH_PROBE_REASONS=()
  while [ "$next" -lt "${#SSH_PROBE_TARGETS[@]}" ] || [ "${#active[@]}" -gt 0 ]; do
    while [ "$next" -lt "${#SSH_PROBE_TARGETS[@]}" ] && [ "${#active[@]}" -lt "$SSH_PROBE_PARALLEL" ]; do
      SSH_PROBE_OUTPUTS[next]=""
      SSH_PROBE_REASONS[next]=limit
      if [ "$SECONDS" -lt "$deadline" ]; then
        exec {fd}< <(ssh_probe_connect "$((deadline - SECONDS))" "${SSH_PROBE_TARGETS[next]}" "${SSH_PROBE_INPUTS[next]}" "$1")
        fds[next]="$fd"
        active+=("$next")
      fi
      next=$((next + 1))
    done
    rest=()
    for index in ${active[@]+"${active[@]}"}; do
      fd="${fds[index]}"
      chunk=""
      status=0
      # 届いた分だけ受け取る(時間切れは 128 より大きい値、終わりは 1)
      IFS= read -r -d '' -t 0.05 -u "$fd" chunk || status=$?
      SSH_PROBE_OUTPUTS[index]+="$chunk"
      if [ "$status" -eq 1 ]; then
        exec {fd}<&-
        ssh_probe_finish "$index"
      elif [ "$SECONDS" -gt $((deadline + 2)) ]; then
        # ssh の子が出力を持ち続けていても、打ち切りの時間を過ぎたら待たない
        exec {fd}<&-
      else
        rest+=("$index")
      fi
    done
    active=(${rest[@]+"${rest[@]}"})
  done
}
