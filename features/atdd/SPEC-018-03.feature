# source: docs/usdm/latest/requirements.yaml#requirements[REQ-018].specifications[SPEC-018-03].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)
Feature: SPEC-018-03 前の検証側を待っている間は、検証の未開始として知らせない。前の検証側の失敗でやり直すときは、前のジョブから順に通常のリランを使う。リランはほかの検証側を待たず、順番は運用者が決める

  REQ-018: background slot を本番の実績と同じ順番で動かし、前の検証側の結果を使うジョブの速報比較・確報比較が、順番の入れ替わりだけで食い違わないようにすること

  @atdd_SPEC-018-03-1
  Scenario: SPEC-018-03-1
    Given 次のジョブの検証側が、前の検証側の終わりを待っている
    When 見回りを動かす
    Then 待っている検証側は異常として知らせない

  @atdd_SPEC-018-03-2
  Scenario: SPEC-018-03-2
    Given 前のジョブの検証側が失敗し、次のジョブの検証側がそのまま動いた
    When 前のジョブから順に検証側をリランする
    Then どちらの検証側も正常に終わる
