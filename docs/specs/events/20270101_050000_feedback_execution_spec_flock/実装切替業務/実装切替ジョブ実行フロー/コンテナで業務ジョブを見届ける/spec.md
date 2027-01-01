# コンテナで業務ジョブを見届ける

## 概要

コンテナを使うときだけの UC。業務ジョブの入口はどちらも起動スクリプト `relay-gate.sh` で、ジョブ定義は同じにする。標準のコンテナなしでは、起動スクリプトが `facade.sh` を呼び、番人は使わない。
コンテナの最初のプロセスとして番人(`entrypoint.sh`)が facade を起動し、本番(foreground)の実装が終わるまで見届ける。
番人が行うのは、起動する、待つ、停止を伝える、終了コードを返す、の 4 つだけとする。
facade だけが異常終了しても、本番を最後まで待ち、本当の終了コードを呼び出し元へ返す。このときの出力は、成果物の置き場に残る。
本番の結果が決まったら、検証側の終了を待たずに終わる。検証は、起動スクリプトが別のコンテナで動かす。
停止の要求(TERM / INT)は停止処理へつなぎ、端末の切断(HUP)では実行を続ける。
番人はコンテナの操作コマンドを呼ばない。
relay-gate が使うコマンドの一覧と確認の行は、イメージ作成ガイドと Containerfile のテンプレートに載せる(契約 `runtime_prerequisites.required_commands`)。
SELinux が有効なサーバーでは、マウントする場所にコンテナ用のラベルが付いていることを前提とする(契約 `shared_rules.artifact_root_entries.selinux`、spec-decision-061)。

## データフロー

```mermaid
graph LR
  SC["起動スクリプト\n(コンテナの作成と削除)"]
  subgraph C["業務処理のイメージ + relay-gate の本体"]
    G["entrypoint.sh\n(最初のプロセス)"]
    F["facade.sh"]
    RN["foreground の runner"]
    IM["実装"]
    G --> F
    F --> RN
    RN --> IM
  end
  subgraph C2["検証用の別のコンテナ(--only background)"]
    G2["entrypoint.sh"]
    VR["検証の受け持ちと background"]
    G2 --> VR
  end
  SC -->|"本番の終了を待たずに起動"| G2
  VR -->|"foreground の結果を読む"| AR
  AR[("成果物の置き場(マウント)\nstdout.log / stderr.log / exitcode.txt\nrunning.lock")]
  SC -->|"引数・設定のマウント"| G
  RN -->|"結果"| AR
  G -->|"終わりを待ち、終了コードを読む"| AR
  G -->|"出力と終了コード"| SC
```

## 処理フロー

```mermaid
sequenceDiagram
  participant S as 起動スクリプト
  box rgb(240,255,240) tier-facade
    participant G as entrypoint.sh
    participant F as facade.sh
    participant R as foreground の runner
  end
  participant A as 成果物の置き場
  S->>G: コンテナを作り、番人を起動(引数は facade.sh と同じ)
  G->>F: 起動(run_id を渡す)
  F->>A: running.lock を持つ
  F->>R: 起動(running.lock を引き継ぐ)
  R->>A: 実装の結果を公開(exitcode.txt が最後)
  alt facade が中継して終わる
    F-->>G: 出力と終了コード
  else facade が先に異常終了
    G->>A: running.lock が外れるのを待つ(本番が終わるまで外れない)
    G->>A: 終了コードを読む(exitcode.txt、無ければ impl-exitcode.txt)
    G-->>S: 成果物の場所を標準エラーに 1 行出す(出力は中継しない)
  end
  Note over G: 検証側の終了は待たない
  G-->>S: foreground の終了コード
  opt 実行中に TERM / INT
    S->>G: 停止の要求
    G->>F: TERM を渡す(facade がいなければ stop-requested.txt を書く)
    F->>R: 停止処理(TERM、待ち、KILL、確認)
    G-->>S: 6(status=aborted、確かめられなければ stop-unconfirmed)
  end
```

## バリエーション一覧

| バリエーション名 | 値 | 処理内容 | 適用 tier | 適用箇所 |
|----------------|---|---------|----------|---------|
| slot 実行モード | foreground | 終了コードと出力の返却の対象 | tier-facade | 番人の終了コード |
| slot 実行モード | background(`--only background`) | 検証用のコンテナの番人が終了まで待つ。結果は本番の呼び出し元へ返さない | tier-facade | 番人の待ち合わせ |
| slot 実行モード | background(`--only` なし) | 起動しない。skipped.txt に reason=single-container を残し、見回りが知らせる | tier-facade | 検証の受け持ちの起動可否 |

## 分岐条件一覧

| 条件名 | 判定ルール | 適用 tier | 適用箇所 | BDD Scenario |
|--------|----------|----------|---------|-------------|
| slot 起動順序 | facade が異常終了しても、running.lock が外れるまで待つ。検証側の終了は待たない | tier-facade | 番人の待ち合わせ | facade が異常終了しても本番の終了コードを返す(SPEC-015-02) / facade と runner が消えても本番の終了コードを返す / 検証が止まらなくても本番の結果をすぐに返す |
| ジョブスケジューラ応答の決定 | 出力を中継するのは facade だけ。facade が先に消えたら、番人は出力を出し直さず、成果物の場所を 1 行出して本番の終了コードを返す | tier-facade | 番人の終わり方 | 中継の途中で facade が異常終了しても終了コードは変わらない |
| slot 中止可否判定 | 停止の対象は、その run の処理だけ。検証用のコンテナの処理は stop-requested.txt で止める | tier-facade | 停止処理 | 停止の要求で処理を止める |

## 計算ルール一覧

| 計算名 | 入力情報 | 計算式/ロジック | 出力情報 | 適用 tier |
|--------|---------|---------------|---------|----------|
| 番人の終了コード | facade の終了コード、foreground の exitcode.txt / impl-exitcode.txt | facade が自分で終わればその値。facade がシグナルで消えたら、running.lock が外れたあとに exitcode.txt、無ければ impl-exitcode.txt の値、どちらも無ければ 6(status=result-unknown) | 終了コード | tier-facade |
| PATH の復元 | コンテナの起動時の PATH | relay-gate のコマンドを同梱した構成だけ、元の値を RELAY_GATE_JOB_PATH に残し、実装を起動する直前に戻す | 実装から見える PATH | tier-facade |

## 状態遷移一覧

| 状態モデル | 遷移元 | 遷移先 | トリガー | 事前条件 | 事後処理 | 適用 tier |
|-----------|--------|--------|---------|---------|---------|----------|
| slot 実行 | RUNNING | ABORTED | TERM / INT を受けて停止を確かめた | foreground が RUNNING | aborted.txt を公開する | tier-facade |

## 関連 RDRA モデル

| モデル種別 | 要素名 | 関連 |
|-----------|--------|------|
| 業務 | 実装切替業務 | この UC が属する業務 |
| BUC | 実装切替ジョブ実行フロー | この UC を含む BUC |
| 情報 | Runner Result | 終わりを待つ対象 |
| 条件 | slot 起動順序 / ジョブスケジューラ応答の決定 / slot 中止可否判定 | 分岐条件一覧を参照 |
| 外部システム | ジョブスケジューラ | 起動スクリプトを通して結果を受け取る |

## 関連 USDM

| REQ ID | SPEC ID | 対応 BDD Scenario |
|--------|---------|------------------|
| REQ-015 | SPEC-015-02 | facade が異常終了しても本番の終了コードを返す(SPEC-015-02) / 実装から見える PATH は元の値である(SPEC-015-02) / 停止の要求で処理を止める |
| REQ-004 | SPEC-004-04 | 検証が止まらなくても本番の結果をすぐに返す |
| REQ-015 | SPEC-015-01 | コンテナでもコンテナなしと同じ形の成果物が残る(SPEC-015-01) / コンテナを使わないときは番人なしで動く(SPEC-015-01) |
| REQ-015 | SPEC-015-03 | コマンドが足りなければイメージの作成が失敗する(SPEC-015-03) / コンテナを使わないサーバーでも足りないコマンドが分かる(SPEC-015-03) |
| REQ-010 | SPEC-010-03 | 停止の要求で処理を止める / 端末の切断では実行を続ける / INT でも処理を止めて 6 で終わる |

> 機械可読の正本は `spec-event.yaml` の `use_cases[].usdm`(本表と同内容)とする。

## E2E 完了条件(BDD)

### 正常系

```gherkin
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
```

### 異常系

```gherkin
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
```

## ティア別仕様

- [facade / slot runner ティア](tier-facade.md)

### 統合契約

- [CLI コマンド契約](../../../_cross-cutting/api/cli-command-contract.yaml)(`entrypoint.sh`)
