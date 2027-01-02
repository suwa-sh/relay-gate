#!/usr/bin/env bash
# gateway: 手元で動かした実装が、いま動いているか。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.local_record.alive_check・shared_rules.running_lock
# 依存: gateway/implementation_process.sh
# 調べるだけで、シグナルを送らない。結果は LOCAL_PROCESS_STATE(running / stopped / unknown)。この層はメッセージを出さない。
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

LOCAL_PROCESS_STATE=""

# foreground: 実装を包むシェルが running.lock を持ち続ける。待たずに共有ロックを試して、すぐに放す
# 引数: lock_file
local_process_check_lock() {
  local status=0
  flock -n -s "$1" true 2>/dev/null || status=$?
  case "$status" in
    0) LOCAL_PROCESS_STATE=stopped ;;
    1) LOCAL_PROCESS_STATE=running ;;
    *) LOCAL_PROCESS_STATE=unknown ;;
  esac
}

# 実装の記録(impl-process.txt)の番号で調べる
# 引数: role_dir
local_process_check_record() {
  local pid="" start="" host="" boot="" namespace="" now_host="" now_boot="" now_namespace="" status=0
  LOCAL_PROCESS_STATE=unknown
  { read -r pid start host boot namespace _ <"$1/impl-process.txt"; } 2>/dev/null || return 0
  { read -r now_host </proc/sys/kernel/hostname && read -r now_boot </proc/sys/kernel/random/boot_id; } 2>/dev/null || return 0
  if [[ ! "$pid" =~ ^[1-9][0-9]*$ ]] || [ "$pid" -le 1 ] || [ "$host" != "$now_host" ]; then
    return 0
  fi
  if [ "$boot" != "$now_boot" ]; then
    # 同じホストの再起動で消えた
    LOCAL_PROCESS_STATE=stopped
    return 0
  fi
  now_namespace="$(readlink /proc/self/ns/pid 2>/dev/null)" || return 0
  if [ "$namespace" != "$now_namespace" ]; then
    return 0
  fi
  implementation_process_group_is_alive "$pid" "$start" || status=$?
  case "$status" in
    0) LOCAL_PROCESS_STATE=running ;;
    1) LOCAL_PROCESS_STATE=stopped ;;
  esac
}

# その run の role の runner が、このホスト(コンテナ)で動いているか(自分が起動していない runner を、runner IF の引数で見分ける)
# (facade/src/gateway/runner_process_adapter.sh と同じ関数。同じであることは test/domain/shared_copies.bats が確かめる)
# 引数: run_id role
runner_process_adapter_run_is_active() {
  local stat args table
  table="$(ps -e -ww -o stat= -o args= 2>/dev/null)" || return 1
  while read -r stat args; do
    if [[ "$stat" != Z* && "$args" == *" --run-id $1 --job-id "*" --role $2 --mode "* ]]; then
      return 0
    fi
  done <<<"$table"
  return 1
}
