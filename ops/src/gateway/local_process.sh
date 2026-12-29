#!/usr/bin/env bash
# gateway: 手元で動かした実装が、いま動いているか。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.local_record.alive_check・shared_rules.running_lock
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

# facade/src/gateway/implementation_process.sh と同じ関数(ティアは互いのシェルファイルを読み込まない。arch CTR-007。
# 同じであることは test/domain/shared_copies.bats が確かめる)
# プロセスグループに、終了していないプロセスが残っているか。先頭のプロセスが残っているのに開始時刻が違えば、番号の使い回しとみなす
# 引数: group [start_time]
# 戻り値: 0 … 残っている / 1 … 1 つも残っていない / 2 … 調べられない
implementation_process_group_is_alive() {
  local group="$1" start="${2:-}" table line stat found=false
  local -a fields
  table="$(ps -e -o pgid= -o stat= 2>/dev/null)" || return 2
  while read -r line stat; do
    if [ "$line" = "$group" ] && [ "${stat:0:1}" != Z ]; then
      found=true
      break
    fi
  done <<<"$table"
  if [ "$found" = false ]; then
    return 1
  fi
  if [ -n "$start" ] && { read -r line <"/proc/$group/stat"; } 2>/dev/null; then
    # comm(2 番目)は空白や括弧を含みうるため、最後の `)` より後ろだけを数える(開始時刻は全体の 22 番目)
    read -r -a fields <<<"${line##*) }"
    if [ "${fields[19]:-}" != "$start" ]; then
      return 1
    fi
  fi
  return 0
}
