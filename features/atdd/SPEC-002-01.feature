# source: docs/usdm/latest/requirements.yaml#requirements[REQ-002].specifications[SPEC-002-01].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)。bootstrap P7 生成
Feature: SPEC-002-01 facade は (1) foreground slot を起動し、(2) 検証の受け持ち(管理 DB への登録、background slot の起動、foreground 側の完了通知)を別のプロセスとして切り離して起動し、(3) その成否と完了を待たずに foreground の PID だけを待機する、という順序を固定する。background slot は foreground が始まったことを確かめてから起動する。成果物の置き場に書けないときは、記録をあきらめ、foreground だけを動かして出力をそのまま流す。検証の受け持ちに必要な設定の不備、管理 DB の停止、background slot の起動失敗では、foreground を止めず、応答も変えない。foreground slot の設定の不備、ジョブマップに JOB_ID が無いこと、foreground がちょうど 1 slot でないことは、これまでどおりエラーで終わる

  REQ-002: facade は foreground slot を先に起動し、background slot と速報クロスチェックの不備や遅れに影響されずに、foreground の結果だけを待機して呼び出し元へ返すこと

  @atdd_SPEC-002-01-1
  Scenario: SPEC-002-01-1
    Given BLUE_MODE=foreground, GREEN_MODE=background
    When facade を起動する
    Then blue が先に起動され、その後 green が background で起動され、facade は blue の終了のみを待機する

  @atdd_SPEC-002-01-2
  Scenario: SPEC-002-01-2
    Given 管理 DB が停止している
    When 並行稼働モードで facade を起動する
    Then blue の標準出力・標準エラー・終了コードがそのまま返り、その回の速報比較依頼は作られない

  @atdd_SPEC-002-01-3
  Scenario: SPEC-002-01-3
    Given green の runner の実体が無い
    When 並行稼働モードで facade を起動する
    Then blue の結果がそのまま返り、green を起動できなかったことが異常の一覧に残る

  @atdd_SPEC-002-01-4
  Scenario: SPEC-002-01-4
    Given 管理 DB が接続後に応答しない
    When blue が終了する
    Then 管理 DB の応答を待たずに blue の結果が返る

  @atdd_SPEC-002-01-5
  Scenario: SPEC-002-01-5
    Given foreground slot が長時間実行中
    When 実行状況を確認する
    Then background slot は foreground と同時に実行されている

  @atdd_SPEC-002-01-6
  Scenario: SPEC-002-01-6
    Given 成果物の置き場に書けない
    When 起動する
    Then foreground の実装が動いて結果が返り、記録できなかったことが標準エラーに出る
