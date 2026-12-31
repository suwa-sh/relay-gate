# source: docs/usdm/latest/requirements.yaml#requirements[REQ-017].specifications[SPEC-017-01].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)。bootstrap P7 生成
Feature: SPEC-017-01 facade と runner は、同じ JOB_ID と同じ引数の実行が動いているかを確かめず、起動を止めない。手作業の起動とスケジューラの起動が重なれば、どちらも動く。run_id は起動ごとに別なので、成果物と記録は混ざらない。結果不明の後にもう一度起動しても止めない。二重に動くと困るジョブは、ジョブスケジューラの多重起動の制御で防ぎ、手作業で起動する前に異常の一覧で前の業務処理の状態を確かめる

  REQ-017: 同じジョブの重なりを relay-gate では止めず、ジョブスケジューラの多重起動の制御に任せること

  @atdd_SPEC-017-01-1
  Scenario: SPEC-017-01-1
    Given 同じ JOB_ID と引数の foreground が実行中
    When もう一度起動する
    Then 2 つ目の実装も起動され、それぞれの成果物が別の run_id で残る

  @atdd_SPEC-017-01-2
  Scenario: SPEC-017-01-2
    Given 前回が結果不明で終わった
    When 同じ JOB_ID と引数で起動する
    Then 実装が起動される
