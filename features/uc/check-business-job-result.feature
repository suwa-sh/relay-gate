# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/業務ジョブの実行結果を確認する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 業務ジョブの実行結果を確認する

  Scenario: 並行稼働中の応答は blue の結果だけである(SPEC-001-03)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background がある
    And blue の実装は stdout "blue ok" 終了コード 0、green の実装は stdout "green ok" 終了コード 0 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行し、運用者が実行履歴を確認する
    Then 標準出力は "blue ok" であり "green ok" を含まない
    And 終了コードは 0 である

  Scenario: 単独本番中の応答は green の結果である(SPEC-001-03)
    Given feature flag に BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off がある
    And green の実装は stdout "green ok" 終了コード 0 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行し、運用者が実行履歴を確認する
    Then 標準出力は "green ok" で終了コードは 0 であり、並行稼働時と同じ 3 チャネルだけで判定できる

  Scenario: 終了コードだけで成否を判定できる(SPEC-012-01)
    Given blue(foreground)の実装は終了コード 4、stderr "error: input file missing" で終了する
    When 運用者が実行履歴を確認する
    Then 終了コードは 4、標準エラーは "error: input file missing" である

  Scenario: 実行ログと成果物で run を追跡できる(SPEC-012-02)
    Given relay-gate.sh JOB001 が run_id=20260830T113000-JOB001-3f9a1c2e で実行された
    When 運用者が RELAY_GATE_LOG_DIR/facade.sh.log を run_id で grep する
    Then "slot started slot=green mode=background" と "slot started slot=blue mode=foreground" と "relay finished" の行が得られる
    And facade/20260830T113000-JOB001-3f9a1c2e/green/ に background の 3 ファイルがある

  Scenario: 速報が失敗しても応答は変わらない(SPEC-005-05)
    Given 並行稼働モードで blue は終了コード 0、速報比較依頼は FAILED(exit_code=3)になった
    When 運用者が実行履歴を確認する
    Then 終了コードは 0 であり、標準出力・標準エラーに速報の結果は含まれない
    And 速報の結果は rapid-crosscheck-result.sh --run-id <run_id> で別途参照する

  Scenario: background の失敗は応答に現れず異常の一覧で分かる
    Given 並行稼働モードで blue は終了コード 0、green(background)は終了コード 1 で終了した
    When 運用者が実行履歴を確認する
    Then 終了コードは 0 である
    And 次のハング検知ジョブ(hang-detector.sh)は、標準エラーに "alert: level=warning kind=background-exec-error" で始まる行を出し、既定では終了コード 3 で終わる
    And list-anomalies.sh の一覧に、その run_id の kind=background-exec-error の行が残る

  Scenario: relay-gate の都合で終わったときは状態の 1 行で次の操作が分かる(SPEC-012-01)
    Given blue(foreground)の実行が結果不明で終わった
    When 運用者が実行履歴の標準エラーの最後の行を読む
    Then その行は "relay-gate: status=result-unknown rerun=check run_id=<run_id>" で始まり、next に次の操作がある
