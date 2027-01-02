# 片付いていない異常を一覧で見る

## 概要

運用者が、片付いていない異常と、最後に見回った日時を `list-anomalies.sh` で確かめる。
検証側の異常は、見つけた回にジョブスケジューラの警告終了として 1 度だけ知らせるため、その後の確認はこの一覧で行う。
それぞれの業務処理が、いま動いているか、止まっているか、確かめられないかと、本当の終了コードも示す。
これで、動いている、成功していた、失敗していた、不明を、一覧だけで見分けられる。
成果物、通知済みの印、起動時に残したプロセスの記録を読み、管理 DB を読まない。管理 DB が止まっていても使える。状態は変えない。

## データフロー

```mermaid
graph LR
  subgraph FS["成果物の置き場"]
    MK[("hang-detector-notified/\n通知済みの印")]
    RD[("facade/<run_id>/\noutcome.txt / exitcode.txt / aborted.txt")]
    LP[("最後に見回った日時")]
  end
  HD["hang-detector.sh"] -->|"見回りのたびに書く"| LP
  HD --> MK
  subgraph OPS["tier-ops"]
    LA["list-anomalies.sh"]
  end
  IP["実装のプロセスと記録\n(手元 / SSH 先)"] -->|"動いているか・終了コード"| LA
  MK --> LA
  RD --> LA
  LP --> LA
  LA -->|"一覧(TSV)"| OP["運用者"]
```

## 処理フロー

```mermaid
sequenceDiagram
  actor Op as 運用者
  box rgb(255,245,230) tier-ops
    participant LA as list-anomalies.sh
  end
  participant A as 成果物の置き場
  participant I as 実装の実行先(手元 / SSH 先)
  Op->>LA: list-anomalies.sh(--all / --limit N は任意)
  LA->>A: 最後に見回った日時、通知済みの印、対象の run の状態を読む
  alt 成果物の置き場を読めない
    LA-->>Op: error 1 行、終了コード 6
  else 読めた
    LA->>LA: 片付いたものを除き、error を先、同じ段階では古い順に並べ、--limit を当てる
    LA->>I: 終わったと分からない業務処理が動いているかと、終了コードの記録を確かめる(接続先ごとに 1 回、全体で 10 秒まで)
    I-->>LA: 動いている / 止まっている、終了コード(つながらなければ「確かめられない」)
    LA-->>Op: 1 行目に last_patrol_at、続けて異常を 1 件 1 行、終了コード 0
  end
```

## バリエーション一覧

| バリエーション名 | 値 | 処理内容 | 適用 tier | 適用箇所 |
|----------------|---|---------|----------|---------|
| 通知レベル | error | 本番に関わる異常。先に並べる | tier-ops | 一覧の並び順 |
| 通知レベル | warning | 検証側の異常。error の後に並べる | tier-ops | 一覧の並び順 |

## 分岐条件一覧

| 条件名 | 判定ルール | 適用 tier | 適用箇所 | BDD Scenario |
|--------|----------|----------|---------|-------------|
| CLI による提示 | 標準出力の一覧だけで、対象・段階・業務処理が動いているか・終了コード・再実行の可否・次に行うことが分かる | tier-ops | 一覧の列 | 本番と検証の異常を 1 つの一覧で見る(SPEC-012-01) |
| 監視は通知のみ | 一覧は状態を変えない | tier-ops | list-anomalies.sh | 管理 DB が止まっていても一覧を出す |

## 計算ルール一覧

| 計算名 | 入力情報 | 計算式/ロジック | 出力情報 | 適用 tier |
|--------|---------|---------------|---------|----------|
| 片付いたとみなす条件 | 通知済みの印、run の状態 | receiver-lost は中止されたとき、または知らせてから 7 日たったとき。run-vanished / result-unknown / stop-unconfirmed は、中止されたとき、または見回りが終了コードを確かめて続報を出してから 7 日たったとき(7 日は仮置き。契約 `foreground_kinds.list_removed`)。終了コードが分かっただけでは外さない。後の起動でも外さない。どれにも当たらなければ、ハウスキープが実行を消すまで残る。verification-not-started / compare-missing は、知らせてから 1 日たったとき(やり直す操作が無いため)。ほかの検証側の異常は、その slot のリランが成功したとき、中止されたとき、または印が COMPLETED になったとき。管理 DB の停止は回復したとき | 一覧に出すかどうか(--all はすべて出す) | tier-ops |
| 業務処理が動いているか | 実装の記録(手元 / SSH 先)、終了の記録 | 終わった記録があれば接続せずに stopped。無ければプロセスを確かめ、running / stopped。つながらない、時間切れ、記録が無いときは unknown。業務処理の起動に当たらない異常は `-`(契約 `list-anomalies.sh` の notes) | process の列 | tier-ops |
| 業務処理の終了コード | 実装の記録(手元 / SSH 先)、終了の記録、続報の印 | 実装が返した終了コードの数値。まだ動いているとき、中止したとき、業務処理の起動に当たらない異常は `-`。記録が無い、つながらない、時間切れのときは unknown。結果不明・停止未確認で relay-gate が付けた 6 は使わない(契約 `list-anomalies.sh` の notes) | exit_code の列 | tier-ops |
| 再実行の可否 | kind、process | 本番に関わる異常は、process が running なら wait(実行中)、それ以外は check(結果を確かめてから決める)、receiver-lost は wait(実行中)または結果しだい、検証側の異常は `-`(業務ジョブの再実行には関係しない) | rerun の列 | tier-ops |

## 状態遷移一覧

| 状態モデル | 遷移元 | 遷移先 | トリガー | 事前条件 | 事後処理 | 適用 tier |
|-----------|--------|--------|---------|---------|---------|----------|
| 監視状態 | — | — | 該当なし(一覧は状態を変えない) | — | — | tier-ops |

## 関連 RDRA モデル

| モデル種別 | 要素名 | 関連 |
|-----------|--------|------|
| 業務 | 実行監視業務 | この UC が属する業務 |
| BUC | background 実行監視フロー | この UC を含む BUC |
| アクター | 運用者 | 一覧を見て対処を判断する |
| 情報 | 監視記録 | 異常の内容。一覧は通知済みの印から作る |
| 条件 | CLI による提示 / 監視は通知のみ | 分岐条件一覧を参照 |

## 関連 USDM

| REQ ID | SPEC ID | 対応 BDD Scenario |
|--------|---------|------------------|
| REQ-012 | SPEC-012-01 | 本番と検証の異常を 1 つの一覧で見る(SPEC-012-01) / 業務処理が動いているかを一覧で見る(SPEC-012-01) / 本当の終了コードを一覧で見る(SPEC-012-01) / 終了コードが分かった異常も 7 日は一覧に残る(SPEC-012-01) / SSH 先につながらなくても一覧を出す(SPEC-012-01) |
| REQ-008 | SPEC-008-07 | 検証側の異常だけの見回りのあとも一覧に残る(SPEC-008-07) / 管理 DB が止まっていても一覧を出す |

> 機械可読の正本は `spec-event.yaml` の `use_cases[].usdm`(本表と同内容)とする。

## E2E 完了条件(BDD)

### 正常系

```gherkin
Feature: 片付いていない異常を一覧で見る

  Scenario: 本番と検証の異常を 1 つの一覧で見る(SPEC-012-01)
    Given 見回りが、20260830T113000-JOB001-3f9a1c2e の結果不明と、別の実行の green のハング疑いを知らせている
    When list-anomalies.sh を実行する
    Then 1 行目は last_patrol_at= で始まり、続く 2 行は結果不明(level=error)、ハング疑い(level=warning)の順である

  Scenario: 業務処理が動いているかを一覧で見る(SPEC-012-01)
    Given 結果不明の実行が 2 件あり、片方の実装は SSH 先でまだ動いていて、もう片方は止まっている
    When list-anomalies.sh を実行する
    Then 動いている実行の行は process が running で rerun が wait、止まっている実行の行は process が stopped で rerun が check である

  Scenario Outline: 本当の終了コードを一覧で見る(SPEC-012-01)
    Given SSH が切れて結果不明(6)で終わった実行があり、SSH 先の実装は <実装の状態>
    When list-anomalies.sh を実行する
    Then その行の process は <process>、exit_code は <exit_code> である

    Examples:
      | 実装の状態 | process | exit_code |
      | まだ動いている | running | - |
      | 終了コード 0 で終わっている | stopped | 0 |
      | 終了コード 1 で終わっている | stopped | 1 |
      | 記録を残せない接続先で動いた | unknown | unknown |

  Scenario: 終了コードが分かった異常も 7 日は一覧に残る(SPEC-012-01)
    Given 見回りが結果不明の実行の終了コード 0 を確かめて続報を出し、そのあと同じ JOB_ID と引数の次の回の実行が終わっている
    When 続報の 3 日後と 8 日後に list-anomalies.sh を実行する
    Then 3 日後は exit_code が 0 の行があり、8 日後には無い(--all ではある)

  Scenario: 検証側の異常だけの見回りのあとも一覧に残る(SPEC-008-07)
    Given ハング検知ジョブが、ハング疑いだけを見つけて終了コード 3 で終わった
    When list-anomalies.sh を実行する
    Then kind=hang-suspected の行がある

  Scenario: 片付いていない異常が無ければ見回りの日時だけを出す
    Given 見回りが動いていて、片付いていない異常が無い
    When list-anomalies.sh を実行する
    Then last_patrol_at= の行と列名の行だけが出て、終了コード 0 で終わる
```

### 異常系

```gherkin
  Scenario: 管理 DB が止まっていても一覧を出す
    Given RAPID_CROSSCHECK_MODE=background で管理 DB が止まっている
    When list-anomalies.sh を実行する
    Then 終了コード 0 で一覧が出て、管理 DB への接続は行われない

  Scenario: SSH 先につながらなくても一覧を出す(SPEC-012-01)
    Given 結果不明の実行が 3 件あり、どれも応答しない同じ SSH 先で動かした
    When list-anomalies.sh を実行する
    Then 10 秒ほどで 3 件とも process と exit_code が unknown の行として出て、終了コード 0 で終わる

  Scenario: 見回りが一度も動いていないことが分かる
    Given 見回りが一度も動いていない
    When list-anomalies.sh を実行する
    Then 1 行目は "last_patrol_at=-" で、標準エラーに見回りが動いていないことを示す warn が 1 行出る

  Scenario: 比較の抜けは知らせてから 1 日で一覧から外れる
    Given kind=compare-missing の印が 25 時間前に作られ、kind=result-unknown の印も 25 時間前に作られて、結果は分からず、中止もされていない
    When list-anomalies.sh を実行する
    Then compare-missing の行は無く、result-unknown の行はある(--all では両方ある)

  Scenario: 検証側の異常は、その slot のリランが成功すると一覧から外れる
    Given green の実行エラーを知らせた実行があり、1 回目のリランは失敗し、リランした実行をもう一度リランして成功した
    When それぞれのリランが終わったあとに list-anomalies.sh を実行する
    Then 1 回目のあとは元の実行の行があり、2 回目のあとは無い(--all ではある)
```

## ティア別仕様

- [実行監視・復旧ティア](tier-ops.md)

### 統合契約

- [CLI コマンド契約](../../../_cross-cutting/api/cli-command-contract.yaml)(`list-anomalies.sh`)
