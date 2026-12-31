#!/usr/bin/env bash
# gateway: run ディレクトリの印のロック(receiver.lock / running.lock。flock の排他ロック)。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.running_lock
# ロックは、ファイル記述子を持つプロセスがすべて終わると外れる。渡す相手は呼び出し元が決める(ほかの子には閉じて渡す)。
# この層はメッセージを出さない。

# run_lock_acquire の結果(ロックを持つファイル記述子の番号。取れなければ空)
RUN_LOCK_FD=""

# ロックのファイルを作り、排他ロックを取る(待たない)
# 引数: file [content](ファイルに書く 1 行)
# 戻り値: 0 … 取った / 1 … 作れない・取れない・flock が無い
run_lock_acquire() {
  RUN_LOCK_FD=""
  { exec {RUN_LOCK_FD}>>"$1"; } 2>/dev/null || {
    RUN_LOCK_FD=""
    return 1
  }
  if ! flock -n -x "$RUN_LOCK_FD" 2>/dev/null; then
    exec {RUN_LOCK_FD}>&-
    RUN_LOCK_FD=""
    return 1
  fi
  if [ $# -ge 2 ]; then
    { printf '%s\n' "$2" >"$1"; } 2>/dev/null || true
  fi
}

# ロックが外れているか(持っているプロセスが 1 つも無いか)。調べるだけで、共有ロックをすぐに手放す
# 引数: file
# 戻り値: 0 … 外れている・ファイルが無い / 1 … まだ持たれている・確かめられない
run_lock_is_released() {
  if [ ! -e "$1" ]; then
    return 0
  fi
  flock -n -s "$1" true 2>/dev/null
}
