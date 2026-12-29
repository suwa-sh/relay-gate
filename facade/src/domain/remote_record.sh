#!/usr/bin/env bash
# domain: SSH 先に残す実装の記録(番号と終了コード)を扱う、接続先のシェルへ渡す文字列の組み立て。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.remote_record(directory / launch_form / prepare_form / alive_check /
#       cleanup)・stop_processing.steps
# 接続先のシェルが解釈する。使うのは POSIX のシェルと launch_form に挙げたコマンドだけ。この層は I/O を持たない。
# 依存: domain/slot_execution.sh(引用の規則)

# 組み立てた文字列(どの関数も同じ変数に載せる)
REMOTE_RECORD_COMMAND=""

# 記録を残せる接続先かの答え(prepare_form の出力の行)と、停止の答え(stop_form の出力の行)
# shellcheck disable=SC2034  # usecase が使う定数
REMOTE_RECORD_LINE_YES="relay-gate-record=yes"
# shellcheck disable=SC2034  # usecase が使う定数
REMOTE_RECORD_LINE_EXISTS="relay-gate-record=exists"
# shellcheck disable=SC2034  # usecase が使う定数
REMOTE_RECORD_LINE_STOPPED="relay-gate-stop=stopped"

# 実装を包むシェル($0 = 記録のディレクトリ、引数 = 実装と引数)
# shellcheck disable=SC2016  # 接続先のシェルで展開する
REMOTE_RECORD_WRAPPER='trap : HUP INT TERM; (umask 077; echo "$$ $(cut -d" " -f22 /proc/$$/stat) $(cat /proc/sys/kernel/random/boot_id)" > "$0/pid.tmp") && mv "$0/pid.tmp" "$0/pid"; "$@"; rc=$?; echo $rc > "$0/exitcode.tmp" && mv "$0/exitcode.tmp" "$0/exitcode"; exit $rc'

# 止めて、プロセスグループに 1 つも残っていないことを確かめる($0 = 記録のディレクトリ、$1 = TERM の後に待つ秒数)。
# 起動の直後は番号がまだ書かれていないことがあるので、少し待つ。確かめられなければ unconfirmed
# shellcheck disable=SC2016  # 接続先のシェルで展開する
REMOTE_RECORD_STOP_SCRIPT='say() { echo "relay-gate-stop=$1"; exit 0; }
i=0
while [ ! -s "$0/pid" ] && [ $i -lt 5 ]; do sleep 1; i=$((i + 1)); done
[ -s "$0/pid" ] || say unconfirmed
read -r p s b < "$0/pid"
case "$p" in "" | *[!0-9]* | 0* | 1) say unconfirmed ;; esac
alive() {
  now=$(cat /proc/sys/kernel/random/boot_id) || return 2
  [ "$now" = "$b" ] || return 1
  table=$(ps -e -o pgid= -o stat=) && [ -n "$table" ] || return 2
  echo "$table" | while read -r g t; do if [ "$g" = "$p" ]; then case "$t" in Z*) ;; *) exit 9 ;; esac; fi; done
  [ $? -eq 9 ] || return 1
  now=$(cut -d" " -f22 "/proc/$p/stat" 2> /dev/null) || return 0
  [ "$now" = "$s" ] || return 1
}
check() { alive; case $? in 1) say stopped ;; 2) say unconfirmed ;; esac; }
check
kill -TERM -"$p"
i=0
while [ $i -lt "$1" ]; do sleep 1; check; i=$((i + 1)); done
kill -KILL -"$p"
i=0
while [ $i -lt 5 ]; do sleep 1; check; i=$((i + 1)); done
say unconfirmed'

# 記録のディレクトリを `d` に入れる部分
# 引数: run_id role
REMOTE_RECORD_DIRECTORY=""
remote_record_directory() {
  local run_id="$1"
  if [[ "$run_id" =~ ^[A-Za-z0-9_.-]+$ ]]; then
    REMOTE_RECORD_DIRECTORY="d=\"\$HOME/.relay-gate/$run_id/$2\""
    return 0
  fi
  # 契約の形でない run_id(runner を直接起動したとき)は、接続先のシェルに解釈させない
  slot_execution_shell_quote "$run_id"
  REMOTE_RECORD_DIRECTORY="d=\"\$HOME/.relay-gate/\"$SLOT_EXECUTION_SHELL_WORD/$2"
}

# 記録の置き場を用意し、記録を残せる接続先かを答える形(prepare_form)
# 引数: run_id role
remote_record_prepare_form() {
  remote_record_directory "$1" "$2"
  # shellcheck disable=SC2016  # 接続先のシェルで展開する
  REMOTE_RECORD_COMMAND="$REMOTE_RECORD_DIRECTORY"'; if [ -e "$d/pid" ]; then echo relay-gate-record=exists; elif (umask 077; mkdir -p "$d" && : > "$d/pid.tmp") && setsid -w true && test -r /proc/$$/stat && test -r /proc/sys/kernel/random/boot_id; then echo relay-gate-record=yes; else echo relay-gate-record=no; fi'
}

# 実装を包んで起動する形(launch_form)
# 引数: run_id role work_dir script [arg...]
remote_record_launch_form() {
  local wrapper
  remote_record_directory "$1" "$2"
  slot_execution_shell_quote "$REMOTE_RECORD_WRAPPER"
  wrapper="$SLOT_EXECUTION_SHELL_WORD"
  shift 2
  slot_execution_shell_word "$1"
  REMOTE_RECORD_COMMAND="$REMOTE_RECORD_DIRECTORY; cd $SLOT_EXECUTION_SHELL_WORD && exec setsid -w sh -c $wrapper \"\$d\""
  slot_execution_shell_word "$2"
  REMOTE_RECORD_COMMAND+=" $SLOT_EXECUTION_SHELL_WORD"
  shift 2
  local argument
  for argument in "$@"; do
    slot_execution_shell_quote "$argument"
    REMOTE_RECORD_COMMAND+=" $SLOT_EXECUTION_SHELL_WORD"
  done
}

# 実装を止めて、止まったかを答える形
# 引数: run_id role stop_timeout_sec
remote_record_stop_form() {
  remote_record_directory "$1" "$2"
  slot_execution_shell_quote "$REMOTE_RECORD_STOP_SCRIPT"
  REMOTE_RECORD_COMMAND="$REMOTE_RECORD_DIRECTORY; exec sh -c $SLOT_EXECUTION_SHELL_WORD \"\$d\" $3"
}

# 記録を消す形(自分が作ったファイルと、空になったディレクトリだけ)
# 引数: run_id role
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
remote_record_cleanup_form() {
  remote_record_directory "$1" "$2"
  # shellcheck disable=SC2016  # 接続先のシェルで展開する
  REMOTE_RECORD_COMMAND="$REMOTE_RECORD_DIRECTORY"'; rm -f "$d/pid" "$d/pid.tmp" "$d/exitcode" "$d/exitcode.tmp" && rmdir "$d" && { rmdir "${d%/*}" 2> /dev/null || :; }'
}
