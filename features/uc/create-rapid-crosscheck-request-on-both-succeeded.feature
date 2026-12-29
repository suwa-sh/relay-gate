# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/両系成功時に速報比較依頼を作成する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 両系成功時に速報比較依頼を作成する

  Scenario: 後に完了した側の通知で依頼が 1 件作成される(SPEC-005-02)
    Given RAPID_CROSSCHECK_MODE=background で parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, parameters=`["--date","2026-08-30"]` の行がある(rapid_runs / rapid_crosscheck_requests の FK 先。job_id / parameters の正本)
    And rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e, blue_status=SUCCEEDED, green_status=NULL, completion_status=ONE_COMPLETED の行がある
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e の行が無い
    When `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を実行する
    Then 終了コードは 0 で stdout に `completion_status=REQUEST_CREATED` と `request_status=REQUESTED` が出る
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=REQUESTED, requested_at がローカル ISO 8601(タイムゾーン指示子なし)の行がちょうど 1 件ある
    And その行の parameters は parallel_runs の値 `["--date","2026-08-30"]` と同じで、blue_exit_code は `0`、green_exit_code は `0` である
    And final_crosscheck_requests は変更されない

  Scenario: 中止した run のリランでは新しい run_id で依頼が作成される(SPEC-005-02)
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=ABORTED の行(運用者が abort-blue / abort-green で中止した run)があり、rapid_crosscheck_requests に同 run_id の行は無い
    And 運用者が background-rerun で中止した run をリランし、parallel_runs に run_id=20260830T150000-JOB001-5e5e5e5e, parent_run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=RUNNING の行と、rapid_runs に同 run_id, blue_status=SUCCEEDED, green_status=NULL, completion_status=ONE_COMPLETED の行がある
    When `rapid-crosscheck-runner.sh green-completed --run-id 20260830T150000-JOB001-5e5e5e5e --job-id JOB001 --exit-code 0` を実行する
    Then 終了コードは 0 で stdout に `completion_status=REQUEST_CREATED` と `request_status=REQUESTED` が出る
    And rapid_crosscheck_requests に run_id=20260830T150000-JOB001-5e5e5e5e, status=REQUESTED の行が 1 件あり、run_id=20260830T113000-JOB001-3f9a1c2e の行は無いままである

  Scenario: green 先行・blue 後続でも依頼は 1 件(SPEC-005-02)
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 の行と、rapid_runs に同 run_id, blue_status=NULL, green_status=NULL, completion_status=PENDING の行がある
    When `rapid-crosscheck-runner.sh green-completed ... --exit-code 0 ...` を実行し、続けて `rapid-crosscheck-runner.sh blue-completed ... --exit-code 0 ...` を実行する
    Then 1 回目の stdout は `completion_status=ONE_COMPLETED`、2 回目の stdout は `completion_status=REQUEST_CREATED` である
    And rapid_crosscheck_requests の run_id=20260830T113000-JOB001-3f9a1c2e の行数は 1 である

  Scenario: 成功が先・失敗が後でも依頼を作成しない
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 の行と、rapid_runs に同 run_id, blue_status=NULL, green_status=NULL, completion_status=PENDING の行がある
    When `rapid-crosscheck-runner.sh blue-completed ... --exit-code 0 ...` を実行し、続けて `rapid-crosscheck-runner.sh green-completed ... --exit-code 3 ...` を実行する
    Then 1 回目の stdout は `completion_status=ONE_COMPLETED`、2 回目の stdout は `completion_status=ANY_FAILED` と `request_status=-` である
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e の行は無い

  Scenario: 両通知が同時に到着しても依頼は 1 件
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 の行と、rapid_runs に同 run_id, completion_status=PENDING の行がある
    When blue-completed(exit_code=0)と green-completed(exit_code=0)を同時に実行する
    Then 両方の終了コードは 0 で、rapid_crosscheck_requests の run_id=20260830T113000-JOB001-3f9a1c2e の行数は 1 である

  Scenario: blue が失敗なら依頼を作成しない(SPEC-005-02)
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 の行と、rapid_runs に同 run_id, blue_status=FAILED, green_status=NULL, completion_status=ANY_FAILED の行がある
    When `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を実行する
    Then 終了コードは 0 で stdout に `completion_status=ANY_FAILED` と `request_status=-` が出る
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e の行は無い
    And green の Runner Result(exitcode.txt=`0`)とジョブスケジューラ応答は変わらない

  Scenario: 両系とも失敗なら依頼を作成しない
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 の行と、rapid_runs に同 run_id, blue_status=FAILED, green_status=NULL, completion_status=ANY_FAILED の行がある
    When `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 6` を実行する
    Then 終了コードは 0 で stdout に `completion_status=ANY_FAILED` と `request_status=-` が出る
    And rapid_runs.green_status は `FAILED` になり、rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e の行は無い

  Scenario: 並行稼働実行が ABORTED の run では完了通知を受けても依頼を作成しない(SPEC-005-02)
    Given RAPID_CROSSCHECK_MODE=background で parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=ABORTED の行がある(運用者が abort-green を実行済み)
    And rapid_runs に同 run_id, blue_status=NULL, green_status=NULL, completion_status=PENDING の行がある
    When 中止後に走り切った green runner が `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を起動する
    Then 終了コードは 0 で stdout に `slot_status=SUCCEEDED`、`completion_status=ONE_COMPLETED`、`request_status=-` が出る
    And rapid_runs.green_status は `SUCCEEDED`、green_completed_at はローカル ISO 8601 の値である(完了事実だけを記録する)
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e の行は無い

  Scenario: ABORTED の run で両系成功になっても依頼を作成せず警告を残す(SPEC-005-02)
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=ABORTED の行がある
    And rapid_runs に同 run_id, blue_status=SUCCEEDED, green_status=NULL, completion_status=ONE_COMPLETED の行があり、rapid_crosscheck_requests に同 run_id の行は無い
    When `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を実行する
    Then 終了コードは 0 で stdout に `completion_status=BOTH_SUCCEEDED`、`request_status=-`、`requested_at=-` が出る
    And stderr に `warn: rapid request not created run_id=20260830T113000-JOB001-3f9a1c2e reason=parallel_run_aborted` が出る
    And 実行ログ rapid-crosscheck-runner.sh.log に `WARN rapid request not created run_id=20260830T113000-JOB001-3f9a1c2e reason=parallel_run_aborted` が残る
    And rapid_runs.green_status は `SUCCEEDED`、completion_status は `BOTH_SUCCEEDED` のまま(REQUEST_CREATED にならない)で、rapid_crosscheck_requests に同 run_id の行は無い
    And green の Runner Result(exitcode.txt=`0`)と green runner の終了コードは変わらない

  Scenario: parallel_runs が COMPLETED で対象 slot の slot 実行が ABORTED の run では完了通知を受けても依頼を作成しない(SPEC-005-02)
    Given RAPID_CROSSCHECK_MODE=background で parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=COMPLETED の行がある(foreground の blue が完了し facade が中継済み)
    And slot_executions に同 run_id の slot=blue status=SUCCEEDED と slot=green status=ABORTED の行があり、facade/20260830T113000-JOB001-3f9a1c2e/green/aborted.txt が公開済みである(運用者が abort-green を実行済み)
    And rapid_runs に同 run_id, blue_status=SUCCEEDED, green_status=NULL, completion_status=ONE_COMPLETED の行があり、rapid_crosscheck_requests に同 run_id の行は無い
    When 後から green の完了通知 `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を受ける
    Then 終了コードは 0 で stdout に `completion_status=BOTH_SUCCEEDED`、`request_status=-`、`requested_at=-` が出る
    And rapid_runs.green_status は `SUCCEEDED`、green_completed_at が記録される(完了事実だけを記録する)
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e の行は無く、parallel_runs の status は COMPLETED のままである
    And stderr に `warn: rapid request not created run_id=20260830T113000-JOB001-3f9a1c2e role=green reason=slot_execution_aborted` が出る

  Scenario: foreground の blue 完了後に abort-green で中止した green が走り切って完了通知を送っても依頼を作成せず警告を残す(SPEC-005-02)
    Given RAPID_CROSSCHECK_MODE=background で run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 の foreground の blue が exitcode.txt=`0` で完了して facade が結果を中継し、parallel_runs の status が COMPLETED、slot_executions(run_id, blue).status=SUCCEEDED、rapid_runs が blue_status=SUCCEEDED, green_status=NULL, completion_status=ONE_COMPLETED である
    And その後、運用者が background の green に `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行して yes と答え、facade/20260830T113000-JOB001-3f9a1c2e/green/aborted.txt が公開され、slot_executions(run_id, green).status=ABORTED になった(parallel_runs は COMPLETED のまま)
    When 中止後も green の実装が走り切って exitcode.txt=`0` を公開し、green runner が `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を起動する
    Then 終了コードは 0 で stdout に `completion_status=BOTH_SUCCEEDED`、`request_status=-`、`requested_at=-` が出て、rapid_crosscheck_requests に同 run_id の行は無い
    And 実行ログ rapid-crosscheck-runner.sh.log に `WARN rapid request not created run_id=20260830T113000-JOB001-3f9a1c2e role=green reason=slot_execution_aborted` が残る
    And rapid_runs.green_status は `SUCCEEDED`、completion_status は `BOTH_SUCCEEDED` のまま(REQUEST_CREATED にならない)で、green の Runner Result(exitcode.txt=`0`)と green runner の終了コードは変わらない

  Scenario: abort-blue で ABORTED にした slot の実装が走り切って exitcode.txt を公開しても slot_executions.status は ABORTED のままである(SPEC-005-02)
    Given RAPID_CROSSCHECK_MODE=background で run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 の background の blue に運用者が `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行して yes と答え、facade/20260830T113000-JOB001-3f9a1c2e/blue/aborted.txt が公開され、slot_executions(run_id, blue).status=ABORTED になった
    When 中止後も blue の実装が走り切って exitcode.txt=`0` を公開し、blue runner の終端 UPDATE(`WHERE status='RUNNING'`)が 0 件で終わった後に管理 DB を確認する
    Then slot_executions(run_id, blue).status は `ABORTED` のままである(ファイル正本の導出値 SUCCEEDED へ再同期しない。条件「slot 実行の状態導出規則」)
    And blue/exitcode.txt の中身は `0` のままである

  Scenario: INSERT 中に管理 DB が失敗する
    Given parallel_runs と rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e の行(job_id=JOB001, blue_status=SUCCEEDED, green_status=NULL)があり、管理 DB が INSERT で失敗する
    When `rapid-crosscheck-runner.sh green-completed ... --exit-code 0 ...` を実行する
    Then 終了コードは 6 で stderr に `error: management db transaction failed run_id=20260830T113000-JOB001-3f9a1c2e` が出る
    And トランザクションは ROLLBACK され、rapid_runs.green_status は NULL のまま、rapid_crosscheck_requests に行は無い
