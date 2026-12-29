# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/比較ツールでジョブ単位比較を実行して結果を登録する/tier-rapid-crosscheck.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 比較ツールでジョブ単位比較を実行して結果を登録する - 速報クロスチェックティア

  Scenario: exit_code 0 で SUCCEEDED を保存する
    Given 依頼 run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 が status=CLAIMED, worker_id=worker-01 で、rapid-crosscheck.env に RAPID_COMPARE_COMMAND が設定され、比較ツールが stdout に `result=OK rows=1000` を出して 0 を返す
    When worker-01 が execute_comparison を実行する
    Then 依頼は status=SUCCEEDED, exit_code=0, completed_at 設定済みで、stdout 列は `result=OK rows=1000` を含み、別レコードや成果物ファイルは作られない

  Scenario: 起動コマンドのプレースホルダを依頼レコードの値で置換する
    Given 依頼 run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, parameters=`["--date","2026-08-30"]`, blue_exit_code=0, green_exit_code=0 が status=CLAIMED, worker_id=worker-01 で、rapid-crosscheck.env に `RAPID_COMPARE_COMMAND=/opt/compare/echo-args.sh {job_id} {run_id} {params} {blue_exit_code} {green_exit_code}` があり、比較ツールは受け取った引数を stdout に出して 0 を返す
    When worker-01 が execute_comparison を実行する
    Then 依頼の stdout 列は `JOB001`、`20260830T113000-JOB001-3f9a1c2e`、`["--date","2026-08-30"]`、`0`、`0` を順に含み、依頼は status=SUCCEEDED, exit_code=0 である

  Scenario: パラメータに記号や空白を含む値が入っても 1 引数として渡る
    Given 依頼 run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, parameters=`["; touch /tmp/pwned","$(id)","a b c"]` が status=CLAIMED, worker_id=worker-01 で、rapid-crosscheck.env に `RAPID_COMPARE_COMMAND=/opt/compare/echo-args.sh --job {job_id} {params}` があり、比較ツールは受け取った引数を 1 行 1 引数で stdout に出して 0 を返す
    When worker-01 が execute_comparison を実行する
    Then 比較ツールは `--job`、`JOB001`、`; touch /tmp/pwned`、`$(id)`、`a b c` をそれぞれ 1 引数として受け取り、`/tmp/pwned` は作られず `$(id)` は展開されない(argv 配列で起動し eval / bash -c / sh -c を使わない)
    And 依頼は status=SUCCEEDED, exit_code=0 である

  Scenario: job_id が形式に合わないと比較ツールを起動せず FAILED にする
    Given 依頼 run_id=20260830T113000-JOB001-3f9a1c2e, job_id=`JOB 001; rm`(job_id_charset に合わない)が status=CLAIMED, worker_id=worker-01 で、RAPID_COMPARE_COMMAND が設定されている
    When worker-01 が execute_comparison を実行する
    Then 比較ツールは起動されず、依頼は status=FAILED, exit_code=6, error_summary=`invalid request value: job_id` になり、stderr に `error: compare request value is invalid run_id=20260830T113000-JOB001-3f9a1c2e field=job_id` が出て worker の終了コードは 6 である

  Scenario: parameters が JSON 配列でないと比較ツールを起動せず FAILED にする
    Given 依頼 run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, parameters=`not-a-json-array` が status=CLAIMED, worker_id=worker-01 で、RAPID_COMPARE_COMMAND に `{params}` を含む
    When worker-01 が execute_comparison を実行する
    Then 比較ツールは起動されず、依頼は status=FAILED, exit_code=6, error_summary=`invalid request value: parameters` になり、stderr に `error: compare request value is invalid run_id=20260830T113000-JOB001-3f9a1c2e field=parameters` が出て worker の終了コードは 6 である

  Scenario: exit_code 3 で FAILED を保存する
    Given 同上で比較ツールが 3 を返し stdout に `result=NG mismatch=12`、stderr に `rows differ` を出す
    When worker-01 が execute_comparison を実行する
    Then 依頼は status=FAILED, exit_code=3、stdout 列は `result=NG mismatch=12`、stderr 列は `rows differ`、error_summary は `rows differ`、worker の終了コードは 0 である

  Scenario: exit_code 6 で FAILED を保存する
    Given 同上で比較ツールが 6 を返し stderr に `connection refused` を出す
    When worker-01 が execute_comparison を実行する
    Then 依頼は status=FAILED, exit_code=6, error_summary=`connection refused`、stderr 列は `connection refused` である

  Scenario: abort-rapid-crosscheck で ABORTED になった CLAIMED の依頼は RUNNING への条件付き UPDATE が 0 件で比較を開始しない
    Given 依頼 run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 を worker-01 が claim(status=CLAIMED, worker_id=worker-01, started_at=NULL)した後、比較開始前に abort-rapid-crosscheck で status=ABORTED になっている
    When worker-01 が execute_comparison(run_id) を実行する
    Then `UPDATE rapid_crosscheck_requests SET status='RUNNING', started_at=? WHERE run_id=? AND status='CLAIMED' AND worker_id='worker-01'` の更新件数は 0 で、比較ツールは起動されない
    And 依頼は status=ABORTED, started_at=NULL のままで、stdout は claim の 4 行に続けて `request_status=ABORTED`、`exit_code=-` が出て、stderr には何も出ない
    And 実行ログに `WARN comparison not started run_id=20260830T113000-JOB001-3f9a1c2e worker_id=worker-01 reason=request_aborted` が残り、worker-01 の終了コードは 0 である

  Scenario: 他 worker に奪われた依頼は処理しない
    Given 依頼 run_id=20260830T113000-JOB001-3f9a1c2e が status=CLAIMED, worker_id=worker-02 である
    When worker-01 が execute_comparison(run_id) を実行する
    Then RUNNING への UPDATE は 0 行で、比較ツールは起動されず、stdout は claim の 4 行(`run_id=` / `job_id=` / `worker_id=` / `lease_until=`)に続けて `request_status=CLAIMED`(再 SELECT した現在の status)、`exit_code=-` が出て、実行ログに `WARN request not owned run_id=20260830T113000-JOB001-3f9a1c2e status=CLAIMED` が残り、worker-01 の終了コードは 0 である

  Scenario: 比較ツールの起動に失敗しても別レコードや成果物ファイルを作らない
    Given 依頼 run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 が status=CLAIMED, worker_id=worker-01 で、RAPID_COMPARE_COMMAND のコマンド部分に実行権限が無い
    When worker-01 が execute_comparison を実行する
    Then 依頼は status=FAILED, exit_code=6, error_summary=`launch failed`、別レコードや成果物ファイルは作られず、stdout に `request_status=FAILED`、`exit_code=6` が出て、worker の終了コードは 6 である

  Scenario: 終端 UPDATE が 0 行なら終端結果を保存しない
    Given 依頼 run_id=20260830T113000-JOB001-3f9a1c2e が status=ABORTED(worker-01 の比較中に abort-rapid-crosscheck で中止)である
    When 比較ツールが 0 で終了し worker-01 が結果保存を実行する
    Then 終端 UPDATE(`WHERE status='RUNNING' AND worker_id=?`)は 0 行で、依頼は ABORTED のまま exit_code / stdout / stderr 列は保存されず、stdout に `request_status=ABORTED`、`exit_code=-` が出て、実行ログに `WARN request already terminal run_id=20260830T113000-JOB001-3f9a1c2e status=ABORTED` が残り、worker の終了コードは 0 である

  Scenario: 速報比較依頼だけのリラン由来 run を依頼終端で COMPLETED にする
    Given parallel_runs に run_id=20260830T150000-JOB001-5e5e5e5e, parent_run_id=20260830T113000-JOB001-3f9a1c2e, status=RUNNING の行があり、同 run_id の slot_executions 行は 0 件で、依頼 run_id=20260830T150000-JOB001-5e5e5e5e が status=CLAIMED, worker_id=worker-01 である
    When worker-01 が execute_comparison を実行し比較ツールが 3 を返す
    Then 依頼は status=FAILED、parallel_runs の run_id=20260830T150000-JOB001-5e5e5e5e は status=COMPLETED になり、実行ログに `INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=20260830T150000-JOB001-5e5e5e5e` が残る

  Scenario: 通常 run(slot_executions あり)の parallel_run は worker が更新しない
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e, parent_run_id=NULL, status=RUNNING の行と同 run_id の slot_executions 行が 2 件あり、依頼が status=CLAIMED, worker_id=worker-01 である
    When worker-01 が execute_comparison を実行し比較ツールが 0 を返す
    Then 依頼は status=SUCCEEDED になるが、parallel_runs の status は RUNNING のまま(COMPLETED への遷移は facade の中継完了が担う)である
