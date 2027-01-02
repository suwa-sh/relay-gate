#!/usr/bin/env bash
# repository: RunStateRepository(run ディレクトリの印のファイル。Runner Result の 3 ファイル以外)。
# 仕様: _cross-cutting/api/cli-command-contract.yaml artifact_layout.tree(outcome.txt / stop-requested.txt / skipped.txt /
#       aborted.txt / impl-exitcode.txt / received.txt / comparison-skipped.txt / waiting.txt / predecessors.txt / running.lock / receiver.lock)
# 書き込みは一時ファイルから rename で公開する。この層はメッセージを出さない。
# 依存: domain/slot_execution.sh, domain/relay_gate_clock.sh, gateway/filesystem_adapter.sh

# shellcheck disable=SC2034  # ほかの層が読む
RUN_STATE_RUNNING_LOCK_FILE="running.lock"
# shellcheck disable=SC2034  # ほかの層が読む
RUN_STATE_RECEIVER_LOCK_FILE="receiver.lock"
RUN_STATE_STOP_REQUESTED_FILE="stop-requested.txt"
RUN_STATE_SKIPPED_FILE="skipped.txt"
# shellcheck disable=SC2034  # ほかの層が読む
RUN_STATE_RECEIVED_FILE="received.txt"
# 検証の受け持ちが、中継の成功を確かめる印
RUN_STATE_RELAYED_FILE="relayed.txt"
RUN_STATE_COMPARISON_SKIPPED_FILE="comparison-skipped.txt"
# 前の実行の検証側を待ち始めた印と、成功しなかった前の実行の一覧(動かした後も残す)
# shellcheck disable=SC2034  # ほかの層が読む
RUN_STATE_WAITING_FILE="waiting.txt"
# shellcheck disable=SC2034  # ほかの層が読む
RUN_STATE_PREDECESSORS_FILE="predecessors.txt"

# 日時 1 行(UTC、Z 付き。started-at.txt と同じ形)のファイルを公開する。既にあれば書き直さない
# 引数: file
run_state_repo_publish_time() {
  if [ -e "$1" ]; then
    return 0
  fi
  relay_gate_clock_now
  relay_gate_clock_format_utc "$RELAY_GATE_CLOCK_EPOCH"
  filesystem_adapter_publish_file "$1" "$RELAY_GATE_CLOCK_TEXT"
}

# 停止の要求を role ごとに書く(role ディレクトリが無い role は飛ばす)
# 引数: run_dir role...
run_state_repo_request_stop() {
  local run_dir="$1" role
  shift
  for role in "$@"; do
    if [ -d "$run_dir/$role" ]; then
      run_state_repo_publish_time "$run_dir/$role/$RUN_STATE_STOP_REQUESTED_FILE" || true
    fi
  done
}

# 停止の要求があるか
# 引数: role_dir
run_state_repo_stop_is_requested() {
  [ -e "$1/$RUN_STATE_STOP_REQUESTED_FILE" ]
}

# background を起動しなかった理由を残す(既にあれば書き直さない)
# 引数: role_dir reason
run_state_repo_mark_skipped() {
  if [ -e "$1/$RUN_STATE_SKIPPED_FILE" ]; then
    return 0
  fi
  filesystem_adapter_publish_file "$1/$RUN_STATE_SKIPPED_FILE" "reason=$2"
}

# この回の比較を行わない理由を残す
# 引数: run_dir reason
run_state_repo_mark_comparison_skipped() {
  filesystem_adapter_publish_file "$1/$RUN_STATE_COMPARISON_SKIPPED_FILE" "reason=$2"
}

# run_state_repo_read_outcome の結果(result-unknown | stop-unconfirmed。無い・読めない・ほかの値なら空)
RUN_STATE_OUTCOME=""

# outcome.txt を読む
# 引数: role_dir
run_state_repo_read_outcome() {
  local value=""
  RUN_STATE_OUTCOME=""
  { IFS= read -r value <"$1/$FILESYSTEM_ADAPTER_OUTCOME_FILE"; } 2>/dev/null || true
  if slot_execution_outcome_is_valid "$value"; then
    # shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
    RUN_STATE_OUTCOME="$value"
  fi
}

# relay-gate の都合の状態と終了コード 6 を公開する(outcome.txt を exitcode.txt より先に。出力は保存できた分を確定名へ移す)
# 引数: role_dir outcome
run_state_repo_publish_outcome() {
  filesystem_adapter_publish_file "$1/$FILESYSTEM_ADAPTER_OUTCOME_FILE" "$2" || return 1
  run_state_repo_settle_logs "$1" || return 1
  filesystem_adapter_publish_file "$1/$FILESYSTEM_ADAPTER_EXITCODE_FILE" "$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
}

# 停止を確かめた印(aborted.txt)を公開する。出力は、止まるまでの分を確定名へ移す(exitcode.txt は書かない)
# 引数: role_dir
run_state_repo_publish_aborted() {
  run_state_repo_settle_logs "$1" || return 1
  run_state_repo_publish_time "$1/$FILESYSTEM_ADAPTER_ABORTED_FILE"
}

# 終了の記録から結果を復旧してよいか: 両方のログに、確定名か一時ファイルの通常のファイルがあること。
# 欠けたログを空で補って成功と見せない(契約 shared_rules.result_settlement は一時ファイルを確定名へ移すだけ)
# 引数: role_dir
run_state_repo_logs_are_recoverable() {
  local name
  for name in "$FILESYSTEM_ADAPTER_STDOUT_FILE" "$FILESYSTEM_ADAPTER_STDERR_FILE"; do
    [ -f "$1/$name$FILESYSTEM_ADAPTER_TMP_SUFFIX" ] || [ -f "$1/$name" ] || return 1
  done
}

# 保存できた分の出力を確定名へ移す。確定名も一時ファイルも無ければ、空のファイルを公開する
# 引数: role_dir
run_state_repo_settle_logs() {
  local name
  for name in "$FILESYSTEM_ADAPTER_STDOUT_FILE" "$FILESYSTEM_ADAPTER_STDERR_FILE"; do
    if [ -e "$1/$name$FILESYSTEM_ADAPTER_TMP_SUFFIX" ]; then
      filesystem_adapter_publish_tmp "$1/$name" || return 1
    elif [ ! -e "$1/$name" ]; then
      filesystem_adapter_publish_file "$1/$name" || return 1
    fi
  done
}
