#!/usr/bin/env bash
# domain: SlotExecution(slot 実行。RUNNING → SUCCEEDED / FAILED)の純粋関数。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/
#       spec.md「分岐条件一覧」(Runner Result 完備条件 / slot 実行の状態導出規則 / リラン由来 run の終端 / 引数連結規則)
#       「計算ルール一覧」(状態導出 / runner 終了コード / SSH コマンド / リラン由来判定)/
#       _cross-cutting/api/cli-command-contract.yaml shared_rules.exitcode_to_status、external_interfaces「SSH(実装スクリプトの実行)」
# この層は I/O を持たない。結果はグローバル変数で返す(サブシェルを使わない)。

SLOT_EXECUTION_STATUS_RUNNING="RUNNING"
SLOT_EXECUTION_STATUS_SUCCEEDED="SUCCEEDED"
SLOT_EXECUTION_STATUS_FAILED="FAILED"
SLOT_EXECUTION_STATUS_ABORTED="ABORTED"
SLOT_EXECUTION_MODE_BACKGROUND="background"
# ssh 自身の失敗の終了コード(接続・認証の失敗)。実行エラー 6 に読み替える(計算ルール「runner 終了コード」。仮採用)
SLOT_EXECUTION_SSH_OWN_FAILURE=255
# shellcheck disable=SC2034  # usecase が読む定数
SLOT_EXECUTION_EXIT_EXECUTION_ERROR=6

# judge_slot_status の結果
SLOT_EXECUTION_STATUS=""

# outcome.txt の値(relay-gate の都合で終わったときの状態。契約 artifact_layout)
SLOT_EXECUTION_OUTCOME_RESULT_UNKNOWN="result-unknown"
SLOT_EXECUTION_OUTCOME_STOP_UNCONFIRMED="stop-unconfirmed"

# outcome.txt の値が、結果不明か停止未確認か
# 引数: outcome
slot_execution_outcome_is_valid() {
  [ "$1" = "$SLOT_EXECUTION_OUTCOME_RESULT_UNKNOWN" ] || [ "$1" = "$SLOT_EXECUTION_OUTCOME_STOP_UNCONFIRMED" ]
}

# 条件「slot 実行の状態導出規則」: 結果不明・停止未確認(outcome.txt)は、aborted.txt があれば ABORTED、無ければ中止まで RUNNING。
# それ以外は、exitcode.txt があれば 0 = SUCCEEDED / それ以外 = FAILED(aborted.txt があっても exitcode.txt を優先)。
# exitcode.txt が無く aborted.txt があれば ABORTED。どちらも無ければ RUNNING。結果は SLOT_EXECUTION_STATUS
# 引数: exitcode_present(true|false) exit_code(exitcode.txt の値。読めなければ空) aborted_present(true|false) [outcome(outcome.txt の値)]
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
judge_slot_status() {
  if slot_execution_outcome_is_valid "${4:-}"; then
    if [ "$3" = true ]; then
      SLOT_EXECUTION_STATUS="$SLOT_EXECUTION_STATUS_ABORTED"
    else
      SLOT_EXECUTION_STATUS="$SLOT_EXECUTION_STATUS_RUNNING"
    fi
  elif [ "$1" = true ]; then
    if [ "$2" = 0 ]; then
      SLOT_EXECUTION_STATUS="$SLOT_EXECUTION_STATUS_SUCCEEDED"
    else
      SLOT_EXECUTION_STATUS="$SLOT_EXECUTION_STATUS_FAILED"
    fi
  elif [ "$3" = true ]; then
    SLOT_EXECUTION_STATUS="$SLOT_EXECUTION_STATUS_ABORTED"
  else
    SLOT_EXECUTION_STATUS="$SLOT_EXECUTION_STATUS_RUNNING"
  fi
}

# SSH 実行の終了コードが ssh 自身の失敗(255)か。リモートの実装の終了コード(0〜254)はそのまま使う
# 引数: ssh の終了コード
slot_execution_is_ssh_failure() {
  [ "$1" -eq "$SLOT_EXECUTION_SSH_OWN_FAILURE" ]
}

# 計算ルール「リラン由来判定」: parent_run_id が非 null かつ自 slot が background なら、slot の終端で parallel_runs を COMPLETED にする
# 引数: parent_run_id(null は空文字) mode(自 slot の実行モード)
slot_execution_completes_parallel_run() {
  [ -n "$1" ] && [ "$2" = "$SLOT_EXECUTION_MODE_BACKGROUND" ]
}

# slot_execution_shell_quote / slot_execution_shell_word の結果
SLOT_EXECUTION_SHELL_WORD=""

# 接続先のシェルが 1 引数として読む表記にする(条件「引数連結規則」: 単一クォートで囲み、値の中の `'` は `'\''` にする)
# 引数: value
slot_execution_shell_quote() {
  local value="$1" quote="'" escaped="'\\''"
  SLOT_EXECUTION_SHELL_WORD="'${value//$quote/$escaped}'"
}

# work_dir と script の表記: シェルが解釈する文字を含まない値はそのまま、含む値(と空の値)は単一クォートで囲む
# (起動形 `cd /var/app/work && /opt/app/bin/job001.sh` を保ちつつ、空白や記号を含むパスを 1 語のまま渡す)
# 引数: value
slot_execution_shell_word() {
  if [ "${LC_ALL:-}" != C ]; then
    local LC_ALL=C
  fi
  if [[ "$1" =~ ^[A-Za-z0-9_@%+=:,./-]+$ ]]; then
    SLOT_EXECUTION_SHELL_WORD="$1"
    return 0
  fi
  slot_execution_shell_quote "$1"
}

# slot_execution_remote_command の結果
SLOT_EXECUTION_REMOTE_COMMAND=""

# 計算ルール「SSH コマンド」: 接続先のシェルへ渡す 1 つの文字列 `cd <work_dir> && <script> <arg1> <arg2> ...` を組み立てる。
# 引数は順序を変えず、1 つずつ単一クォートで囲む。結果は SLOT_EXECUTION_REMOTE_COMMAND
# 引数: work_dir script [arg...]
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
slot_execution_remote_command() {
  local command argument
  slot_execution_shell_word "$1"
  command="cd $SLOT_EXECUTION_SHELL_WORD"
  slot_execution_shell_word "$2"
  command+=" && $SLOT_EXECUTION_SHELL_WORD"
  shift 2
  for argument in "$@"; do
    slot_execution_shell_quote "$argument"
    command+=" $SLOT_EXECUTION_SHELL_WORD"
  done
  SLOT_EXECUTION_REMOTE_COMMAND="$command"
}
