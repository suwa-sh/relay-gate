# source: docs/usdm/latest/requirements.yaml#requirements[REQ-018].specifications[SPEC-018-04].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)
Feature: SPEC-018-04 確報クロスチェックは、起動したときに動いている検証側が終わるのを上限まで待ってから、依頼を登録する。成功していない検証側があれば、その名前を標準エラーに出す。比較ツールの終了コードは変えない。待たない設定にもできる

  REQ-018: background slot を本番の実績と同じ順番で動かし、前の検証側の結果を使うジョブの速報比較・確報比較が、順番の入れ替わりだけで食い違わないようにすること

  @atdd_SPEC-018-04-1
  Scenario: SPEC-018-04-1
    Given 検証側がまだ動いている
    When 確報クロスチェックを起動する
    Then 検証側が終わってから、確報比較依頼が登録される

  @atdd_SPEC-018-04-2
  Scenario: SPEC-018-04-2
    Given 検証側が失敗している
    When 確報クロスチェックを起動する
    Then 成功していない検証側の run_id が標準エラーに出て、終了コードは比較ツールのままである
