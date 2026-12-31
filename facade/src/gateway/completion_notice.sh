#!/usr/bin/env bash
# gateway: RAPID_CROSSCHECK_RUNNER の呼び出し(完了通知の送信)。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報クロスチェック runner へ完了通知を送信する/tier-facade.md「コマンド契約」/
#       _cross-cutting/api/cli-command-contract.yaml commands「rapid-crosscheck-runner.sh」

# 送信先の終了コード(起動できないときは 127、時間の上限で打ち切ったときは timeout の 124)
# shellcheck disable=SC2034  # usecase/runner_notify.sh が読む
COMPLETION_NOTICE_EXIT_CODE=""

# 送信先を同期起動する。送信先の標準出力・標準エラーは捨てる(原因は送信先の実行ログに残る)
# 引数: runner role run_id job_id exit_code limit_sec
completion_notice_send() {
  COMPLETION_NOTICE_EXIT_CODE=127
  if [ ! -f "$1" ] || [ ! -x "$1" ]; then
    return 0
  fi
  COMPLETION_NOTICE_EXIT_CODE=0
  timeout -k 5 "$6" "$1" "$2-completed" --run-id "$3" --job-id "$4" --exit-code "$5" \
    </dev/null >/dev/null 2>&1 || COMPLETION_NOTICE_EXIT_CODE=$?
}
