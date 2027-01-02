# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/比較ツールでジョブ単位比較を実行して結果を登録する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 比較ツールでジョブ単位比較を実行して結果を登録する

  Scenario: 比較 OK で SUCCEEDED を登録する(SPEC-005-03)
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, parameters=`[]`, blue_exit_code=0, green_exit_code=0, status=REQUESTED の行がある
    And 速報クロスチェック設定 $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env に `RAPID_COMPARE_COMMAND=/opt/compare/compare.sh --job {job_id}` の行がある
    And 比較ツール /opt/compare/compare.sh は終了コード 0、stdout に `result=OK rows=1000`、stderr に何も返さない
    When ジョブスケジューラが `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then 終了コードは 0 で stdout に `request_status=SUCCEEDED` と `exit_code=0` が出る
    And 依頼の status は `SUCCEEDED`、exit_code は 0、started_at と completed_at はローカル ISO 8601(タイムゾーン指示子なし)の値である
    And 依頼の stdout 列は比較ツールの標準出力 `result=OK rows=1000` をそのまま含み、stderr 列は空である(速報比較の結果は依頼レコードの stdout / stderr / exit_code で参照する)
    And facade/20260830T113000-JOB001-3f9a1c2e/rapid-crosscheck/ ディレクトリと started-at.txt は作られない
    And final_crosscheck_requests は変更されない

  Scenario: 起動コマンドのプレースホルダが依頼レコードの値で置換される(SPEC-005-03)
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, parameters=`["--date","2026-08-30"]`, blue_exit_code=0, green_exit_code=0, status=REQUESTED の行がある
    And rapid-crosscheck.env に `RAPID_COMPARE_COMMAND=/opt/compare/echo-args.sh {job_id} {run_id} {params} {blue_exit_code} {green_exit_code}` の行がある
    And 比較ツール /opt/compare/echo-args.sh は受け取った引数を stdout にそのまま出力して終了コード 0 を返す
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then 依頼の stdout 列は job_id=`JOB001`、run_id=`20260830T113000-JOB001-3f9a1c2e`、params=`["--date","2026-08-30"]`、blue_exit_code=`0`、green_exit_code=`0` を順に受け取ったことを示す(RAPID_COMPARE_COMMAND のプレースホルダが依頼レコードの値で置換されて起動された)
    And 依頼の status は `SUCCEEDED`、exit_code は 0 である

  Scenario: 速報比較依頼だけのリラン由来 run は依頼終端で parallel_run を COMPLETED にする(SPEC-011-06)
    Given background-rerun --role rapid-crosscheck が作成した parallel_runs に run_id=20260830T150000-JOB001-5e5e5e5e, parent_run_id=20260830T113000-JOB001-3f9a1c2e, status=RUNNING の行があり、同 run_id の slot_executions 行は 0 件である
    And rapid_crosscheck_requests に run_id=20260830T150000-JOB001-5e5e5e5e, job_id=JOB001, status=REQUESTED の行があり、RAPID_COMPARE_COMMAND が設定され比較ツールは終了コード 0 を返す
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then 依頼の status は `SUCCEEDED` になり、parallel_runs の run_id=20260830T150000-JOB001-5e5e5e5e の status は `COMPLETED` になる
    And 実行ログに "INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=20260830T150000-JOB001-5e5e5e5e" が残る
    And 元の run_id=20260830T113000-JOB001-3f9a1c2e の parallel_runs の status は変わらない

  Scenario: 比較 NG(3)で FAILED を登録する(SPEC-007-03)
    Given status=REQUESTED の依頼 run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 と、RAPID_COMPARE_COMMAND の設定がある
    And 比較ツールは終了コード 3、stdout に `result=NG mismatch=12`、stderr に `rows differ` を返す
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then worker の終了コードは 0 で stdout に `request_status=FAILED` と `exit_code=3` が出て、依頼の status は `FAILED`、exit_code は 3 である
    And 依頼の stdout 列は `result=NG mismatch=12` を、stderr 列は `rows differ` をそのまま含み、error_summary は stderr 先頭行である
    And 業務ジョブのジョブスケジューラ応答は変わらない

  Scenario: 比較ツールの起動に失敗する(SPEC-005-03)
    Given status=REQUESTED の依頼 run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 があり、RAPID_COMPARE_COMMAND の先頭の語(コマンド部分)が実行できない(実行権限なし)
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then 依頼の status は `FAILED`、exit_code は 6、error_summary は `launch failed` である
    And 依頼のほかに別レコードや成果物ファイルは作られない(facade/20260830T113000-JOB001-3f9a1c2e/rapid-crosscheck/ ディレクトリは作られない)
    And stdout に `request_status=FAILED`、`exit_code=6` が出て、stderr に `error: compare tool launch failed run_id=20260830T113000-JOB001-3f9a1c2e command=/opt/compare/compare.sh` が出て、worker の終了コードは 6 である

  Scenario: パラメータに記号や空白を含む値が入っても 1 引数として渡りほかのコマンドは実行されない(SPEC-005-03)
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, parameters=`["; touch /tmp/pwned","$(id)","a b c"]`, blue_exit_code=0, green_exit_code=0, status=REQUESTED の行がある
    And rapid-crosscheck.env に `RAPID_COMPARE_COMMAND=/opt/compare/echo-args.sh --job {job_id} {params}` の行がある
    And 比較ツール /opt/compare/echo-args.sh は受け取った引数を 1 行 1 引数で stdout に出力して終了コード 0 を返す
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then 比較ツールは `--job`、`JOB001`、`; touch /tmp/pwned`、`$(id)`、`a b c` をそれぞれ 1 つの引数として受け取る(`{params}` の各項目が 1 項目 1 引数に展開され、記号・空白・`$(...)` はシェルに解釈されず文字として渡る)
    And `/tmp/pwned` は作られず、`$(id)` はコマンド置換されずそのままの文字列で渡る(argv 配列で起動し eval / bash -c / sh -c を使わないため)
    And 依頼の status は `SUCCEEDED`、exit_code は 0 である

  Scenario: job_id が形式に合わないと比較ツールを起動せず FAILED にする(SPEC-005-03)
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=`JOB 001; rm`(job_id_charset(英数字・_・-)に合わない), status=REQUESTED の行があり、RAPID_COMPARE_COMMAND が設定されている
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then 比較ツールは起動されず、依頼の status は `FAILED`、exit_code は 6、error_summary は `invalid request value: job_id` である
    And stderr に `error: compare request value is invalid run_id=20260830T113000-JOB001-3f9a1c2e field=job_id` が出て、worker の終了コードは 6 である

  Scenario: parameters が JSON 配列でないと比較ツールを起動せず FAILED にする(SPEC-005-03)
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, parameters=`not-a-json-array`, status=REQUESTED の行があり、RAPID_COMPARE_COMMAND に `{params}` を含む
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then 比較ツールは起動されず、依頼の status は `FAILED`、exit_code は 6、error_summary は `invalid request value: parameters` である
    And stderr に `error: compare request value is invalid run_id=20260830T113000-JOB001-3f9a1c2e field=parameters` が出て、worker の終了コードは 6 である

  Scenario: CLAIMED の依頼が ABORTED になった後の RUNNING 条件付き UPDATE は 0 件で比較を開始しない(SPEC-010-02)
    Given RAPID_CROSSCHECK_MODE=background で worker-01 が rapid_crosscheck_requests の run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001 を claim し、status=CLAIMED, worker_id=worker-01, started_at=NULL である
    And 比較開始前に運用者が `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行して yes と答え、依頼が status=ABORTED, completed_at 設定済みになった
    When worker-01 が `UPDATE rapid_crosscheck_requests SET status='RUNNING', started_at=? WHERE run_id='20260830T113000-JOB001-3f9a1c2e' AND status='CLAIMED' AND worker_id='worker-01'` を実行する
    Then 更新件数は 0 件で、比較ツールは起動されない
    And 依頼の status は `ABORTED` のまま、started_at は NULL のままである
    And stdout に claim の 4 行(`run_id=` / `job_id=` / `worker_id=` / `lease_until=`)に続けて `request_status=ABORTED`、`exit_code=-` が出て、stderr には何も出ない
    And worker-01 の実行ログに `WARN comparison not started run_id=20260830T113000-JOB001-3f9a1c2e worker_id=worker-01 reason=request_aborted` が残り、終了コードは 0 である

  Scenario: 比較中に依頼が中止されていたら結果を保存しない
    Given worker-01 が run_id=20260830T113000-JOB001-3f9a1c2e を RUNNING にして比較ツールを起動中に、依頼が abort-rapid-crosscheck で ABORTED になっている
    When 比較ツールが終了コード 0 で終了する
    Then 終端 UPDATE(`WHERE status='RUNNING' AND worker_id=?`)は 0 件で、依頼の status は `ABORTED` のまま、exit_code / stdout / stderr 列は保存されない
    And stdout に `request_status=ABORTED`、`exit_code=-` が出る
    And worker-01 の実行ログに `WARN request already terminal run_id=20260830T113000-JOB001-3f9a1c2e status=ABORTED` が残り、終了コードは 0 である
