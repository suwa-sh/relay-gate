# shellcheck shell=bash source-path=SCRIPTDIR
# usecase: 共通ライブラリ lib/runner-notify.sh の本体(Runner Result Contract「完了通知」)。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報クロスチェック runner へ完了通知を送信する/
#       spec.md「分岐条件一覧」/ tier-facade.md「出力契約」「UC ロジック」
# 自系統の結果を 1 回だけ送る。相手側の状態・中止(aborted.txt)・比較の要否は判断しない。
# 失敗しても成果物と終了コードは変えず、実行ログに WARN を残す(見回りが比較の抜けとして知らせる)。
# 前提: 実行ログ(gateway/execution_log.sh)が開いていること。lib/runner-result.sh を先に読んでいれば、ほかの依存は読み込み済み
# source した側のシェルの設定(set / trap)を変えず、何も出力しない。

# shellcheck source=../gateway/completion_notice.sh
source "${BASH_SOURCE[0]%/*}/../gateway/completion_notice.sh"

# 完了通知を送る(送信先は環境変数 RAPID_CROSSCHECK_RUNNER。上限は COMPLETION_NOTICE_LIMIT_SEC)
# 引数: run_id job_id role exit_code
notify_slot_completed() {
  local run_id="$1" role="$3" started="${EPOCHREALTIME//[!0-9]/}" shown_runner
  cli_field_safe_text "${RAPID_CROSSCHECK_RUNNER:-}"
  shown_runner="$CLI_FIELD_SAFE_TEXT"
  execution_log_write "$run_id" INFO "notify started role=$role run_id=$run_id runner=$shown_runner"
  completion_notice_send "${RAPID_CROSSCHECK_RUNNER:-}" "$role" "$run_id" "$2" "$4" "$JOB_RUNTIME_COMPLETION_NOTICE_LIMIT_SEC"
  if [ "$COMPLETION_NOTICE_EXIT_CODE" -eq 0 ]; then
    execution_log_write "$run_id" INFO \
      "notify finished run_id=$run_id role=$role exit_code=0 duration_ms=$(((${EPOCHREALTIME//[!0-9]/} - started) / 1000))"
  else
    execution_log_write "$run_id" WARN \
      "completion notice failed run_id=$run_id role=$role runner=$shown_runner exit_code=$COMPLETION_NOTICE_EXIT_CODE"
  fi
}

# execute_implementation の後に呼ぶ。速報クロスチェックが有効で、exitcode.txt を公開していれば、その値を送る
# 引数: run_id job_id role
notify_runner_result() {
  if [ "$RUNNER_RESULT_RAPID_ACTIVE" != true ]; then
    return 0
  fi
  runner_resolve_role_dir "$1" "$3"
  if filesystem_adapter_read_exit_code "$RUNNER_RESOLVE_ROLE_DIR"; then
    notify_slot_completed "$1" "$2" "$3" "$FILESYSTEM_ADAPTER_EXIT_CODE"
  fi
}
