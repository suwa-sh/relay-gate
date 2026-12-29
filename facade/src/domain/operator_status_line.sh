#!/usr/bin/env bash
# domain: 状態行(relay-gate の都合で foreground を終えるときに、標準エラーの最後に出す 1 行)。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.operator_status_line
# この層は I/O を持たない。

# shellcheck disable=SC2034  # usecase が使う定数
OPERATOR_STATUS_STOP_UNCONFIRMED="stop-unconfirmed"
OPERATOR_STATUS_ABORTED="aborted"
# shellcheck disable=SC2034  # usecase が使う定数
OPERATOR_STATUS_ERROR="error"
OPERATOR_STATUS_LINE=""

# 状態行を組み立てる。結果は OPERATOR_STATUS_LINE。
# rerun: 停止を確かめた中断だけ yes(そのまま再実行してよい)。ほかは check(業務処理が終わったかを運用者が確かめる)
# 引数: status(result-unknown | stop-unconfirmed | aborted | error) run_id(空なら `-`)
operator_status_line() {
  local rerun=check next=list-anomalies.sh
  if [ "$1" = "$OPERATOR_STATUS_ABORTED" ]; then
    rerun=yes
    next="rerun the scheduler job"
  fi
  # shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
  OPERATOR_STATUS_LINE="relay-gate: status=$1 rerun=$rerun run_id=${2:--} next: $next"
}
