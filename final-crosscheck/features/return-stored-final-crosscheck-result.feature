# source: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/保存済みの確報結果をジョブスケジューラへ返す/tier-final-crosscheck.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 保存済みの確報結果をジョブスケジューラへ返す - 確報クロスチェックティア

  Scenario: 保存済み 3 値を無加工で返す
    Given final_crosscheck_requests に final_crosscheck_id=20260830T210000-final-7b2c9e1f status=FAILED exit_code=3 stdout="diff found: 12 rows\n" stderr="warn: table T_ORDER differs\n" がある
    When `final-crosscheck-runner.sh` の relay_stored_result がこの依頼に対して実行される
    Then 終了コード 3 で stdout は "diff found: 12 rows\n"、stderr は "warn: table T_ORDER differs\n" と完全一致する
    And 実行ログに "INFO relay final_crosscheck_id=20260830T210000-final-7b2c9e1f status=FAILED exit_code=3" が残る

  Scenario: stdout が NULL でも 0 バイトで返す
    Given final_crosscheck_requests に status=SUCCEEDED exit_code=0 stdout=NULL stderr=NULL がある
    When relay_stored_result が実行される
    Then 終了コード 0 で stdout と stderr はともに 0 バイトである

  Scenario: exit_code が NULL の ABORTED
    Given final_crosscheck_requests に status=ABORTED exit_code=NULL stdout=NULL stderr=NULL がある
    When relay_stored_result が実行される
    Then 終了コード 6 で stdout と stderr はともに 0 バイトで、実行ログに "WARN relay without stored exit_code final_crosscheck_id=20260830T210000-final-7b2c9e1f status=ABORTED" が残る

  Scenario: exit_code が 255 を超える
    Given final_crosscheck_requests に status=FAILED exit_code=300 stdout="" stderr="" がある
    When relay_stored_result が実行される
    Then 終了コード 6 で実行ログに "ERROR exit_code out of range value=300" が残る
