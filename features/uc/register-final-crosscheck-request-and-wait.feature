# source: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/確報比較依頼を登録して終端状態まで待機する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 確報比較依頼を登録して終端状態まで待機する

  Scenario: 引数なしで確報依頼を登録して SUCCEEDED まで待機する(SPEC-006-01)
    Given final-crosscheck.env に FINAL_POLL_INTERVAL_SEC=1 FINAL_POLL_LIMIT_SEC=30 が設定されている(既定は 60 秒 / 604800 秒。テストは間隔を 1 秒に落として所要時間を抑える)
    And 別プロセスが 3 秒後に、runner が登録した最新の依頼(final_crosscheck_requests で requested_at が最大の行)を status=SUCCEEDED exit_code=0 stdout="all 42 targets matched\n" stderr="" に更新する(worker の代替)
    When ジョブスケジューラが final-crosscheck-runner.sh を業務上の引数なしで起動する
    Then final_crosscheck_requests に status=REQUESTED の行が 1 件登録され、その行には business_date 列・catalog_version 列が存在しない
    And runner は 1 秒間隔で status を polling し、status=SUCCEEDED になるまで終了しない(実行ログに "INFO polling final_crosscheck_id=<id> status=REQUESTED" が 2 行以上残る)
    And 終端到達後、標準出力は "all 42 targets matched\n" と完全一致し、終了コード 0 で終了する
    And 実行ログに "request registered final_crosscheck_id=<id> status=REQUESTED" が残る(<id> は `^[0-9]{8}T[0-9]{6}-final-[0-9a-f]{8}$` 形式。末尾 8 hex は乱数で起動時刻依存のため形式一致で検証する。本 spec の他シナリオの `20260830T210000-final-7b2c9e1f` は例示値)

  Scenario: 確報依頼の列は識別子・状態・時刻・結果だけである(SPEC-011-03)
    Given final-crosscheck.env に FINAL_POLL_INTERVAL_SEC=1 が設定されている
    And 別プロセスが 3 秒後に、runner が登録した最新の依頼を status=SUCCEEDED exit_code=0 stdout="" stderr="" に更新する
    When final-crosscheck-runner.sh を業務上の引数なしで起動する
    Then 登録された行は final_crosscheck_id / status / worker_id / lease_until / requested_at / started_at / completed_at / exit_code / stdout / stderr / error_summary の列だけを持つ
    And business_date 列・catalog_version 列は存在しない

  Scenario: 速報側テーブルを変更しない(SPEC-006-04)
    Given rapid_runs / rapid_crosscheck_requests / parallel_runs の行数がそれぞれ 3 件である
    And final-crosscheck.env に FINAL_POLL_INTERVAL_SEC=1 が設定されている
    And 別プロセスが 3 秒後に、runner が登録した最新の依頼を status=FAILED exit_code=3 stdout="diff found: 12 rows\n" stderr="" に更新する
    When final-crosscheck-runner.sh を業務上の引数なしで実行する
    Then runner は終了コード 3 で終了し、final_crosscheck_requests だけが 1 件増える
    And rapid_runs / rapid_crosscheck_requests / parallel_runs の行数は 3 件のままである

  Scenario: feature flag を読まずに起動する
    Given feature flag ファイルが存在しない
    And final-crosscheck.env が存在し FINAL_DB_CONN_REF が設定されている
    When final-crosscheck-runner.sh を業務上の引数なしで実行する
    Then 依頼は status=REQUESTED で登録され、feature flag 不在を理由にしたエラーは出ない

  Scenario: polling 上限超過で終了コード 6 になり依頼は変更されない
    Given final-crosscheck.env に FINAL_POLL_INTERVAL_SEC=1 FINAL_POLL_LIMIT_SEC=3 が設定されている
    And final-crosscheck-worker.sh が稼働していない
    When final-crosscheck-runner.sh を業務上の引数なしで実行する
    Then 終了コード 6 で終了する
    And stderr に "error: polling limit exceeded final_crosscheck_id=<id> status=REQUESTED limit_sec=3" が出る(<id> は登録された依頼の final_crosscheck_id と一致し、形式は `^[0-9]{8}T[0-9]{6}-final-[0-9a-f]{8}$`)
    And final_crosscheck_requests の該当行は status=REQUESTED のままである

  Scenario: final-crosscheck.env が存在しない
    Given RELAY_GATE_CONFIG_DIR に final-crosscheck.env が無い
    When final-crosscheck-runner.sh を業務上の引数なしで実行する
    Then 終了コード 2 で終了する
    And stderr に "error: config file not found path: " で始まる行が出る
    And final_crosscheck_requests に行は登録されない

  Scenario: 未知のオプションを渡す
    When final-crosscheck-runner.sh --business-date 2026-08-30 を実行する
    Then 終了コード 2 で終了する
    And stderr に "error: unknown option option=--business-date" が出る
    And final_crosscheck_requests に行は登録されない

  Scenario: 動いている検証側が終わってから確報比較依頼を登録する(SPEC-018-04)
    Given 検証側がまだ動いている
    When 確報クロスチェックを起動する
    Then 検証側が終わってから、確報比較依頼が登録される

  Scenario: 成功していない検証側を標準エラーに出し終了コードは変えない(SPEC-018-04)
    Given 検証側が失敗している
    When 確報クロスチェックを起動する
    Then 成功していない検証側の run_id が標準エラーに出て、終了コードは比較ツールのままである
