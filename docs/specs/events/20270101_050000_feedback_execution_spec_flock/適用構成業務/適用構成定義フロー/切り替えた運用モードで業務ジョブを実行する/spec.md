# 切り替えた運用モードで業務ジョブを実行する

## 概要

運用者が、基盤適用設計者の定義した feature flag・runner・ジョブマップ・比較定義に基づき、ジョブスケジューラのジョブ定義を変更せずに、並行稼働・新実装の単独本番・次世代実装との並行稼働の各運用モードで業務ジョブを実行し、その結果(ジョブスケジューラ応答)と、本番に関わる異常の知らせ(ハング検知ジョブの失敗。ジョブスケジューラのジョブ監視・障害通知)を受け取り、検証側の異常は異常の一覧で確かめる。この UC は運用者視点の「読む」UC であり、relay-gate 側の処理は運用モードごとの facade の振る舞いと見え方の契約である。

## データフロー

```mermaid
graph LR
  CFG["基盤適用設計者\nfeature flag / runner / ジョブマップ / 比較定義"]
  subgraph SCHED["ジョブスケジューラ"]
    JOB["業務ジョブ定義(不変)\nrelay-gate.sh JOB_ID PARAM..."]
    HIST["実行結果\n標準出力 / 標準エラー / 終了コード"]
  end
  subgraph FACADE["tier-facade"]
    P["presentation\nfacade.sh(入力検証 → 無加工中継)"]
    U["usecase\n運用モードごとの slot 起動と待機"]
    R["repository\nFeatureFlagConfig(起動のたびに読む)"]
    P --> U
    U --> R
  end
  subgraph FS["FS(設定ファイル)"]
    FF[("feature-flag.env")]
  end
  subgraph HANG["ハング検知ジョブ(ジョブスケジューラの定期ジョブ)"]
    ALERT["hang-detector.sh\n終了コード 0 / 6 + 標準エラーの alert 行\n(検証側の異常は list-anomalies.sh の一覧)"]
  end
  CFG -->|"ファイル書き込み"| FF
  JOB -->|"引数"| P
  R -->|"ファイル読み込み"| FF
  P -->|"無加工中継"| HIST
  ALERT -->|"本番に関わる異常はジョブ監視・障害通知\n検証側の異常は一覧"| OPS["運用者"]
  HIST -->|"参照"| OPS
```

| レイヤー | データモデル | 変換内容 |
|---------|------------|---------|
| 基盤適用設計者 | 設定ファイル | 運用モードを feature flag の組合せで表現(UC「feature flag を設定する」) |
| presentation / usecase | facade.sh | 起動のたびに feature flag を読み、運用モードに応じた slot を起動し foreground を中継(UC「slot 実行モードを選択して runner を起動する」「foreground slot の結果をジョブスケジューラへ中継する」) |
| ジョブスケジューラ | 実行結果 | 運用モードによらず同じ 3 チャネル |
| ハング検知ジョブ | 終了コードと alert 行 | 本番に関わる異常はハング検知ジョブの失敗(6)として届く(全モード)。background slot と速報の異常は異常の一覧に残る(並行稼働 / 次世代並行稼働のみ) |

## 処理フロー

```mermaid
sequenceDiagram
  actor Designer as 基盤適用設計者
  actor Ops as 運用者
  participant Sched as ジョブスケジューラ
  box rgb(240,255,240) tier-facade
    participant Facade as facade.sh
  end
  participant FS as FS(feature-flag.env)
  participant Hang as ハング検知ジョブ(hang-detector.sh)

  Designer->>FS: 運用モードに応じた feature flag(validate-config.sh で検証済み)
  Note over Sched: ジョブ定義は relay-gate.sh JOB001 のまま変更しない
  Sched->>Facade: relay-gate.sh JOB001(relay-gate.sh が facade.sh を呼ぶ)
  Facade->>FS: feature flag を読む(起動のたび)
  alt 運用モード: 並行稼働(blue foreground / green background / 速報 background)
    Facade->>Facade: blue を foreground 起動 → 検証の受け持ちが green を background 起動 → blue を待機
    Facade-->>Sched: blue の結果
    Hang-->>Ops: green / 速報の異常は alert 行と異常の一覧。本番に関わる異常は終了コード 6(ジョブ監視・障害通知)
  else 運用モード: 新実装の単独本番(blue off / green foreground / 速報 off)
    Facade->>Facade: green を foreground 起動 → 待機(管理 DB に触れない)
    Facade-->>Sched: green の結果
    Note over Hang: 検証側の異常は無い。本番に関わる異常だけを知らせる
  else 運用モード: 次世代実装との並行稼働(blue background / green foreground / 速報 background)
    Facade->>Facade: green を foreground 起動 → 検証の受け持ちが blue を background 起動 → green を待機
    Facade-->>Sched: green の結果
    Hang-->>Ops: blue / 速報の異常は alert 行と異常の一覧。本番に関わる異常は終了コード 6(ジョブ監視・障害通知)
  end
  Ops->>Sched: 実行結果を確認(UC「業務ジョブの実行結果を確認する」)
```

## バリエーション一覧

| バリエーション名 | 値 | 処理内容 | 適用 tier | 適用箇所 |
|----------------|---|---------|----------|---------|
| 運用モード | 並行稼働 | blue foreground / green background / 速報 background。応答 = blue。異常の一覧 = green / 速報の異常 | tier-facade | facade.sh |
| 運用モード | 新実装の単独本番 | blue off / green foreground / 速報 off。応答 = green。検証側の異常は無い。管理 DB 不要 | tier-facade | facade.sh |
| 運用モード | 次世代実装との並行稼働 | blue background / green foreground / 速報 background。応答 = green。異常の一覧 = blue / 速報の異常。blue の runner・実装版(BLUE_RUNNER / BLUE_IMPL)は旧 green のもの、green の runner・実装版(GREEN_RUNNER / GREEN_IMPL)は次世代実装 | tier-facade | facade.sh |
| 実装スロット | blue / green | 運用モードごとに役割(応答元 / 比較対象 / 停止)が変わる | tier-facade | facade.sh |
| slot 実行モード | foreground / background / off | 運用モードの構成要素 | tier-facade | facade.sh |
| 速報クロスチェックモード | foreground / background / off | 並行稼働系は off 以外(background)、単独本番は off。facade は「off か off 以外か」だけで判定する(foreground と background の挙動差は区別しない) | tier-facade | facade.sh |
| 設定所有区分 | feature flag / slot ジョブマップ / 速報クロスチェック設定 / 確報クロスチェック worker 設定 / 適用文書 | 切り替えで触るのは feature flag(と世代交代時の runner・ジョブマップ)。ジョブ定義は触らない | tier-facade | repository `feature_flag_config` |
| ジョブスケジューラ起動ジョブ種別 | 業務ジョブ(facade) | 運用モードによらず同じジョブ定義 | tier-facade | presentation `facade.sh` |

## 分岐条件一覧

| 条件名 | 判定ルール | 適用 tier | 適用箇所 | BDD Scenario |
|--------|----------|----------|---------|-------------|
| foreground slot 排他 | どの運用モードも foreground は 1 slot。両 foreground の feature flag は validate-config.sh と facade の両方が拒否する | tier-facade | facade.sh / validate-config.sh | 誤った運用モード設定は業務ジョブを起動せずに止まる |
| 設定所有区分 | 運用モードの切り替えは feature flag の変更だけ。ジョブスケジューラのジョブ定義・relay-gate.sh・facade.sh・比較規約は変更しない | tier-facade | feature-flag.env | ジョブ定義を変えずに並行稼働から単独本番へ切り替える(SPEC-001-03) |
| facade の責務限定 | facade は起動のたびに feature flag を読むため、設定変更は次回の起動から反映される(実行中の run には影響しない) | tier-facade | facade.sh | feature flag の変更は次回起動から反映される |
| 起動先の切り替え | 業務ジョブの入口は起動スクリプト(relay-gate.sh)の 1 つとし、コンテナを使うかどうかは、その設定 1 か所で人が選ぶ。自動では切り替えない | tier-facade | 起動スクリプトの設定 | 設定を変えるだけでコンテナの起動に移り、ジョブ定義は変わらない(SPEC-015-01) |

## 計算ルール一覧

| 計算名 | 入力情報 | 計算式/ロジック | 出力情報 | 適用 tier |
|--------|---------|---------------|---------|----------|
| 運用モード名 | BLUE_MODE、GREEN_MODE、RAPID_CROSSCHECK_MODE | UC「feature flag を設定する」の `derive_operation_mode` と同じ(parallel / green_only / next_gen_parallel / custom)。実行ログに記録 | operation_mode | tier-facade |

## 状態遷移一覧

| 状態モデル | 遷移元 | 遷移先 | トリガー | 事前条件 | 事後処理 | 適用 tier |
|-----------|--------|--------|---------|---------|---------|----------|
| 該当なし | — | — | 読む UC。状態遷移は UC「slot 実行モードを選択して runner を起動する」等に含まれる | — | — | — |

## 関連 RDRA モデル

| モデル種別 | 要素名 | 関連 |
|-----------|--------|------|
| 業務 | 適用構成業務 | この UC が属する業務 |
| BUC | 適用構成定義フロー | この UC を含む BUC |
| アクター | 運用者 | 受益者(切り替え後に実行する) |
| 情報 | feature flag 設定 | 運用モードの正本 |
| 情報 | ジョブ起動要求 | 不変のジョブ定義 |
| 情報 | ジョブスケジューラ応答 | 運用モードによらず同じ 3 チャネル |
| 情報 | 監視記録 | background / 速報の異常の判定結果。運用者へはハング検知ジョブの終了コードと標準エラーの alert 行で届く |
| 条件 | foreground slot 排他 / 設定所有区分 / facade の責務限定 / 起動先の切り替え | 分岐条件一覧を参照 |
| 画面 | facade 運用モード出力(→ CLI 出力) | ジョブスケジューラ応答と実行ログの operation_mode |
| イベント | 運用モード別の業務ジョブ起動 / 運用モード別のハング検知ジョブ異常終了の受信 | 起動 / 通知 |
| 外部システム | ジョブスケジューラ | 業務ジョブの起動元。ハング検知ジョブの失敗(設定した場合は警告終了も)をジョブ監視・障害通知で運用者へ届ける |

## 関連 USDM

| REQ ID | SPEC ID | 対応 BDD Scenario |
|---|---|---|
| REQ-001 | SPEC-001-01 | 並行稼働モードで業務ジョブを実行する(SPEC-001-03) |
| REQ-001 | SPEC-001-03 | 並行稼働モードで業務ジョブを実行する(SPEC-001-03) / 単独本番モードで業務ジョブを実行する(SPEC-001-03) / ジョブ定義を変えずに並行稼働から単独本番へ切り替える(SPEC-001-03) |
| REQ-001 | SPEC-001-04 | 次世代並行稼働モードで業務ジョブを実行する(SPEC-001-04) |
| REQ-005 | SPEC-005-04 | 単独本番モードで業務ジョブを実行する(SPEC-001-03) / 並行稼働モードで業務ジョブを実行する(SPEC-001-03) ※ 単独本番モード = off(管理 DB に触れない)、並行稼働モード = background(完了通知と速報比較)。foreground の AC は同じ挙動として UC〈slot 実行モードを選択して runner を起動する〉で覆う |
| REQ-013 | SPEC-013-01 | ジョブ定義を変えずに並行稼働から単独本番へ切り替える(SPEC-001-03) |
| REQ-015 | SPEC-015-01 | 起動スクリプトは facade が強制終了されても本番の本当の終了コードを返す(SPEC-015-01) |
| REQ-015 | SPEC-015-01 | 設定を変えるだけでコンテナの起動に移り、ジョブ定義は変わらない(SPEC-015-01) |

> 機械可読の正本は `spec-event.yaml` の `use_cases[].usdm`(本表と同内容)。「対応 BDD Scenario」列は本 UC の `Scenario:` 名(接尾の SPEC ID を含む完全名)を「 / 」で区切って列挙し、Scenario 名以外の補足は「※」以降に置く。区切りは人が読む用で、Scenario 名自体に「 / 」を含むものがあるため機械分割には使わず、機械照合は `spec-event.yaml` の `scenarios[]` を使う。

## E2E 完了条件(BDD)

### 正常系

```gherkin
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
    And hang-detector.sh は標準エラーに "alert: level=warning kind=background-exec-error run_id=<run_id> role=green job_id=JOB001 elapsed_minutes=<n>" を 1 行出し、既定では終了コード 0 で終わる
    And list-anomalies.sh の一覧に、その run_id の行が残る
```

### 異常系

```gherkin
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
```

## ティア別仕様

- [facade / slot runner ティア](tier-facade.md)

### 統合契約

- [CLI コマンド契約](../../../_cross-cutting/api/cli-command-contract.yaml)(`facade.sh` を uses。`hang-detector.sh` の終了コードと alert 行を参照する。定義は tier-ops)
- 関連: [ハング検知ジョブの異常終了を確認する](../../../実行監視業務/background%20実行監視フロー/ハング検知ジョブの異常終了を確認する/spec.md) / [feature flag を設定する](../feature%20flag%20を設定する/spec.md) / [slot 実行モードを選択して runner を起動する](../../../実装切替業務/実装切替ジョブ実行フロー/slot%20実行モードを選択して%20runner%20を起動する/spec.md) / [業務ジョブの実行結果を確認する](../../../実装切替業務/実装切替ジョブ実行フロー/業務ジョブの実行結果を確認する/spec.md)
