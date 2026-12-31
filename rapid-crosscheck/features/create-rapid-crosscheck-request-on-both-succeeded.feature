# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/両系成功時に速報比較依頼を作成する/tier-rapid-crosscheck.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
# 写していない Scenario(理由):
#   - parallel_runs の行ロックで abort-green.sh と直列化される: 中止のコマンド(abort-green.sh)との同時実行が要る。中止を作る段で実装する
#   - parallel_runs が COMPLETED でも abort-green.sh の無条件行ロックで直列化される(foreground 中継済みの典型経路): 中止のコマンド(abort-green.sh)との同時実行が要る。中止を作る段で実装する
Feature: 両系成功時に速報比較依頼を作成する - 速報クロスチェックティア

  Scenario: 両系成功で REQUESTED を 1 件 INSERT する
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, parameters=`["--date","2026-08-30"]` の行と、rapid_runs に同 run_id, blue_status=SUCCEEDED, green_status=NULL の行がある
    When `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を実行する
    Then 終了コード 0 で stdout に `completion_status=REQUEST_CREATED`、`request_status=REQUESTED` が出て、rapid_crosscheck_requests に status=REQUESTED, job_id=JOB001 の行が 1 件ある
    And その行の parameters は `["--date","2026-08-30"]`、blue_exit_code は `0`、green_exit_code は `0` である

  Scenario: 片系完了では依頼を作成しない
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 の行と、rapid_runs に同 run_id, blue_status=NULL, green_status=NULL の行がある
    When `rapid-crosscheck-runner.sh blue-completed ... --exit-code 0 ...` を実行する
    Then 終了コード 0 で stdout に `completion_status=ONE_COMPLETED`、`request_status=-` が出て、rapid_crosscheck_requests に行は無い

  Scenario: いずれか失敗では依頼を作成しない
    Given parallel_runs と rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e の行(job_id=JOB001, blue_status=SUCCEEDED, green_status=NULL)がある
    When `rapid-crosscheck-runner.sh green-completed ... --exit-code 3 ...` を実行する
    Then 終了コード 0 で stdout に `completion_status=ANY_FAILED` が出て、rapid_crosscheck_requests に行は無い

  Scenario: 既に依頼がある run への再通知は重複しない
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 の行があり、rapid_runs に同 run_id の行(blue_status=SUCCEEDED, green_status=SUCCEEDED, completion_status=REQUEST_CREATED)があり、rapid_crosscheck_requests に同 run_id の行が 1 件ある
    When `rapid-crosscheck-runner.sh green-completed ... --exit-code 0 ...` を再実行する
    Then 終了コード 0 で rapid_crosscheck_requests の行数は 1 のままである

  Scenario: parallel_runs が ABORTED なら両系成功でも INSERT しない
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=ABORTED の行と、rapid_runs に同 run_id, blue_status=SUCCEEDED, green_status=NULL の行があり、rapid_crosscheck_requests に同 run_id の行は無い
    When `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を実行する
    Then 終了コード 0 で stdout に `completion_status=BOTH_SUCCEEDED`、`request_status=-`、`requested_at=-` が出て、stderr に `warn: rapid request not created run_id=20260830T113000-JOB001-3f9a1c2e reason=parallel_run_aborted` が出る
    And rapid_runs.green_status は SUCCEEDED、completion_status は BOTH_SUCCEEDED で、rapid_crosscheck_requests に行は無く、実行ログに `WARN rapid request not created run_id=20260830T113000-JOB001-3f9a1c2e reason=parallel_run_aborted` が残る

  Scenario: parallel_runs が COMPLETED でも対象 slot の slot_executions が ABORTED なら両系成功でも INSERT しない
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=COMPLETED の行と、slot_executions に同 run_id の slot=blue status=SUCCEEDED と slot=green status=ABORTED の行と、rapid_runs に同 run_id, blue_status=SUCCEEDED, green_status=NULL の行があり、rapid_crosscheck_requests に同 run_id の行は無い
    When `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を実行する
    Then 終了コード 0 で stdout に `completion_status=BOTH_SUCCEEDED`、`request_status=-`、`requested_at=-` が出て、stderr に `warn: rapid request not created run_id=20260830T113000-JOB001-3f9a1c2e role=green reason=slot_execution_aborted` が出る
    And rapid_crosscheck_requests に行は無く、rapid_runs.green_status は SUCCEEDED、completion_status は BOTH_SUCCEEDED で、実行ログに `WARN rapid request not created run_id=20260830T113000-JOB001-3f9a1c2e role=green reason=slot_execution_aborted` が残る

  Scenario: 判定材料を同一トランザクションで読む(rapid_runs FOR UPDATE → parallel_runs FOR UPDATE → 対象 slot の slot_executions SELECT)
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=COMPLETED の行と、slot_executions に同 run_id の slot=blue status=SUCCEEDED, slot=green status=RUNNING の行と、rapid_runs に同 run_id, blue_status=SUCCEEDED, green_status=NULL の行がある
    When `rapid-crosscheck-runner.sh green-completed ... --exit-code 0 ...` を実行する
    Then 1 トランザクション内で `SELECT ... FROM rapid_runs ... FOR UPDATE` → `SELECT job_id, status FROM parallel_runs WHERE run_id = ? FOR UPDATE` → `SELECT status FROM slot_executions WHERE run_id = ? AND slot = 'green'`(FOR UPDATE なし)の順に発行され、slot='blue' の行は判定に使われず、依頼が INSERT されて COMMIT される

  Scenario: parallel_runs が ABORTED でも片系完了の完了事実は記録する
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, status=ABORTED の行と、rapid_runs に同 run_id, blue_status=NULL, green_status=NULL の行がある
    When `rapid-crosscheck-runner.sh blue-completed ... --exit-code 0 ...` を実行する
    Then 終了コード 0 で stdout に `completion_status=ONE_COMPLETED`、`request_status=-` が出て、rapid_runs.blue_status は SUCCEEDED、blue_completed_at はローカル ISO 8601 の値で、rapid_crosscheck_requests に行は無い
