# source: docs/specs/latest/実行復旧業務/background 側リランフロー/速報比較依頼だけを新規作成する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 速報比較依頼だけを新規作成する - 実行監視・復旧ティア

  Scenario: 3 テーブルを 1 トランザクションで作成する
    Given 事前検証を通過した source_run_id=20260830T113000-JOB001-3f9a1c2e(依頼 ABORTED、job_id=JOB001、parameters=["2026-08-30"]、blue_exit_code=0、green_exit_code=0)がある
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を実行する
    Then 終了コード 0 で stdout の 3 行目が `request_status=REQUESTED`、4 行目が `run_id=` で始まり 5 行目が `parent_run_id=20260830T113000-JOB001-3f9a1c2e` である
    And 新 run_id で parallel_runs(status=RUNNING)、rapid_runs(completion_status=REQUEST_CREATED)、rapid_crosscheck_requests(status=REQUESTED, job_id=JOB001, parameters=["2026-08-30"], blue_exit_code=0, green_exit_code=0, worker_id=NULL)が各 1 行ある

  Scenario: runner を起動せず、終了直後には新 run_id の成果物ディレクトリを作っていない
    When 上記を実行する
    Then $BLUE_RUNNER / $GREEN_RUNNER は起動されず、background-rerun.sh の終了直後には facade/{新 run_id}/ ディレクトリが存在しない

  Scenario: INSERT 失敗で ROLLBACK する
    Given rapid_crosscheck_requests への INSERT が失敗する
    When 上記を実行する
    Then 終了コード 6 で parallel_runs / rapid_runs に新 run_id の行が残らない
