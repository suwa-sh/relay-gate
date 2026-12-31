# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/コンテナで業務ジョブを見届ける/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: コンテナで業務ジョブを見届ける

  Scenario: コンテナでもコンテナなしと同じ形の成果物が残る(SPEC-015-01)
    Given 業務処理のイメージに relay-gate の本体を重ねたコンテナがあり、成果物の置き場をマウントしている
    When 番人を最初のプロセスとして JOB001 を起動する
    Then マウントした置き場に stdout.log / stderr.log / exitcode.txt が残り、番人の終了コードは exitcode.txt の値と一致する

  Scenario: コンテナを使わないときは番人なしで動く(SPEC-015-01)
    Given コンテナを使わない環境である
    When relay-gate.env の LAUNCH_WITH=host のまま relay-gate.sh JOB001 を起動する
    Then 番人は起動されず、これまでと同じ結果が返る

  Scenario: 実装から見える PATH は元の値である(SPEC-015-02)
    Given relay-gate のコマンドを同梱した構成で、実装は PATH を標準出力に出す
    When 番人から JOB001 を起動する
    Then 標準出力の PATH は、業務処理のイメージの元の値である

  Scenario: コマンドが足りなければイメージの作成が失敗する(SPEC-015-03)
    Given Containerfile のテンプレートで、土台のイメージに flock が無い
    When イメージを作る
    Then イメージの作成は確認の行で失敗し、標準エラーに "missing: flock" が出る

  Scenario: コンテナを使わないサーバーでも足りないコマンドが分かる(SPEC-015-03)
    Given コンテナを使わないサーバーに flock と setsid が無い
    When 作成ガイドの確認の行をそのサーバーで実行する
    Then 標準エラーに flock と setsid の両方の名前が出て、終了コード 1 で終わる

  Scenario: facade が異常終了しても本番の終了コードを返す(SPEC-015-02)
    Given 番人のもとで foreground の実装が実行中である
    When facade を強制終了する
    Then 実装は最後まで動き、番人は標準エラーに成果物の場所を 1 行出して、実装の終了コードで終わる
    And 実装の出力は成果物の置き場の stdout.log / stderr.log に残る

  Scenario: 中継の途中で facade が異常終了しても終了コードは変わらない
    Given facade が foreground の出力を中継している
    When facade を強制終了する
    Then 番人は出力を出し直さず、標準エラーに成果物の場所を 1 行出して、実装の終了コードで終わる

  Scenario: facade と runner が消えても本番の終了コードを返す
    Given 番人のもとで、手元の foreground の実装が実行中である
    When facade と foreground の runner を強制終了し、そのあと実装が終了コード 4 で終わる
    Then 番人は実装の終わりを待ち、終了コード 4 で終わる

  Scenario: 停止の要求で処理を止める
    Given 番人のもとで foreground の実装が実行中である
    When 番人へ TERM を送る
    Then 実装のプロセスグループが消え、aborted.txt が公開され、番人は終了コード 6 で終わり、標準エラーの最後の行が "relay-gate: status=aborted" で始まる

  Scenario: 端末の切断では実行を続ける
    Given 番人のもとで foreground の実装が実行中である
    When 番人へ HUP を送る
    Then 実装は最後まで動き、番人は実装の終了コードで終わる

  Scenario: INT でも処理を止めて 6 で終わる
    Given 番人のもとで foreground の実装が実行中である
    When 番人へ INT を送る
    Then 実装のプロセスグループが消え、aborted.txt が公開され、番人は終了コード 6 で終わり、標準エラーの最後の行が "relay-gate: status=aborted" で始まる

  Scenario: 検証が止まらなくても本番の結果をすぐに返す
    Given 本番のコンテナと検証用のコンテナを同じ run_id で起動し、background の実装は終わらない
    When foreground の実装が 0 で終わる
    Then 本番のコンテナは 10 秒以内に終了コード 0 で終わり、検証用のコンテナは動き続ける

  Scenario: 1 つのコンテナだけで起動すると、検証を動かさず異常として知らせる
    Given GREEN_MODE=background で、番人を --only なしで起動する
    When JOB001 が終わり、hang-detector.sh を実行する
    Then foreground の結果はそのまま返り、green の skipped.txt は reason=single-container で、kind=verification-not-started の alert が 1 行出る

  Scenario: 検証用のコンテナが動いていても、本番が途中で消えたことに気づく
    Given 本番のコンテナと検証用のコンテナを同じ run_id で起動し、background の実装は実行中である
    When 本番のコンテナを強制終了し、hang-detector.sh を実行する
    Then kind=run-vanished の alert が 1 行出て、検証用のコンテナは動き続ける
