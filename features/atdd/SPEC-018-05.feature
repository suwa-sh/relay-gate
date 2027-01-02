# source: docs/usdm/latest/requirements.yaml#requirements[REQ-018].specifications[SPEC-018-05].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)
Feature: SPEC-018-05 速報比較結果の参照で、検証側を動かしたときに成功していなかった前の実行を示し、差分が前の検証の失敗によるかもしれないことを分かるようにする

  REQ-018: background slot を本番の実績と同じ順番で動かし、前の検証側の結果を使うジョブの速報比較・確報比較が、順番の入れ替わりだけで食い違わないようにすること

  @atdd_SPEC-018-05-1
  Scenario: SPEC-018-05-1
    Given 前の検証側が失敗したまま動いた検証側の速報比較が終わっている
    When 速報比較結果を参照する
    Then 成功していなかった前の実行の run_id が出る
