# source: docs/usdm/latest/requirements.yaml#requirements[REQ-018].specifications[SPEC-018-02].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)
Feature: SPEC-018-02 前の検証側が正常に終わらなかったとき、または上限まで待っても終わらないときも、次の検証側を起動して、成功しなかった前の実行を記録に残す

  REQ-018: background slot を本番の実績と同じ順番で動かし、前の検証側の結果を使うジョブの速報比較・確報比較が、順番の入れ替わりだけで食い違わないようにすること

  @atdd_SPEC-018-02-1
  Scenario: SPEC-018-02-1
    Given 前のジョブの検証側が失敗している
    When 次のジョブの検証側を起動する
    Then 次の検証側の実装は動き、成功しなかった前の実行が記録に残る

  @atdd_SPEC-018-02-2
  Scenario: SPEC-018-02-2
    Given 前のジョブの検証側が、待つ上限を過ぎても終わらない
    When 次のジョブの検証側を起動する
    Then 次の検証側の実装は動き、前が終わらなかったことが記録に残る
