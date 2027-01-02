# source: docs/specs/latest/適用構成業務/適用構成定義フロー/切り替えた運用モードで業務ジョブを実行する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 切り替えた運用モードで業務ジョブを実行する

  Scenario: 並行稼働モードで業務ジョブを実行する(SPEC-001-03)
    Given feature flag が BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background である
    And blue は終了コード 0、green は終了コード 0 で終了し速報比較は OK である
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then ジョブスケジューラは blue の結果(終了コード 0)を受け取る
    And その後のハング検知ジョブは終了コード 0 で終わり、標準エラーに alert 行を出さない
    And 実行ログに "operation_mode=parallel" が出る

  Scenario: 単独本番モードで業務ジョブを実行する(SPEC-001-03)
    Given feature flag が BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off である
    And 管理 DB の接続設定が無い
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then ジョブスケジューラは green の結果を受け取る
    And 速報クロスチェックは動作せず、管理 DB への接続は発生しない
    And 実行ログに "operation_mode=green_only" が出る

  Scenario: 次世代並行稼働モードで業務ジョブを実行する(SPEC-001-04)
    Given feature flag が BLUE_MODE=background GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=background である
    And BLUE_RUNNER は旧 green の実装用 runner、GREEN_RUNNER は次世代実装用 runner である
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then ジョブスケジューラは green(次世代)の結果を受け取る
    And blue は background で実行され、速報比較依頼が作成される
    And 実行ログに "operation_mode=next_gen_parallel" が出る

  Scenario: ジョブ定義を変えずに並行稼働から単独本番へ切り替える(SPEC-001-03)
    Given ジョブスケジューラのジョブ定義が relay-gate.sh JOB001 で、並行稼働モードで 1 回実行済みである
    When 基盤適用設計者が feature flag を BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off に変更し、ジョブスケジューラが同じジョブ定義で relay-gate.sh JOB001 を再度実行する
    Then 2 回目の応答は green の結果であり、blue は起動されない
    And ジョブスケジューラのジョブ定義・facade.sh・rapid-crosscheck-*.sh は変更されていない

  Scenario: feature flag の変更は次回起動から反映される
    Given 並行稼働モードで run_id=R1 の green(background)が実行中である
    When 基盤適用設計者が feature flag を単独本番モードに変更する
    Then R1 の green はそのまま実行を継続し、R1 の execution-spec.json は変わらない
    And 次の relay-gate.sh JOB001 の起動から単独本番モードで動く

  Scenario: 並行稼働モードで background の異常は異常の一覧に残る
    Given 並行稼働モードで blue は終了コード 0、green(background)は終了コード 1 で終了した
    When hang-detector.sh の定期ジョブが実行される
    Then ジョブスケジューラの応答は終了コード 0 のままである
    And hang-detector.sh は標準エラーに "alert: level=warning kind=background-exec-error run_id=<run_id> role=green job_id=JOB001 elapsed_minutes=<n>" を 1 行出し、既定では終了コード 3 で終わる
    And list-anomalies.sh の一覧に、その run_id の行が残る

  Scenario: 起動スクリプトは facade が強制終了されても本番の本当の終了コードを返す(SPEC-015-01)
    Given コンテナを使わず、起動スクリプトから起動した本番の実装が実行中である
    When facade だけが強制終了され、その後に本番の実装が 0 で終わる
    Then 起動スクリプトは本番の終わりを待ち、終了コード 0 を呼び出し元へ返す
    And 本番の出力は成果物の置き場に残り、標準エラーの 1 行でその場所が分かる

  Scenario: 設定を変えるだけでコンテナの起動に移り、ジョブ定義は変わらない(SPEC-015-01)
    Given ジョブ定義は relay-gate.sh JOB001 で、コンテナなしで 1 回実行済みである
    When relay-gate.env の LAUNCH_WITH を podman に変え、イメージのキーを書き、同じジョブ定義で起動する
    Then 本番はコンテナの中で動き、標準出力・標準エラー・終了コードの返り方と成果物の形はコンテナなしのときと同じである

  Scenario: 誤った運用モード設定は業務ジョブを起動せずに止まる
    Given 並行稼働モードの有効な feature flag(BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background と、実行可能な runner / worker を指すキー)のうち、基盤適用設計者が GREEN_MODE だけを誤って foreground に書き換えた(ほかのキーは有効なまま)
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then ジョブスケジューラは終了コード 2 と標準エラー "error: foreground slot must be exactly one blue_mode=foreground green_mode=foreground" を受け取る
    And blue も green も起動されない
