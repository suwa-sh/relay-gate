# 片付いていない異常を一覧で見る - 実行監視・復旧ティア仕様

## 変更概要

`list-anomalies.sh` を新規に作る。hang-detector.sh が残した通知済みの印と、対象の run の成果物を読み、片付いていない異常だけを TSV で出す。業務処理がいま動いているかも、実装のプロセスの記録で確かめて示す。
見回りはしない。状態、印、管理 DB を変えない。

## コマンド契約

### list-anomalies.sh

- **書式**: `list-anomalies.sh [--all] [--limit N] [--help]`
- **アクセス権**: 運用者の直接起動。成果物の置き場への読み取り権限。SSH 先を確かめるには、runner と同じ接続の設定と鍵が要る(無ければその行は unknown)

#### 引数・オプション

| 名前 | 型 | 必須 | 既定値 | 説明 |
|------|---|------|-------|------|
| `--all` | boolean | No | false | 片付いた異常も出す |
| `--limit` | integer | No | なし | 異常の行数の上限(1 以上)。無ければすべて出す |
| `--help` | boolean | No | false | 使い方を stdout に出して終了コード 0 |

- **stdin**: なし

## 出力契約

- **stdout**: 1 行目 `last_patrol_at=<ローカル時刻>`(一度も無ければ `-`)。2 行目に列名、3 行目から TSV

| 列 | 内容 |
|---|---|
| kind | 異常の種類(契約 `state_codes.alert_kind` の 10 種) |
| level | error(本番に関わる)/ warning(検証側) |
| run_id / role / job_id | 対象。run に属さない異常は `-` |
| detected_at | 知らせた日時(印の更新日時、ローカル時刻) |
| process | 業務処理が、一覧を出した時点で動いているか(running = 動いている / stopped = 止まっている / unknown = 不明 / `-` = 業務処理の起動に当たらない異常) |
| exit_code | 業務処理が返した本当の終了コード(数値 / `-` = まだ動いている、中止した、または業務処理の起動に当たらない異常 / unknown = 不明)。結果不明・停止未確認で relay-gate が付けた 6 は出さない |
| rerun | 業務ジョブを再実行してよいか(yes / check / wait / `-`)。本番に関わる異常で process が running なら wait |
| next | 次に使うコマンドか確認先 |

- **見分け方**: process と exit_code の組で見る。running と `-` は動いている、stopped と 0 は成功していた、stopped と 0 以外は失敗していた、stopped と `-` は中止した、unknown を含む行は実行先で確かめる
- **並び順**: level=error を先にし、同じ level では detected_at の古い順、同じ日時では run_id、role の昇順
- **stderr**: `warn: hang-detector has never run`(見回りが一度も無い)、`error: artifact root is not readable path: ...`、`error: notified mark invalid run_id=... role=... path: ...`(その印を飛ばして続ける)、`warn: process not confirmed host=... reason=<connect\|limit>`(つながらない、または時間切れの接続先ごとに 1 行。終了コードは変えない)
- **終了コード**:

| コード | 意味 | 条件 |
|-------|------|------|
| 0 | 成功 | 一覧を出した。0 件でも 0 |
| 2 | 入力エラー | `--limit` が正の整数でない、未知のオプション |
| 6 | 実行エラー | 成果物の置き場を読めない、または印の不正が 1 件以上ある(読めた分は出す) |

## UC ロジック

- **読む範囲**: `hang-detector-notified/` の印と、印が指す run の成果物だけを読む。すべての run は走査しない
- **片付いた判定**: spec.md の計算ルール「片付いたとみなす条件」のとおり。7 日と 1 日は、印の更新日時から数える
- **process の決め方**: 契約 `list-anomalies.sh` の notes のとおり。終わった記録(aborted.txt、outcome.txt の無い exitcode.txt、impl-exitcode.txt、SETTLED の印)があれば接続しない。無ければ、手元は `shared_rules.local_record.alive_check`、SSH 先は `shared_rules.remote_record.alive_check` で確かめる
- **exit_code の決め方**: outcome.txt の無い exitcode.txt、impl-exitcode.txt、SETTLED の印の値、SSH 先の記録の exitcode の順に見る。中止した実行(aborted.txt があり、outcome.txt の無い exitcode.txt が無い)は、止めたときの終了コード(143 など)が記録にあっても `-` とする。SSH 先の分は、process を確かめる同じ 1 回の接続で読む
- **待ち時間**: 確かめるのは出力する行だけ。SSH は接続先ごとに 1 回で、その接続先の実行をまとめて調べる。接続先どうしは同時に 8 まで調べ、`BatchMode=yes`、`ConnectTimeout=5`、全体 10 秒で打ち切る(値は仮置き)。つながらない・打ち切った行は process も exit_code も unknown とする
- **foreground の role**: 本番に関わる異常の role は、running.lock の中身、無ければ execution-spec.json の mode=foreground の slot で決める。どちらも分からなければ `-` とし、process と exit_code は unknown とする
- **リランの成功**: 異常を知らせた slot の `rerun-run-id.txt`(background-rerun.sh が、リラン先の run_id を書く)から、リラン先の同じ slot の結果を見る。exitcode.txt が 0 で outcome.txt が無ければ成功とする。失敗か、まだ終わっていなければ、そのリラン先の `rerun-run-id.txt` を続けてたどる(100 回まで)。見るのは blue / green の検証側の異常だけで、rapid-crosscheck-error は対象にしない(一覧は管理 DB に接続しないため、依頼を作り直した結果が分からない。比較の抜けと違い、差分を確かめるまで残すほうを選ぶ)
- **変えないもの**: 結果が分かっても、続報の印や成果物を書かない(書くのは見回り)。シグナルを送らない。接続先の記録も消さない
- **next の決め方**: result-unknown / run-vanished は実装の実行先(SSH 先のホスト名。手元なら `localhost`、分からなければ `-`)、stop-unconfirmed は `abort-<role>.sh`、receiver-lost は実行中なら `wait`(終了を待つ)、それ以外は確かめる成果物のディレクトリ、hang-suspected と、結果不明・停止未確認のままの background-exec-error は `abort-<role>.sh`、ほかの background-exec-error と rapid-crosscheck-error は `background-rerun.sh`、verification-not-started は設定の確認(`validate-config.sh`。前の検証側が正常に終わらずに起動しなかったもの(skipped.txt の reason が predecessor-failed / predecessor-timeout)は `background-rerun.sh` で、リランが成功したら既定の一覧から外れる)、compare-missing は `background-rerun.sh`(comparison-skipped.txt がある run は補えないので `-`)、management-db-unavailable は `management-db`(管理 DB の確認)
- **冪等性**: 読み取りだけ。何度実行しても、成果物とプロセスの状態が同じなら同じ一覧になる
- **実行ログ**: 残さない(読み取りだけのため)

## データモデル変更

RDB テーブルは触らない(`tables: []`)。

| ファイル | 操作 | 説明 |
|---|---|---|
| `hang-detector-notified/<run_id>.<role>` / `<run_id>.foreground.<kind>` / `<run_id>.<role>.verification-not-started` / `<run_id>.run.compare-missing` / `management-db` | 参照 | 知らせた異常 |
| `hang-detector-last-run.txt` | 参照 | 最後に見回った日時(ローカル時刻の `YYYY-MM-DDThh:mm:ss` 1 行。この形で読めなければ、一度も見回っていないとみなす) |
| `facade/<run_id>/` の `execution-spec.json` / `received.txt`、`<role>/` の `outcome.txt` / `exitcode.txt` / `aborted.txt` / `rerun-run-id.txt` | 参照 | 片付いたかどうかの判定 |
| `facade/<run_id>/running.lock`、`<role>/` の `impl-process.txt` / `impl-exitcode.txt`、SSH 先の `.relay-gate/<run_id>/<role>/` の `pid` / `exitcode` | 参照 | 業務処理が動いているかと終了コードの確認。running.lock は待たずに共有ロックを試してすぐに放す |

## ビジネスルール

- 一覧は状態を変えない(条件: 監視は通知のみ)
- 標準出力だけで、対象・段階・業務処理が動いているか・終了コード・再実行の可否・次に行うことが分かる(条件: CLI による提示)

## ティア完了条件(BDD)

```gherkin
Feature: 片付いていない異常を一覧で見る - 実行監視・復旧ティア

  Scenario: list-anomalies_sh は error を先に古い順で並べる
    Given warning の印(10:00)、error の印(10:10)、error の印(10:05)がある
    When `list-anomalies.sh` を実行する
    Then 3 行目から 10:05 の error、10:10 の error、10:00 の warning の順に出て、終了コード 0 で終わる

  Scenario: list-anomalies_sh は片付いた異常を既定では出さない
    Given result-unknown の印が 8 日前に "SETTLED exit_code=0" へ書き換わっている
    When `list-anomalies.sh` を実行し、続けて `list-anomalies.sh --all` を実行する
    Then 1 回目にその行は無く、2 回目にはある

  Scenario Outline: list-anomalies_sh は業務処理が動いているかと終了コードを出す
    Given SSH 先で動かした run に result-unknown の印があり、接続先の記録は <記録> である
    When `list-anomalies.sh` を実行する
    Then その行の process は <process>、exit_code は <exit_code>、rerun は <rerun> で、接続先の記録、成果物、印は変わらない

    Examples:
      | 記録 | process | exit_code | rerun |
      | pid のプロセスグループにプロセスが残っている | running | - | wait |
      | pid のプロセスグループにプロセスが無く、exitcode も無い | stopped | unknown | check |
      | exitcode が 0 である | stopped | 0 | check |
      | exitcode が 255 である | stopped | 255 | check |
      | pid が無い | unknown | unknown | check |

  Scenario: list-anomalies_sh は接続先ごとに 1 回だけ接続し、時間で打ち切る
    Given 応答しない接続先 A の run が 5 件、つながる接続先 B の動いている run が 1 件あり、どれも result-unknown の印がある
    When `list-anomalies.sh` を実行する
    Then ssh の起動は A と B に 1 回ずつで、10 秒ほどで終わり、A の 5 行の process と exit_code は unknown、B の行は running である
    And stderr に "warn: process not confirmed host=A" で始まる行が 1 行出て、終了コードは 0 である

  Scenario: list-anomalies_sh は終わった記録がある実行には接続しない
    Given green の background-exec-error の印があり、その role に outcome.txt は無く、exitcode.txt が 1 である
    When `list-anomalies.sh` を実行する
    Then その行の process は stopped、exit_code は 1 で、ssh は起動されない

  Scenario: list-anomalies_sh は業務処理の起動に当たらない異常の process と exit_code を - にする
    Given compare-missing の印がある
    When `list-anomalies.sh` を実行する
    Then その行の process と exit_code は "-" である

  Scenario: list-anomalies_sh は管理 DB に接続しない
    Given RAPID_CROSSCHECK_MODE=background で、HANG_DB_CONN_REF の接続先が止まっている
    When `list-anomalies.sh` を実行する
    Then 終了コード 0 で終わり、psql は起動されない

  Scenario: list-anomalies_sh は不正な --limit を受け付けない
    When `list-anomalies.sh --limit 0` を実行する
    Then 終了コード 2 で stderr に "error: invalid value option=--limit value=0" が出る

  Scenario: list-anomalies_sh は成果物の置き場を読めないとき終了コード 6
    Given RELAY_GATE_ARTIFACT_ROOT が存在しない
    When `list-anomalies.sh` を実行する
    Then 終了コード 6 で stderr に "error: artifact root is not readable path:" で始まる行が出る
```
