# 速報比較結果を参照する

## 概要

運用者が `rapid-crosscheck-result.sh --run-id <run_id> [--show-output]` で、管理 DB の速報比較依頼(rapid_crosscheck_request)に保存された比較ツールの stdout / stderr / exit_code と、速報実行(rapid_run)の blue_status / green_status を run_id で参照し、blue / green の差分の原因を調査する。速報比較の結果は依頼レコードの stdout / stderr / exit_code で参照する(別レコードの一覧は無い)。速報の結果は原因調査に使い、リリース判断の正本には用いない(確報を用いる)。参照のみで状態を変更しない。

## データフロー

```mermaid
graph LR
  subgraph OPS["運用者"]
    OP["CLI 引数\n--run-id, --show-output"]
  end
  subgraph RAPID["tier-rapid-crosscheck"]
    R_Pres["presentation\nRapidResultQuery(run_id, show_output)"]
    R_UC["usecase\nShowRapidResult"]
    R_Dom["domain\nRapidResultView\n(固定 10 行 + 任意の出力本文)"]
    R_Repo["repository\nRapidCrosscheckRequestRecord / RapidRunRecord"]
    R_GW["gateway\nRDB クライアントアダプタ"]
    R_Pres --> R_UC --> R_Repo --> R_GW
    R_UC --> R_Dom
  end
  subgraph DB["内部データストア: ジョブキュー兼管理 DB(RDB)"]
    T_REQ[("rapid_crosscheck_requests\nrun_id, job_id, status, worker_id,\nexit_code, stdout, stderr, requested_at, completed_at")]
    T_RUN[("rapid_runs\nblue_status, green_status")]
  end
  OP -->|"引数"| R_Pres
  R_GW -->|"SQL SELECT ... WHERE run_id = ?"| T_REQ
  R_GW -->|"SQL SELECT blue_status, green_status WHERE run_id = ?"| T_RUN
  T_REQ --> R_GW
  T_RUN --> R_GW
  R_GW --> R_Repo --> R_Dom --> R_UC --> R_Pres -->|"stdout: 固定 10 行(+ --show-output 本文) / stderr: info / 終了コード"| OP
```

| レイヤー | データモデル | 変換内容 |
|---------|------------|---------|
| presentation | RapidResultQuery(run_id, show_output=false) | 引数解析・run_id 形式検証・`RAPID_CROSSCHECK_MODE` 判定 |
| usecase | ShowRapidResult | 依頼・rapid_run を run_id で取得し RapidResultView に組み立てる |
| domain | RapidResultView | 出力順の固定(10 行)、空値を `-` に置換。`--show-output` のとき依頼の stdout / stderr 本文を末尾に付ける |
| repository / gateway | SELECT 2 本 | 読み取りのみ。INSERT / UPDATE は行わない |
| 出力 | stdout `key=value` 10 行(+ `--show-output` 本文)、stderr `info:` | 運用者の原因調査 |

## 処理フロー

```mermaid
sequenceDiagram
  actor Ops as 運用者
  box rgb(240,255,240) tier-rapid-crosscheck
    participant Pres as presentation (rapid-crosscheck-result.sh)
    participant UC as usecase (show_rapid_result)
    participant Dom as domain (build_rapid_result_view)
    participant Repo as repository
    participant GW as gateway (rdb_query)
  end
  participant DB as RDB
  participant FS as FS (実行ログ)

  Ops->>Pres: rapid-crosscheck-result.sh --run-id RUN_ID [--show-output]
  Pres->>Pres: 引数検証(run_id 形式・未知オプション)
  alt 速報クロスチェック有効判定: RAPID_CROSSCHECK_MODE=off
    Pres-->>Ops: stderr error (rapid crosscheck is off, no management db to query) / 終了コード 3
  end
  Pres->>UC: ShowRapidResult(run_id, show_output)
  UC->>Repo: rapid_request_find_by_run_id(run_id)
  Repo->>GW: SELECT rapid_crosscheck_requests
  GW->>DB: SQL
  DB-->>GW: 0 or 1 行
  alt 依頼が存在しない
    UC-->>Pres: not found
    Pres-->>Ops: stderr error: rapid crosscheck request not found run_id=... / 終了コード 3
  end
  UC->>Repo: rapid_run_find_by_run_id(run_id)
  Repo->>GW: SELECT rapid_runs
  GW->>DB: SQL
  DB-->>GW: 行
  UC->>Dom: build_rapid_result_view(request, rapid_run)
  Dom-->>UC: RapidResultView
  UC->>FS: 実行ログ INFO result shown run_id=...
  UC-->>Pres: RapidResultView
  Pres-->>Ops: stdout 固定 10 行(+ --show-output 本文) / stderr info: rapid result is for investigation only / 終了コード 0
```

## バリエーション一覧

| バリエーション名 | 値 | 処理内容 | 適用 tier | 適用箇所 |
|----------------|---|---------|----------|---------|
| クロスチェック依頼状態 | REQUESTED / CLAIMED / RUNNING / SUCCEEDED / FAILED / ABORTED | `request_status=` に英字コードをそのまま出す | tier-rapid-crosscheck | build_rapid_result_view |
| 比較ツール終了コード | 0(比較 OK) / 3(比較 NG) / 6(実行エラー) | `exit_code=` にそのまま出す(未完了は `-`) | tier-rapid-crosscheck | build_rapid_result_view |
| 速報クロスチェックのプロセス役割 | worker / runner(dispatcher) | 本コマンドは参照系。どちらのプロセスも起動しない | tier-rapid-crosscheck | show_rapid_result |
| 速報クロスチェックモード | foreground / background | 管理 DB を参照して結果を出す(両値で同じ挙動) | tier-rapid-crosscheck | rapid-crosscheck-result.sh |
| 速報クロスチェックモード | off | 速報管理 DB を使わないため終了コード 3 | tier-rapid-crosscheck | rapid-crosscheck-result.sh |

## 分岐条件一覧

| 条件名 | 判定ルール | 適用 tier | 適用箇所 | BDD Scenario |
|--------|----------|----------|---------|-------------|
| 速報結果の位置付け | 参照結果はジョブスケジューラ応答に影響しない。stderr に `info: rapid result is for investigation only; use final crosscheck for release decision` を常に出す | tier-rapid-crosscheck | rapid-crosscheck-result.sh(presentation) | 比較 NG の依頼を参照する |
| 比較ツール終了コードの対応 | 依頼の exit_code 0 → request_status=SUCCEEDED、3 / 6 / その他非 0 → FAILED(終端時に確定済み。本 UC は変換せず exit_code と status をそのまま表示する) | tier-rapid-crosscheck | build_rapid_result_view | 比較 NG の依頼を参照する |
| 速報クロスチェック有効判定 | `RAPID_CROSSCHECK_MODE=off` なら管理 DB へ接続せず、終了コード 3 で終了する | tier-rapid-crosscheck | rapid-crosscheck-result.sh(presentation) | RAPID_CROSSCHECK_MODE=off で参照する |
| 速報と確報のモデル分離 | 本コマンドは rapid_runs / rapid_crosscheck_requests のみを SELECT する。final_crosscheck_requests には触れない | tier-rapid-crosscheck | show_rapid_result | 比較 OK の依頼を参照する |
| 前の検証側の結果の表示 | 検証側を動かしたときに成功していなかった前の実行を `predecessors_failed=` に出す(CLI 契約 `shared_rules.background_order.records`) | tier-rapid-crosscheck | usecase `show_result` | 前の検証側が成功しないまま動いた検証側の結果を参照する(SPEC-018-05) |

## 計算ルール一覧

| 計算名 | 入力情報 | 計算式/ロジック | 出力情報 | 適用 tier |
|--------|---------|---------------|---------|----------|
| 前の検証側の結果 | 実行の成果物の置き場の `<role>/predecessors.txt` | 書かれている run_id をカンマでつなぐ。ファイルが無ければ `-`、置き場を読めなければ `unknown`。終了コードは変えない | stdout の `predecessors_failed=` | tier-rapid-crosscheck |
| 空値の表示 | 依頼の worker_id / exit_code / completed_at、rapid_run の blue_status / green_status | NULL → `-`(未終端の依頼は exit_code / completed_at が NULL のため `-`。`_cross-cutting/ux-ui/data-visualization.md`) | stdout の `key=value` | tier-rapid-crosscheck |
| 出力本文の付与 | `--show-output`、依頼の stdout / stderr | `--show-output` のとき 10 行の後に空行 1 行、`--- stdout ---` 行、依頼に保存された stdout 本文、`--- stderr ---` 行、stderr 本文を付ける(data-visualization.md の `--show-output` 出力構造が正) | stdout 末尾 | tier-rapid-crosscheck |
| run_id の解析 | `--run-id` の値 | 先頭 15 文字(ローカルタイムゾーンの `yyyymmddThhmmss`。タイムゾーン指示子なし)と末尾 8 文字(hex)の形式検証(`^[0-9]{8}T[0-9]{6}-{job_id}-[0-9a-f]{8}$`)。不一致は終了コード 2 | 検証結果 | tier-rapid-crosscheck |

## 状態遷移一覧

| 状態モデル | 遷移元 | 遷移先 | トリガー | 事前条件 | 事後処理 | 適用 tier |
|-----------|--------|--------|---------|---------|---------|----------|
| 該当なし(参照のみ。状態.tsv に本 UC を遷移 UC とする行は無い) | — | — | — | — | — | — |

## 関連 RDRA モデル

| モデル種別 | 要素名 | 関連 |
|-----------|--------|------|
| 業務 | クロスチェック業務 | この UC が属する業務 |
| BUC | 速報クロスチェックフロー | この UC を含む BUC(アクティビティ: 差分の原因調査) |
| アクター | 運用者 | 参照する(受益者) |
| 情報 | 速報比較依頼(rapid_crosscheck_request) | 参照する(stdout / stderr / exit_code / status / worker_id / requested_at / completed_at) |
| 情報 | 比較ツール実行結果 | 依頼レコードの列(stdout / stderr / exit_code)として参照する |
| 情報 | 速報実行(rapid_run) | blue_status / green_status を参照する |
| 情報 | 並行稼働実行(parallel_run) | run_id の相関元。本コマンドは parallel_runs を SELECT せず、依頼レコードの job_id を使う |
| 情報 | 速報クロスチェック設定 | 管理 DB 接続参照名(RAPID_DB_CONN_REF)だけを読む(spec 追加採用。BUC.tsv 未紐付け。tier-rapid-crosscheck) |
| 条件 | 速報結果の位置付け | 適用 |
| 条件 | 比較ツール終了コードの対応 | 適用 |
| 画面 | rapid-crosscheck 結果参照出力(→ CLI 出力) | stdout / stderr / 終了コード |
| イベント | 速報比較依頼の参照 | 管理 DB(RDB)への SELECT |
| 内部データストア | ジョブキュー兼管理 DB(RDB) | 参照先(relay-gate 内部の構成要素。外部システムではない) |

## 関連 USDM

| REQ ID | SPEC ID | 対応 BDD Scenario |
|--------|---------|-----------------|
| REQ-005 | SPEC-005-05 | 比較 NG の依頼を参照する(SPEC-005-05) |
| REQ-018 | SPEC-018-05 | 前の検証側が成功しないまま動いた検証側の結果を参照する(SPEC-018-05) |
| REQ-011 | SPEC-011-02 | 比較 OK の依頼を参照する(SPEC-011-02) ※ 依頼レコードの stdout / stderr / exit_code を表示する |

> 機械可読の正本は `spec-event.yaml` の `use_cases[].usdm`(本表と同内容)。「対応 BDD Scenario」列は本 UC の `Scenario:` 名(接尾の SPEC ID を含む完全名)を「 / 」で区切って列挙し、Scenario 名以外の補足は「※」以降に置く。区切りは人が読む用で、Scenario 名自体に「 / 」を含むものがあるため機械分割には使わず、機械照合は `spec-event.yaml` の `scenarios[]` を使う。

## E2E 完了条件(BDD)

### 正常系

```gherkin
Feature: 速報比較結果を参照する

  Scenario: 比較 OK の依頼を参照する(SPEC-011-02)
    Given RAPID_CROSSCHECK_MODE=background である
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=SUCCEEDED, exit_code=0, worker_id=worker-01, requested_at=2026-08-30T11:46:00, completed_at=2026-08-30T11:47:01, stdout="result=OK rows=1000", stderr="" の行がある
    And rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e, blue_status=SUCCEEDED, green_status=SUCCEEDED の行がある
    When 運用者が `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コードは 0 である
    And stdout は固定 10 行で、`run_id=20260830T113000-JOB001-3f9a1c2e` / `job_id=JOB001` / `request_status=SUCCEEDED` / `blue_status=SUCCEEDED` / `green_status=SUCCEEDED` / `exit_code=0` / `worker_id=worker-01` / `requested_at=2026-08-30T11:46:00` / `completed_at=2026-08-30T11:47:01` / `predecessors_failed=-` の順である
    And final_crosscheck_requests は参照されない

  Scenario: 比較 NG の依頼を参照する(SPEC-005-05)
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, status=FAILED, exit_code=3, stdout="result=NG mismatch=12", stderr="rows differ" の行がある
    And rapid_runs に同 run_id, blue_status=SUCCEEDED, green_status=SUCCEEDED の行がある
    When 運用者が `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コードは 0 である
    And stdout に `request_status=FAILED` と `exit_code=3` が出る
    And stderr に `info: rapid result is for investigation only; use final crosscheck for release decision` が出る

  Scenario: --show-output で比較ツールの出力本文を確認する
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, stdout="result=NG mismatch=12", stderr="rows differ" の行がある
    When 運用者が `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e --show-output` を実行する
    Then 終了コードは 0 である
    And stdout の 10 行の後に空行 1 行、`--- stdout ---` 行、`result=NG mismatch=12` 行、`--- stderr ---` 行、`rows differ` 行の順で出る(`_cross-cutting/ux-ui/data-visualization.md` の `--show-output` 出力構造が正)

  Scenario: 前の検証側が成功しないまま動いた検証側の結果を参照する(SPEC-018-05)
    Given 前の検証側が失敗したまま動いた検証側の速報比較が終わっている
    When 速報比較結果を参照する
    Then 成功していなかった前の実行の run_id が出る
```

### 異常系

```gherkin
  Scenario: 存在しない run_id を参照する
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB999-00000000 の行が無い
    When 運用者が `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB999-00000000` を実行する
    Then 終了コードは 3 である
    And stderr に `error: rapid crosscheck request not found run_id=20260830T113000-JOB999-00000000` が出る
    And stdout は 0 行である

  Scenario: RAPID_CROSSCHECK_MODE=off で参照する
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off が定義されている
    When 運用者が `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コードは 3 である
    And stderr に `error: rapid crosscheck is off; no management db to query mode=off` が出る
    And 管理 DB への接続は行われない
```

## ティア別仕様

- [速報クロスチェックティア](tier-rapid-crosscheck.md)

### 統合 API Spec

- [CLI コマンド契約](../../../_cross-cutting/api/cli-command-contract.yaml)(`rapid-crosscheck-result.sh`)
- [AsyncAPI Spec](../../../_cross-cutting/api/asyncapi.yaml)(本 UC は publish / subscribe しない)
