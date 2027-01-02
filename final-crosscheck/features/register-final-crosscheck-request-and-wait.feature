# source: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/確報比較依頼を登録して終端状態まで待機する/tier-final-crosscheck.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 確報比較依頼を登録して終端状態まで待機する - 確報クロスチェックティア

  Scenario: 業務上の引数なしで依頼を REQUESTED で登録して polling を開始する
    Given RELAY_GATE_CONFIG_DIR/final-crosscheck.env に FINAL_POLL_INTERVAL_SEC=1 FINAL_POLL_LIMIT_SEC=10 FINAL_DB_CONN_REF=relaygate-db がある
    And 別プロセスが 3 秒後に該当依頼を status=SUCCEEDED exit_code=0 stdout="all targets matched" stderr="" に更新する
    When `final-crosscheck-runner.sh` を業務上の引数なしで実行する
    Then final_crosscheck_requests に status=REQUESTED の行が INSERT され、その行に business_date 列・catalog_version 列は無い
    And 実行ログに "INFO request registered" と "INFO polling" の行が残る
    And 終了コード 0 で stdout に "all targets matched" が出る

  Scenario: polling 上限超過で終了コード 6
    Given final-crosscheck.env に FINAL_DB_CONN_REF=relaygate-db FINAL_POLL_INTERVAL_SEC=1 FINAL_POLL_LIMIT_SEC=2 がある
    And worker が稼働していない
    When `final-crosscheck-runner.sh` を業務上の引数なしで実行する
    Then 終了コード 6 で stderr に "error: polling limit exceeded" と "hint: the request is left unchanged" が出る
    And 該当依頼は status=REQUESTED のままである

  Scenario: 未知のオプション
    When `final-crosscheck-runner.sh --catalog-version v3` を実行する
    Then 終了コード 2 で stderr に "error: unknown option option=--catalog-version" が出る
    And final_crosscheck_requests に行は追加されない

  Scenario: worker だけが使うキーが無い・不正でも runner は止まらない
    Given RELAY_GATE_CONFIG_DIR/final-crosscheck.env が FINAL_DB_CONN_REF=relaygate-db、FINAL_POLL_INTERVAL_SEC=1、FINAL_POLL_LIMIT_SEC=10、FINAL_LEASE_MINUTES=abc の 4 行だけで、FINAL_COMPARE_COMMAND の行は無い
    And 別プロセスが 3 秒後に該当依頼を status=SUCCEEDED exit_code=0 stdout="all targets matched" stderr="" に更新する
    When `final-crosscheck-runner.sh` を業務上の引数なしで実行する
    Then final_crosscheck_requests に status=REQUESTED の行が INSERT され、終了コード 0 で stdout に "all targets matched" が出る
    And stderr に `error: option required` / `error: invalid value` で始まる行は無い

  Scenario: polling 上限が正の整数でない
    Given RELAY_GATE_CONFIG_DIR/final-crosscheck.env に FINAL_DB_CONN_REF=relaygate-db、FINAL_POLL_LIMIT_SEC=0 の行がある
    When `final-crosscheck-runner.sh` を業務上の引数なしで実行する
    Then 終了コード 2 で stderr は `error: invalid value key=FINAL_POLL_LIMIT_SEC value=0 path: $RELAY_GATE_CONFIG_DIR/final-crosscheck.env` と `hint: use a positive integer` の 2 行だけである
    And 管理 DB へは接続せず、final_crosscheck_requests に行は追加されない

  Scenario: 管理 DB に接続できない
    Given FINAL_DB_CONN_REF が解決できない接続先を指す
    When `final-crosscheck-runner.sh` を業務上の引数なしで実行する
    Then 終了コード 6 で stderr に "error: management db connection failed conn_ref=" で始まる行が出る
