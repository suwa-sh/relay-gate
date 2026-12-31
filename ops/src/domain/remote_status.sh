#!/usr/bin/env bash
# domain: SSH 先に残した実装の記録(pid / exitcode)を、1 回の接続でまとめて読むための、接続先のシェルへ渡す文字列と答えの読み方。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.remote_record(directory / alive_check)・commands[list-anomalies.sh].notes
# 接続先で使うのは POSIX のシェルと remote_record.launch_form に挙げたコマンドだけ。記録を変えず、シグナルも送らない。
# この層は I/O を持たない。
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 標準入力の `<run_id> <role>` を 1 行ずつ読み、`relay-gate-state=<run_id>/<role> <状態> <終了コード|->` を返す(単一引用符を使わない)。
# プロセスの表を先に取り、exitcode を後で読む(その間に終わった実装は、終了コードの記録で分かる)
# shellcheck disable=SC2016  # 接続先のシェルで展開する
REMOTE_STATUS_SCRIPT='echo
boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
table=$(ps -e -o pgid= -o stat= 2>/dev/null)
while read -r run role; do
  d="$HOME/.relay-gate/$run/$role"
  state=unknown code=- p= s= b= c=
  [ -r "$d/pid" ] && read -r p s b <"$d/pid"
  case "$p" in "" | *[!0-9]* | 0* | 1) p= ;; esac
  if [ -n "$p" ] && [ -n "$boot" ] && [ -n "$table" ]; then
    state=stopped
    if [ "$b" = "$boot" ]; then
      echo "$table" | while read -r g t; do if [ "$g" = "$p" ]; then case "$t" in Z*) ;; *) exit 9 ;; esac; fi; done
      if [ $? -eq 9 ]; then
        now=$(cut -d" " -f22 "/proc/$p/stat" 2>/dev/null)
        if [ -z "$now" ] || [ "$now" = "$s" ]; then state=running; fi
      fi
    fi
  fi
  [ -r "$d/exitcode" ] && read -r c <"$d/exitcode"
  case "$c" in "" | *[!0-9]*) ;; *) state=stopped code=$c ;; esac
  echo "relay-gate-state=$run/$role $state $code"
done'
REMOTE_STATUS_COMMAND="exec sh -c '$REMOTE_STATUS_SCRIPT'"

# 接続先の答え。添字は `<run_id>/<role>`、値は `<状態> <終了コード|->`
declare -gA REMOTE_STATUS=()

# 接続先の標準出力から答えの行を取り込む(ログインの案内などの行は無視する)
# 引数: output
remote_status_collect() {
  local LC_ALL=C line
  while IFS= read -r line; do
    if [[ "$line" =~ ^relay-gate-state=([^ ]+)\ (running|stopped|unknown)\ ([0-9]{1,3}|-)$ ]]; then
      REMOTE_STATUS["${BASH_REMATCH[1]}"]="${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"
    fi
  done <<<"$1"
}
