# 切り替えた運用モードで業務ジョブを実行する - facade / slot runner ティア仕様

## 変更概要

新規のコードは無い。本ファイルは運用者が読む **運用モード別の facade の振る舞いと見え方の契約** を定義する。実装は UC「slot 実行モードを選択して runner を起動する」「foreground slot の結果をジョブスケジューラへ中継する」。facade.sh の実行ログ `feature flag loaded` 行の `operation_mode=` は UC「slot 実行モードを選択して runner を起動する」(定義元)の tier-facade.md が定義し、本 UC はそれを読む(契約 `config_files.feature-flag.env.derived` の operation_mode は validate-config.sh と facade.sh 実行ログの両方に現れる)。

## コマンド契約

### facade.sh(運用モード別の振る舞い)

- **書式**: `facade.sh [--run-id <run_id>] [--only foreground|background] JOB_ID [PARAM...]`(運用モードによらず同一)
- **アクセス権**: 入口の relay-gate.sh、またはコンテナの番人。ジョブスケジューラの業務ジョブ定義(運用モードによらず同一)と運用者の手作業は、relay-gate.sh を起動する

#### 引数・オプション

| 名前 | 型 | 必須 | 既定値 | 説明 |
|------|---|------|-------|------|
| JOB_ID | string | Yes | なし | 運用モードによらず同じ |
| PARAM... | string[] | No | なし | 運用モードによらず同じ |

- **stdin**: なし

#### 運用モード別の振る舞い

| 運用モード | feature flag | 起動順 | 待機 | 応答元 | 管理 DB | 完了通知 / 速報 | ハング検知ジョブが知らせる検証側の異常(alert 行) |
|---|---|---|---|---|---|---|---|
| 並行稼働 | blue=foreground / green=background / rapid=background | blue(fg)→ green(bg) | blue | blue | parallel_runs / slot_executions / rapid_runs を作成 | green の runner と検証の受け持ち(blue の分)が RAPID_CROSSCHECK_RUNNER へ送信。両系成功で速報比較依頼 | green の実行エラー・ハング疑い、速報の異常 |
| 新実装の単独本番 | blue=off / green=foreground / rapid=off | green(fg) | green | green | 接続しない | 送信しない | なし |
| 次世代実装との並行稼働 | blue=background / green=foreground / rapid=background | green(fg)→ blue(bg) | green | green | 作成 | blue の runner と検証の受け持ち(green の分)が送信 | blue の実行エラー・ハング疑い、速報の異常 |
| custom(表に無い有効な組合せ。例: blue=foreground / green=background / rapid=off) | — | foreground → background | foreground | foreground | rapid が off 以外(foreground / background)なら作成、off なら接続しない | rapid が off 以外なら送信 | background slot(hang-detector は off でも成果物を走査) |

- 管理 DB(ジョブキュー兼管理 DB)は relay-gate 内部のデータストアで、外部システムではない。rapid の foreground と background は完了通知・管理 DB 書き込みの範囲で同じ挙動(判定は「off か off 以外か」)
- background の起動、管理 DB への書き込み、完了通知は、foreground の起動後に切り離した検証の受け持ちが行う。失敗しても foreground の結果に影響しない
- 本番に関わる異常(受け取り手が消えた、途中で消えた、結果不明、停止未確認)は、どの運用モードでも知らせる
- 世代交代(並行稼働 → 単独本番 → 次世代並行稼働)の切り替え単位は feature flag の変更のみ。次世代並行稼働への移行時は `BLUE_RUNNER` / `BLUE_IMPL` に旧 green の runner と実装版、`GREEN_RUNNER` / `GREEN_IMPL` に次世代の runner と実装版を割り当て(両 slot とも標準の slot runner なら、runner の割当は同じファイルのまま変えない)、blue の slot ジョブマップ(既定は `blue-job-map.csv`。feature flag の `BLUE_JOB_MAP_CSV` で場所を変えられる)を旧 green のジョブマップから作る(UC「slot runner の実体スクリプトを割り当てる」「slot ごとのジョブマップを定義する」)

## 出力契約

- **stdout / stderr / 終了コード**: 運用モードによらず foreground slot の 3 ファイルを無加工中継(3 ファイルがそろわないときの stderr と終了コード 6 を含め、UC「foreground slot の結果をジョブスケジューラへ中継する」)。運用モードの違いは応答元 slot だけで、形式は同じ
- **実行ログ**(定義元: UC「slot 実行モードを選択して runner を起動する」): `INFO feature flag loaded blue_mode=... green_mode=... rapid_crosscheck_mode=... blue_impl=... green_impl=... operation_mode=parallel`(起動のたび。operation_mode の値は parallel / green_only / next_gen_parallel / custom。設定版は無い)
- **実行ログの行形式**: `_cross-cutting/ux-ui/ui-design.md` のログ行形式 `{script} {run_id} {ローカル出力日時} {LEVEL} {message}` に従う。情報「実行ログ」の属性「出力日時」はこの ローカル時刻列に対応する
- **終了コード**:

| コード | 意味 | 条件 |
|-------|------|------|
| foreground の exitcode.txt の値 | 業務結果 | 運用モードによらず |
| 2 | 設定検証エラー | 本番に必要な設定の違反(両 foreground / foreground 無し等)。runner は起動しない。検証に必要な設定の違反は foreground を止めない |
| 6 | 実行エラー | foreground の Runner Result がそろわない(exitcode.txt が無い / 数値 1 行でない / stdout.log・stderr.log が通常ファイルでないか読めない)場合、または foreground の runner 起動失敗。管理 DB の停止と background の起動失敗は終了コードに反映しない |
| 6(状態行あり) | 結果不明 / 停止未確認 / 中断(どれかは標準エラーの最後の状態行の status で区別) | 運用モードによらず同じ。stderr の最後に状態の 1 行を出す |

## UC ロジック

- **バリデーション**: facade は起動のたびに feature flag を検証する(UC「feature flag を設定する」の検証表と同じ関数)
- **確認プロンプト**: なし
- **冪等性**: 該当なし(読む UC)
- **エラーハンドリング**: 誤設定は業務ジョブを起動せずに終了コード 2。運用者はジョブスケジューラの実行結果で relay-gate 側の異常と判別できる(標準エラーが `error:` で始まる)
- **起動スクリプト**(契約 `commands` の relay-gate.sh。業務ジョブの唯一の入口で、正式な提供物。環境の差は契約 `config_files` の relay-gate.env で合わせ、スクリプトは直さない): run_id を発行して receiver.lock を持ち、本番を `--only foreground` で起動し、終了を待たずに検証を同じ run_id の `--only background` で別に起動する。検証の起動の失敗は本番の結果に影響しない。本番が終わったら received.txt を書いて、本番の終了コードで終わる。facade だけが先に消えたときも、running.lock が外れるまで待ち、記録にある本番の本当の終了コードで終わる
- **切り替えタイミング**: feature flag の変更は次回の facade 起動から有効。実行中の run(background slot を含む)は変更前の execution-spec.json で継続する。切り替え前に background slot の完了を待つかどうかは運用者の判断(hang-detector が監視を継続する)
- **クラッシュ耐性**: 該当なし

## 設定契約

feature flag(UC「feature flag を設定する」)、slot ジョブマップ(UC「slot ごとのジョブマップを定義する」)、runner 割当(UC「slot runner の実体スクリプトを割り当てる」)の契約に従う。本 UC が追加する設定は無い。

RAPID_CROSSCHECK_MODE を off から off 以外へ切り替える運用モードの変更(単独本番 → 次世代並行稼働など)では、定期ジョブの設定に管理 DB の接続参照名が必要になる。

| 設定ファイル | キー | off 以外で未設定のとき |
|---|---|---|
| hang-detector.env | HANG_DB_CONN_REF | hang-detector.sh が走査前に終了コード 2 |
| housekeep.env | HOUSEKEEP_DB_CONN_REF | housekeep.sh が何も削除せず終了コード 2(off でも、確報クロスチェックを使う設置では同じく必須。契約 `shared_rules.housekeep_rules.db_requirement`) |

## データモデル変更

RDB テーブルは触らない(`tables: []`)。並行稼働系の運用モードでの parallel_runs 等の作成は UC「slot 実行モードを選択して runner を起動する」に含まれる。

## ビジネスルール

- foreground は同時に 1 slot(条件: foreground slot 排他)
- 運用モードの切り替えは feature flag の変更だけで行い、ジョブ定義と relay-gate のスクリプトは変更しない(条件: 設定所有区分)
- facade は設定された runner を起動するだけで、運用モードの意味を判断しない(条件: facade の責務限定)

## ティア完了条件(BDD)

```gherkin
Feature: 切り替えた運用モードで業務ジョブを実行する - facade / slot runner ティア

  Scenario: facade_sh は同じ引数で feature flag だけを変えると応答元 slot が変わる
    Given スタブ runner が blue/stdout.log に "blue"、green/stdout.log に "green" を書き exitcode.txt に 0 を書く
    And feature-flag.env が BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.3.1 GREEN_IMPL=green-1.4.0(両 RUNNER はスタブ)である
    When `facade.sh JOB001` を実行する
    Then stdout は "blue" である
    When feature-flag.env を BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off に書き換えて `facade.sh JOB001` を実行する
    Then stdout は "green" であり、blue のスタブは起動されない

  Scenario: facade_sh は実行ログに operation_mode を記録する
    Given feature-flag.env が BLUE_MODE=background GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off である
    When `facade.sh JOB001` を実行する
    Then RELAY_GATE_LOG_DIR/facade.sh.log に "operation_mode=custom" と "blue_impl=" "green_impl=" を含む行が出る
    And feature-flag.env を RAPID_CROSSCHECK_MODE=background(管理 DB あり。RAPID_CROSSCHECK_RUNNER / RAPID_CROSSCHECK_WORKER を設定)にして実行すると "operation_mode=next_gen_parallel" が出る

  Scenario: facade_sh は誤った運用モード設定で業務ジョブを起動しない
    Given feature-flag.env が BLUE_MODE=foreground GREEN_MODE=foreground である
    When `facade.sh JOB001` を実行する
    Then 終了コード 2 で、blue / green のスタブはどちらも起動されない

  Scenario: relay-gate_sh は本番と検証を同じ run_id で別々に起動し、本番の終了コードをすぐに返す
    Given relay-gate.env に VERIFICATION=on があり、green のスタブは終わらない
    When `relay-gate.sh JOB001 20260830` を実行し、blue のスタブが 5 で終わる
    Then 終了コード 5 で 10 秒以内に終わり、blue と green の起動記録の --run-id は同じ値で、received.txt がある

  Scenario: relay-gate_sh は facade が強制終了されても本番の終わりを待つ
    Given relay-gate.env に LAUNCH_WITH=host があり、blue の実装は 30 秒後に 5 で終わる
    When `relay-gate.sh JOB001` を実行し、実装の実行中に facade.sh だけへ KILL を送る
    Then relay-gate.sh は実装が終わるまで待ち、終了コード 5 で終わる
    And 標準エラーに "error: relay interrupted; output is kept" を含む 1 行があり、received.txt がある

  Scenario: relay-gate_sh は待っても終了コードが分からなければ 6 で終わる
    Given relay-gate.env に LAUNCH_WITH=host があり、blue の実装が実行中である
    When facade.sh と runner と実装のすべてへ KILL を送る
    Then relay-gate.sh は終了コード 6 で終わり、標準エラーの最後の行は "relay-gate: status=error" で始まる

  Scenario: relay-gate_sh は LAUNCH_WITH が変わっても同じ引数で本体を呼ぶ
    Given relay-gate.env の LAUNCH_WITH を podman にし、podman をコンテナの引数を記録するスタブに置き換えた
    When `relay-gate.sh JOB001 20260830` を実行する
    Then コンテナの最初のプロセスは entrypoint.sh で、その引数の JOB_ID と PARAM は、LAUNCH_WITH=host のときに facade.sh へ渡る値と同一である
    And CONTAINER_ARGS_FILE の各行は、コンテナを作るコマンドの引数に 1 つずつ入っている

  Scenario: relay-gate_sh は検証を起動できなくても本番の結果を返す
    Given 検証の起動(コンテナでは、検証用のコンテナを作るコマンド)が失敗する
    When `relay-gate.sh JOB001` を実行し、blue のスタブが 0 で終わる
    Then 終了コード 0 で終わり、標準出力は blue のスタブの出力と同一である
```
