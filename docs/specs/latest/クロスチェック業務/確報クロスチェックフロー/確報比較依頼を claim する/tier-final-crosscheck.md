# 確報比較依頼を claim する - 確報クロスチェックティア仕様

## 変更概要

`final-crosscheck-worker.sh` を追加する(起動口と poll / claim 部分)。presentation(引数検証・worker_id 決定)→ usecase(lease 失効回収 → 1 件 claim → 次 UC へ)→ domain(lease 失効判定・REQUESTED → CLAIMED)→ repository / gateway(条件付き UPDATE)。DB セグメント上で定期起動(`--once`)または常駐で動かす。claim 後の比較実行は UC「比較ツールで日次全量比較を実行して結果を保存する」の tier md に続く。

## コマンド契約

### final-crosscheck-worker.sh

- **書式**: `final-crosscheck-worker.sh [--once] [--worker-id <id>] [--verbose] [--help]`
- **アクセス権**: ジョブスケジューラの定期ジョブ(`--once`)、または DB セグメント上の常駐プロセス。管理 DB へは閉域セグメント内の OS 権限で接続する(CTP-002)。運用者が手動起動してもよい

#### 引数・オプション

| 名前 | 型 | 必須 | 既定値 | 説明 |
|------|---|------|-------|------|
| `--once` | boolean | No | false | 1 回だけ poll / claim / 実行して終了する(定期ジョブ運転。NFR A.1.1.1) |
| `--worker-id` | string | No | `{hostname}-{pid}`(仮採用) | claim に記録する worker 識別子。英数字・`_`・`-` のみ(cli-command-contract.yaml `worker_id_default`。既定値のホスト名は `.` を `-` に置換して生成する) |
| `--verbose` | boolean | No | false | `info:` を stderr にも出す(既定は実行ログのみ) |
| `--help` | boolean | No | false | usage を stdout に出し終了コード 0 |

- **stdin**: なし

#### 設定契約(final-crosscheck.env。UC「確報比較依頼を登録して終端状態まで待機する」と共有)

| キー | 型 | 必須 | 既定値 | 検証ルール |
|------|---|------|-------|-----------|
| `FINAL_LEASE_MINUTES` | integer | No | 10 | 正の整数(`^[1-9][0-9]{0,8}$`。違反は `error: invalid value key=FINAL_LEASE_MINUTES value=... path: ...` + `hint: use a positive integer` で終了コード 2) |
| `FINAL_WORKER_POLL_INTERVAL_SEC` | integer | No | 30 | 正の整数(`^[1-9][0-9]{0,8}$`。違反は `error: invalid value key=FINAL_WORKER_POLL_INTERVAL_SEC value=... path: ...` + `hint: use a positive integer` で終了コード 2)(常駐時の poll 間隔) |
| `FINAL_DB_CONN_REF` | string | Yes | — | 管理 DB 接続情報の参照名。DB セグメントの置き場の値は、確報 runner が読む実行ホストの置き場の値と同じ 1 つの管理 DB に解決されること(runner が登録した依頼をこの worker が同じキューから取得するため)。解決先は他の管理 DB 接続参照名と同じ 1 つの管理 DB(参照名の文字列は違ってよい。解決先が同じことは導入する側が確かめ、relay-gate は検査しない。CLI 契約 `conventions.credentials`)。欠落・空は `error: option required option=FINAL_DB_CONN_REF path: ...` で終了コード 2 |
| `FINAL_COMPARE_COMMAND` | string | Yes | — | 確報の比較ツール起動コマンド 1 行(起動は UC「比較ツールで日次全量比較を実行して結果を保存する」)。欠落・空は `error: option required option=FINAL_COMPARE_COMMAND path: ...` で終了コード 2 |
| `FINAL_POLL_INTERVAL_SEC` / `FINAL_POLL_LIMIT_SEC` | integer | No | 60 / 604800 | runner が使う(worker は読まず、値も検査しない) |

- 起動時の検査の順(契約 `config_files.final-crosscheck.env` note): (1) ファイルの存在(不在は `error: config file not found path: ...`)・読み取り(読めないときは `error: config file is not readable path: ...`)→ (2) 入力の守備範囲(契約 `config_input_rules.env_files` の (i)(ii)。違反があればその段の error 行を全件出して止める)→ (3) 必須キー(`FINAL_DB_CONN_REF` → `FINAL_COMPARE_COMMAND`)の欠落・空 → (4) `FINAL_LEASE_MINUTES` → `FINAL_WORKER_POLL_INTERVAL_SEC` の値。(1)(3)(4) は最初の違反の error 行(と hint)1 件だけを出して止める。どの段でも終了コード 2 で、管理 DB には接続しない。未知キーは warn を出さない(validate-config.sh は出す)
- worker が読むのは、worker が動くホスト(DB セグメント)の置き場に構築手順が配置したファイル(`FINAL_DB_CONN_REF` / `FINAL_COMPARE_COMMAND` と `FINAL_LEASE_MINUTES` / `FINAL_WORKER_POLL_INTERVAL_SEC` を持つ。runner の任意キー `FINAL_POLL_INTERVAL_SEC` / `FINAL_POLL_LIMIT_SEC` は実行ホストの置き場のファイルに置く)。relay-gate は runner 側のファイルを配らず、比較ツール起動コマンドを依頼レコードで渡さない(契約 `config_files.final-crosscheck.env` note)

- 環境変数 `RELAY_GATE_NOW`(テスト専用。cli-command-contract.yaml environment_variables で宣言。ISO 8601 UTC Z 付き。本番未設定): 設定時はその値をホストのローカルタイムゾーンへ変換してシステム時刻の代わりに now として使う。lease_until は管理 DB・実行ログともローカル時刻(指示子なし)で表す。lease_until の算出と lease 失効判定の now は worker がバインド値として SQL に渡す(DB の now() に依存しない)

## 出力契約

- **stdout**: 既定では何も出さない(常駐ログは実行ログへ。ui-design.md「大量出力」)。`--once` で claim できた場合も stdout には出さず、実行ログに残す
- **stderr**: `error: ...`(+ `hint:`)。設定の検査で出す行は `error: config file not found path: ...` / `error: config file is not readable path: ...` / 入力の守備範囲の行 / `error: option required option=FINAL_DB_CONN_REF|FINAL_COMPARE_COMMAND path: ...` / `error: invalid value key=FINAL_LEASE_MINUTES|FINAL_WORKER_POLL_INTERVAL_SEC value=... path: ...` + 次行 `hint: use a positive integer`(いずれも 2)。`--verbose` 時は `info: claimed final_crosscheck_id=... worker_id=...` / `info: no request to claim worker_id=...`
- **終了コード**:
  | コード | 意味 | 条件 |
  |-------|------|------|
  | 0 | 成功 | `--once` で 1 サイクル完了(claim できた / 依頼が無かった、のどちらも 0)。常駐は SIGTERM で 0 |
  | 2 | 入力・設定検証エラー | 未知のオプション、`--worker-id` の文字種不正、`final-crosscheck.env` 不在・読み取り不可・入力の守備範囲の違反、`FINAL_DB_CONN_REF` / `FINAL_COMPARE_COMMAND` の欠落・空、`FINAL_LEASE_MINUTES` / `FINAL_WORKER_POLL_INTERVAL_SEC` が正の整数でない(`FINAL_POLL_INTERVAL_SEC` / `FINAL_POLL_LIMIT_SEC` は runner だけが使うため検査しない) |
  | 6 | 実行エラー | 管理 DB 接続・SQL 失敗(lease 回収・claim の UPDATE)、比較ツール起動失敗(次 UC)、一時ファイルを作れない、内部エラー。常駐時は管理 DB の失敗と起動失敗では終了しない |

- 実行ログ(`RELAY_GATE_LOG_DIR/final-crosscheck-worker.sh.log`、run_id 欄は final_crosscheck_id。claim 前は `-`):
  - ログ行の形式は `_cross-cutting/ux-ui/ui-design.md` のログ行形式(`{script} {run_id} {ローカル出力日時} {LEVEL} {message}`)に従う。情報「実行ログ」の属性「出力日時」はこの ローカル出力日時の列に対応する
  - `INFO poll started worker_id=...`
  - `WARN lease expired requests reset count=n`
  - `INFO claimed final_crosscheck_id=... worker_id=... lease_until=...`
  - `INFO no request to claim worker_id=...`

## UC ロジック

- **設定ファイルの読み込み(共通規約の参照)**: 読む設定ファイル(env / CSV)の入力の守備範囲は CLI 契約 `config_input_rules` に従う(形式(UTF-8 / LF)から外れた NUL バイト・不正な文字コード・BOM・CR と、env の invalid line・同じキーが 2 行以上ある設定(`error: duplicate key key=<KEY> lines=<n1,n2,...> path: ...`。どちらの行の値も使わない。報告の順は `config_input_rules.env_files`)は契約と同文の error 行で拒否して終了コード 2、読み込みは 1 時点の内容だけで判定、補助コマンドの失敗は終了コード 6。値は本 tier に複写しない。判定する BDD は UC「slot ごとのジョブマップを定義する」に置く)。stdout / stderr / 実行ログに出す任意入力の制御文字は `ui-design.md`「制御文字の表記」の可視表記にする。bash の最低版は 5.0(契約 `conventions.runtime_prerequisites`)
- **バリデーション**: `--worker-id` は `^[A-Za-z0-9_-]{1,64}$`(契約どおり `.` は含めない。既定値 `{hostname}-{pid}` はホスト名の `.` を `-` に置換して生成する。仮採用)。`--once` と常駐は排他ではない(`--once` 省略で常駐)
- **確認プロンプト**: なし
- **冪等性**: claim は条件付き UPDATE(`WHERE status='REQUESTED'`)で更新件数 1 のときだけ成功するため、同時に複数 worker が動いても 1 依頼は 1 worker だけが取る。lease 回収も `WHERE status='CLAIMED' AND lease_until < now AND started_at IS NULL` で冪等
- **poll サイクル**: (1) lease 失効回収 → (2) REQUESTED を requested_at 昇順で 1 件 claim → (3) claim できたら次 UC(RUNNING → 比較 → 保存)→ (4) `--once` なら終了、常駐なら (1) へ。間隔をあけるのは、依頼が無かったときと失敗したときだけ(1 件処理できたら、続けて次の依頼を見る)。待っているあいだに SIGTERM を受けたら、すぐに終了コード 0 で終わる
- **エラーハンドリング**: DB 失敗は `error: management db connection failed worker_id=... conn_ref=...` 、取り出す SQL の失敗は `error: management db query failed worker_id=...`。`--once` は終了コード 6 で終わる。常駐時は終了せず、`FINAL_WORKER_POLL_INTERVAL_SEC` 待って次の poll で続ける(速報の worker と同じ。DB の一時的な停止のたびに worker の起動し直しを要らなくするため)。比較結果を受ける一時ファイルを作れないときは、依頼を取り出す前に `error: temporary directory is not writable path: ...`、終了コード 6。1 サイクルで claim に失敗(更新件数 0)はエラーではない
- **クラッシュ耐性**: claim 直後(RUNNING 前)に worker が落ちると依頼は CLAIMED のまま残り、lease_until(10 分)経過後に別 worker の poll で REQUESTED に戻る。RUNNING に進んだ後(started_at あり)は戻さない(比較が動いている可能性があるため。中止は運用者の `abort-final-crosscheck.sh`)
- **速報と確報のモデル分離**: SQL の対象は `final_crosscheck_requests` のみ

## イベント処理仕様

### final-crosscheck-requests(subscribe)

- **トリガー**: ジョブスケジューラの定期ジョブ(`--once`)または常駐 poll(`FINAL_WORKER_POLL_INTERVAL_SEC` 秒ごと)
- **入力チャネル**: 管理 DB `final_crosscheck_requests`(status=REQUESTED の行)
- **出力チャネル**: なし(同じテーブルの status 更新)
- **AsyncAPI**: [asyncapi.yaml](../../../_cross-cutting/api/asyncapi.yaml) の `channels.final-crosscheck-requests` を参照

#### 処理フロー

1. `UPDATE final_crosscheck_requests SET status='REQUESTED', worker_id=NULL, lease_until=NULL WHERE status='CLAIMED' AND lease_until < :now AND started_at IS NULL`(`:now` は worker が渡す現在時刻。`RELAY_GATE_NOW` 設定時はその値)
2. `UPDATE final_crosscheck_requests SET status='CLAIMED', worker_id=?, lease_until=:now + FINAL_LEASE_MINUTES WHERE final_crosscheck_id = (SELECT final_crosscheck_id FROM final_crosscheck_requests WHERE status='REQUESTED' ORDER BY requested_at LIMIT 1) AND status='REQUESTED'`(更新件数 1 のみ成功。RDB 方言の差異は gateway で吸収。CTR-003)
3. 更新件数 1 なら claim した依頼を UC「比較ツールで日次全量比較を実行して結果を保存する」へ渡す

#### エラーハンドリング

| エラー種別 | リトライ | DLQ | 説明 |
|-----------|---------|-----|------|
| DB 接続・SQL 失敗 | `--once` は No(終了コード 6。次回の定期起動で再開)、常駐は Yes(次の poll) | No | 依頼は変更されない |
| claim 競合(更新件数 0) | Yes(次サイクル) | No | エラーではない。`no request to claim` |
| lease 失効(worker クラッシュ) | Yes(別 worker が再取得) | No | REQUESTED へ戻す。DLQ は持たない(FAILED / ABORTED が終端。再実行はジョブスケジューラの正規ジョブ) |

## データモデル変更

### final_crosscheck_requests

| カラム | 型 | 説明 | 変更種別 |
|--------|---|------|---------|
| status | string | REQUESTED → CLAIMED(claim)、CLAIMED → REQUESTED(lease 回収) | 追加(更新) |
| worker_id | string | claim した worker。回収時 NULL | 追加(更新) |
| lease_until | datetime | now + FINAL_LEASE_MINUTES。回収時 NULL | 追加(更新) |
| started_at | datetime | NULL のときだけ回収対象(参照) | 追加(参照) |
| requested_at | datetime | claim 順序(参照) | 追加(参照) |

## ビジネスルール

- 依頼状態遷移規則: worker の取得で CLAIMED。速報と同じライフサイクル
- claim 排他: worker_id + lease_until。lease 有効中は他 worker が取得できない
- lease 失効判定: 失効かつ未開始(started_at IS NULL)なら REQUESTED に戻す
- 速報と確報のモデル分離: `rapid_crosscheck_requests` には触れない
- lease 10 分 / poll 30 秒は仮採用(_inference.md #6)。設定で上書き可

## ティア完了条件(BDD)

以下のシナリオは、Given で設定ファイルの内容を書いていない限り、final-crosscheck.env に `FINAL_DB_CONN_REF=relaygate-db` と `FINAL_COMPARE_COMMAND=/opt/compare/stub-ok.sh`(終了コード 0 を返すスタブ)がある前提とする。

```gherkin
Feature: 確報比較依頼を claim する - 確報クロスチェックティア

  Scenario: 比較ツール起動コマンドが無いと起動時に止まる
    Given final-crosscheck.env に FINAL_DB_CONN_REF=relaygate-db の行だけがある
    When `final-crosscheck-worker.sh --once` を実行する
    Then 終了コード 2 で stderr は `error: option required option=FINAL_COMPARE_COMMAND path: $RELAY_GATE_CONFIG_DIR/final-crosscheck.env` の 1 行だけで、管理 DB へは接続しない

  Scenario: lease 期間が正の整数でないと起動時に止まり、runner だけが使うキーは検査しない
    Given final-crosscheck.env に FINAL_DB_CONN_REF=relaygate-db、FINAL_COMPARE_COMMAND=/opt/compare/stub-ok.sh、FINAL_POLL_LIMIT_SEC=abc、FINAL_LEASE_MINUTES=0 の行がある
    When `final-crosscheck-worker.sh --once` を実行する
    Then 終了コード 2 で stderr は `error: invalid value key=FINAL_LEASE_MINUTES value=0 path: $RELAY_GATE_CONFIG_DIR/final-crosscheck.env` と `hint: use a positive integer` の 2 行だけで、FINAL_POLL_LIMIT_SEC を含む行は出ず、管理 DB へは接続しない

  Scenario: --once で 1 件 claim して終了コード 0
    Given final_crosscheck_requests に status=REQUESTED の行が 2 件(requested_at=2026-08-30T21:00:00 と 21:05:00)ある
    And final-crosscheck.env の FINAL_COMPARE_COMMAND が、起動後に停止シグナルを受けるまで待機するスタブを指す(claim 後の比較実行を止めて途中状態を観測する。--once は claim 後に同一プロセスで比較実行まで進むため、プロセス終了時点の status=CLAIMED は観測できない)
    And RELAY_GATE_NOW=2026-08-30T21:00:30Z である
    When `final-crosscheck-worker.sh --once --worker-id final-worker-01` を実行する
    Then スタブが待機している間、requested_at=2026-08-30T21:00:00 の行だけが worker_id=final-worker-01 lease_until=2026-08-30T21:10:30 で status は CLAIMED または RUNNING になり、21:05:00 の行は status=REQUESTED のままである
    And スタブに停止シグナルを送ると終了コード 0 で終了し、stdout は 0 行である

  Scenario: 依頼が無くても終了コード 0
    Given final_crosscheck_requests に REQUESTED の行が無い
    When `final-crosscheck-worker.sh --once --verbose` を実行する
    Then 終了コード 0 で stderr に "info: no request to claim worker_id=" で始まる行が出る

  Scenario: lease 失効の回収
    Given status=CLAIMED lease_until=2026-08-30T21:10:30 started_at=NULL の行がある
    And FINAL_COMPARE_COMMAND が停止シグナルを受けるまで待機するスタブを指す
    And RELAY_GATE_NOW=2026-08-30T21:11:00Z である
    When `final-crosscheck-worker.sh --once --worker-id final-worker-02` を実行する
    Then スタブが待機している間、該当行は worker_id=final-worker-02 lease_until=2026-08-30T21:21:00 で status は CLAIMED または RUNNING である
    And 実行ログに "WARN lease expired requests reset count=1" が残る

  Scenario: --worker-id の文字種が不正
    When `final-crosscheck-worker.sh --once --worker-id "worker 01"` を実行する
    Then 終了コード 2 で stderr に "error: invalid worker_id value=worker 01" が出る
```
