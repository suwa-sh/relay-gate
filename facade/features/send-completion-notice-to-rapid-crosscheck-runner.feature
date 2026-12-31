# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報クロスチェック runner へ完了通知を送信する/tier-facade.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 速報クロスチェック runner へ完了通知を送信する - facade / slot runner ティア

  Scenario: off 以外(background)のとき自系統の完了通知を起動する
    Given 環境変数 RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh で run_id=20260830T113000-JOB001-3f9a1c2e, role=green, exitcode.txt=`0`
    When green runner が publish_runner_result を実行する
    Then `/opt/relay-gate/rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` が 1 回起動され、blue-completed は起動されない

  Scenario: foreground でも background と同じく完了通知を起動する
    Given 環境変数 RAPID_CROSSCHECK_MODE=foreground RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh で role=green, exitcode.txt=`0`
    When green runner が publish_runner_result を実行する
    Then `/opt/relay-gate/rapid-crosscheck-runner.sh green-completed ...` が 1 回起動される(background のときと同じ)

  Scenario: off のとき通知を起動しない
    Given 環境変数 RAPID_CROSSCHECK_MODE=off(RAPID_CROSSCHECK_RUNNER は渡されない)で role=blue, exitcode.txt=`0`
    When blue runner が publish_runner_result を実行する
    Then 速報クロスチェック runner は起動されず、blue runner は終了コード 0 で終了する

  Scenario: aborted.txt がある slot でも自系統の完了通知を起動する(完了通知の系統独立)
    Given 環境変数 RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh で run_id=20260830T113000-JOB001-3f9a1c2e, role=green
    And facade/20260830T113000-JOB001-3f9a1c2e/green/aborted.txt が公開済みで、実装スクリプトが走り切り exitcode.txt=`0` を公開した
    When green runner が publish_runner_result を実行する
    Then aborted.txt は読まれず、`/opt/relay-gate/rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` が 1 回起動され、green runner は比較依頼の要否を判断しない

  Scenario: 通知先の失敗を runner の終了コードに反映しない(完了通知失敗の扱い)
    Given RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh で速報クロスチェック runner が終了コード 6 を返す
    And exitcode.txt=`0`
    When blue runner が publish_runner_result を実行する
    Then blue runner の終了コードは 0 で、実行ログに `WARN completion notice failed run_id=20260830T113000-JOB001-3f9a1c2e role=blue runner=/opt/relay-gate/rapid-crosscheck-runner.sh exit_code=6` が 1 行残り、facade/<run_id>/blue/ の stdout.log / stderr.log / exitcode.txt は通知前と同一(stderr.log への追記なし)で exitcode.txt は `0` のままである

  Scenario: 通知失敗を運用者が同じ引数の再実行で復旧する
    Given run_id=20260830T113000-JOB001-3f9a1c2e の blue の通知が終了コード 6 で失敗し、rapid_runs.blue_status が NULL である
    When 運用者が `/opt/relay-gate/rapid-crosscheck-runner.sh blue-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を再実行する
    Then 速報クロスチェック runner は終了コード 0 で rapid_runs.blue_status は `SUCCEEDED` になり、blue runner は再起動されない
