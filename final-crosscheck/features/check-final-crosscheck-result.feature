# source: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/確報クロスチェック結果を確認する/tier-final-crosscheck.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 確報クロスチェック結果を確認する - 確報クロスチェックティア

  Scenario: 応答に 3 値だけが含まれる
    Given final-crosscheck.env に FINAL_POLL_INTERVAL_SEC=1 がある
    And 別プロセスが 3 秒後に、runner が登録した最新の依頼(requested_at が最大の行)を status=FAILED exit_code=3 stdout="diff found: 12 rows\n" stderr="warn: table T_ORDER differs\n" に更新する(runner は起動のたびに新規 id を登録して polling するため、事前 INSERT した行は中継されない)
    When `final-crosscheck-runner.sh` を業務上の引数なしで実行して応答を確認する
    Then 終了コード 3 で stdout は "diff found: 12 rows\n"、stderr は "warn: table T_ORDER differs\n" と完全一致する
    And stdout と stderr に "status=" "final_crosscheck_id=" "difference_count" "report_uri" は含まれない

  Scenario: relay-gate 由来の終了コード 6 を標準エラーで区別できる
    Given final-crosscheck-worker.sh が停止しており、final-crosscheck.env に FINAL_POLL_INTERVAL_SEC=1 FINAL_POLL_LIMIT_SEC=2 がある
    When `final-crosscheck-runner.sh` を業務上の引数なしで実行する
    Then 終了コード 6 で stderr の 1 行目が "error: polling limit exceeded final_crosscheck_id=" で始まる
