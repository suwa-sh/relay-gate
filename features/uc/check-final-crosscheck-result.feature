# source: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/確報クロスチェック結果を確認する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 確報クロスチェック結果を確認する

  Scenario: 終了コード 0 で日次整合性 OK と判断する(SPEC-005-05)
    Given ジョブスケジューラの確報ジョブ定義が final-crosscheck-runner.sh を業務上の引数なしで起動した
    And 依頼 20260830T210000-final-7b2c9e1f が exit_code=0 stdout="all 42 targets matched\n" で SUCCEEDED になった
    When 運用者がジョブスケジューラの実行履歴で確報ジョブの結果を参照する
    Then 終了コードは 0、標準出力は "all 42 targets matched\n" である
    And 運用者はその日の日次整合性を OK と判断し、速報比較結果(rapid-crosscheck-result.sh)の内容にかかわらずリリース判断の正本にする

  Scenario: 終了コード 3 で比較 NG と判断する(SPEC-006-03)
    Given 依頼が exit_code=3 stdout="diff found: 12 rows\n" stderr="warn: table T_ORDER differs\n" で FAILED になった
    When 運用者がジョブスケジューラの実行履歴で確報ジョブの結果を参照する
    Then 終了コードは 3、標準出力に "diff found: 12 rows" が含まれる
    And 標準出力・標準エラーに "FAILED" "difference_count" "report_uri" は含まれない
    And 運用者は比較 NG として差分の原因調査に進む

  Scenario: 終了コード 6 で実行エラーと判断し再実行する(SPEC-009-04)
    Given 依頼が exit_code=6 stderr="error: compare tool failed to connect target db\n" で FAILED になった
    When 運用者がジョブスケジューラの実行履歴で確報ジョブの結果を参照する
    Then 終了コードは 6、標準エラーに "error: compare tool failed to connect target db" が含まれる
    And 運用者は原因を取り除いた後、background-rerun.sh を使わずジョブスケジューラから確報ジョブを直接再実行する
    And 追跡はジョブスケジューラの実行履歴と relay-gate の final-crosscheck-runner.sh.log / final_crosscheck_requests で行える(SPEC-012-02)
