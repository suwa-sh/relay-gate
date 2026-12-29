# execution-spec.json を確定保存する

## 概要

run 開始時(並行稼働実行の STARTED 遷移時)に、各 slot runner がジョブマップから解決した自 slot の実行設定(host・user・script・work_dir・fixed_params・hang_detect_limit_minutes・credential_ref・map_version)と実装版(impl_version。出所は feature flag の `BLUE_IMPL` / `GREEN_IMPL`。facade が環境変数で runner に渡す)を、run 単位で 1 ファイルの `facade/<run_id>/execution-spec.json` の `slots.<role>` 節として一度だけ確定保存する。マップ版はジョブマップの任意列 `map_version` を転記し、列が無ければ `null`。ローカル実行(host / user が無い・空)では `host` / `user` を `null` で保存する。run 単位のキー(run_id / parent_run_id / job_id / params / rapid_crosscheck_mode)は最初に書いた runner が書き、以後変更しない。既に自 slot の節があれば何もしない。同じ run_id / role の通常起動の再起動(前回の runner が保存の後・公開の前に停止し、`exitcode.txt` も `aborted.txt` も無い。`started-at.txt` があるかどうかによらない)では、実装はそのときのジョブマップから解決した実行先(`EXECUTION_TARGET_*`)で動き、保存済みの節は使わず変えもしない。再起動の前にジョブマップを変更していると、保存済みの節と実際に動かした実行先が食い違いうる(CLI 契約 runner IF の idempotency)。認証情報は値を保存せず参照名だけを保存する。`--execution-spec <path>` 指定の復元起動では書き込まない。通常起動で自 slot の `BLUE_IMPL` / `GREEN_IMPL` または `RAPID_CROSSCHECK_MODE` が届かない・範囲外(facade.sh を介さない起動で起こる)なら、保存せずに設定検証エラー(終了コード 2)で止める。保存の段は共通ライブラリ `lib/runner-spec.sh` の保存の入口 `finalize_execution_spec` に置き、自作の runner も同じ呼び方で使える(CLI 契約 runner IF の `standard_runner.runner_spec_library`)。

## データフロー

```mermaid
graph LR
  subgraph FACADE["tier-facade"]
    U["usecase\nFinalizeExecutionSpecCommand"]
    D["domain\nExecutionSpec(run 単位キー + slots.role 節)\nSlotSpec(mode, host, user, script, work_dir,\nfixed_params, hang_detect_limit_minutes, credential_ref,\nmap_version, impl_version(BLUE_IMPL / GREEN_IMPL 由来), finalized_at)"]
    R["repository\nExecutionSpecRepository(lock 取得 → 読み込み → 自 slot 節追加 → 全体置換)"]
    G["gateway\nFilesystemAdapter(mkdir lock / 一時ファイル → mv)"]
    U -->|"function 呼び出し"| D
    U -->|"function 呼び出し"| R
    R -->|"function 呼び出し"| G
  end
  subgraph FS["FS(成果物ディレクトリ)"]
    LOCK[("facade/run_id/execution-spec.lock")]
    SPEC[("facade/run_id/execution-spec.json\nslots.blue / slots.green")]
    TMP[("facade/run_id/execution-spec.json.tmp")]
  end
  G -->|"mkdir(排他取得)"| LOCK
  G -->|"ファイル読み込み(既存があれば)"| SPEC
  G -->|"ファイル書き込み"| TMP
  TMP -->|"mv(全体置換)"| SPEC
```

| レイヤー | データモデル | 変換内容 |
|---------|------------|---------|
| usecase | FinalizeExecutionSpecCommand | ExecutionTarget + role + mode(+ 最初の runner なら run 単位キー)→ SlotSpec を組み立てて repository に一度きり追加を依頼 |
| domain | ExecutionSpec / SlotSpec | JSON 化と節追加の純粋関数。`credential_ref` は参照名のみ。他 slot の節は変更しない |
| repository | ExecutionSpecRepository | `execution-spec.lock` を `mkdir` で取得 → 既存ファイルを読む(無ければ run 単位キーから新規作成)→ `slots.<role>` が無ければ追加(あれば何もしない)→ 一時ファイルへ全体を書く → `mv` で置換 → lock 解放 |
| gateway | FilesystemAdapter | `mkdir`(原子的な排他)、`.tmp` 書き込み、`mv`、`rmdir` |

## 処理フロー

```mermaid
sequenceDiagram
  actor Sched as ジョブスケジューラ(facade 経由)
  box rgb(240,255,240) tier-facade
    participant UC as usecase(runner)
    participant Dom as domain
    participant Repo as repository
    participant GW as gateway
  end
  participant FS as FS(成果物)

  Sched->>UC: 解決済み ExecutionTarget + role + mode(前 UC の結果)
  alt リランの実行設定復元: --execution-spec 指定あり
    UC->>UC: 書き込まない(既存 spec を正本として読む)
  else 通常起動
    alt 保存前の環境変数の検査: 自 slot の *_IMPL → RAPID_CROSSCHECK_MODE の順で、未設定・空・範囲外がある
      UC->>GW: Runner Result を揃える(exitcode.txt=2、stderr.log に最初の 1 行)
      UC-->>Sched: 終了コード 2(execution-spec.json は作らず、既存のファイルも変えない)
    else 検査を通った
      UC->>Dom: SlotSpec を組み立てる
      UC->>Repo: 自 slot 節を一度きり追加
      Repo->>GW: lock 取得
      GW->>FS: mkdir execution-spec.lock(失敗なら 0.5 秒待って再試行、最大 30 秒。仮採用)
      GW->>FS: execution-spec.json を読む
      alt 実行設定の確定条件: slots.role が既にある
        Repo-->>UC: 保存済み(何もしない)
      else 無い
        alt ファイル自体が無い
          Repo->>Dom: run 単位キー(run_id / parent_run_id=null / job_id / params / rapid_crosscheck_mode)で新規作成
        end
        Repo->>Dom: slots.role 節を追加(他 slot の節は変更しない)
        Repo->>GW: 一時ファイルへ全体を書く
        GW->>FS: execution-spec.json.tmp
        GW->>FS: mv execution-spec.json.tmp execution-spec.json(成果物公開判定)
      end
      GW->>FS: rmdir execution-spec.lock
      Repo-->>UC: 保存先 URI
    end
  end
  UC-->>Sched: 次 UC「実装スクリプトを実行して Runner Result を出力する」へ(終了コード 2 で止めた場合を除く)
```

## バリエーション一覧

| バリエーション名 | 値 | 処理内容 | 適用 tier | 適用箇所 |
|----------------|---|---------|----------|---------|
| run role(成果物ディレクトリ区分) | blue | `slots.blue` 節を blue runner が書く | tier-facade | repository `save_slot_spec_once` |
| run role(成果物ディレクトリ区分) | green | `slots.green` 節を green runner が書く | tier-facade | repository `save_slot_spec_once` |
| run role(成果物ディレクトリ区分) | rapid-crosscheck | slot runner は書かない。速報側の hang_detect_limit_minutes はハング検知定期ジョブ設定(hang-detector.env の RAPID_HANG_DETECT_LIMIT_MINUTES)から読む | tier-facade | — |
| slot 実行モード | foreground / background | `slots.<role>.mode` に記録 | tier-facade | domain `SlotSpec` |
| slot 実行モード | off | 節を持たない(runner が起動しないため) | tier-facade | — |
| ハング検知上限設定 | 60 分(導入時既定) | ジョブマップの値を `slots.<role>.hang_detect_limit_minutes` にそのまま保存 | tier-facade | domain `SlotSpec` |
| ハング検知上限設定 | 0(検知対象外) | 同上 | tier-facade | domain `SlotSpec` |
| ハング検知上限設定 | ジョブごとの調整値 | 同上。以後のジョブマップ変更は同じ run に反映しない | tier-facade | repository `save_slot_spec_once` |

## 分岐条件一覧

| 条件名 | 判定ルール | 適用 tier | 適用箇所 | BDD Scenario |
|--------|----------|----------|---------|-------------|
| 実行設定の確定条件 | `slots.<role>` が存在しないときだけ自 slot 節を追加する。存在すれば内容を比較せず何もしない。run 単位キーはファイル新規作成時にだけ書く。run 開始時(runner の解決直後、実装実行前)に保存する。同じ run_id / role の通常起動の再起動(`exitcode.txt` も `aborted.txt` も無い。`started-at.txt` があるかどうかによらない)で節が既にあっても、保存済みの節は実装の起動に使わず、実装はそのときのジョブマップから解決した実行先(`EXECUTION_TARGET_*`)で動く。再起動の前にジョブマップを変更していると、保存済みの節と実際に動かした実行先が食い違いうる | tier-facade | repository `save_slot_spec_once` | run 開始時に自 slot の節を保存する(SPEC-004-03) / 既存の節は上書きしない(SPEC-004-03) / blue と green の両方が保存すると両節が揃う |
| 認証情報の非保存 | JSON には `credential_ref`(参照名)だけを書く。relay-gate は SSH 鍵ファイルの中身や実行環境の鍵パス・パスワード・トークンを自ら読んで書くことはしない。`credential_ref` 列の値は加工せずにそのまま転記する(形式の検査・除去はしない。参照名の形式に合わない値もジョブマップの検証で warn して受理された値としてそのまま転記される。形式の扱いの正本は CLI 契約 `config_files` の `<slot>-job-map.csv` columns.credential_ref) | tier-facade | domain `SlotSpec` | 認証情報の値を保存しない(SPEC-004-03) |
| 成果物公開判定 | `execution-spec.lock` を `mkdir` で取得してから読み書きし、`.tmp` に全文を書いてから `mv` で全体を置換する。確定名が存在するときのみ完了とみなす | tier-facade | gateway `filesystem_adapter` | 一時ファイル経由で確定保存する(SPEC-003-03) |
| 保存前の環境変数の検査(条件「速報クロスチェック有効判定」の前提) | 通常起動では、lock を取って既存の `execution-spec.json` を読むより先に、自 slot の `BLUE_IMPL` / `GREEN_IMPL` が非空か → `RAPID_CROSSCHECK_MODE` が foreground / background / off のいずれかか、の順に確かめる。最初に当たった 1 つで設定検証エラー(終了コード 2、`execution-spec.json` を書かない)。値が無いことを off とみなさない(off は運用者が feature flag で選ぶ値)。文言は tier-facade.md のコマンド契約 | tier-facade | usecase `finalize_execution_spec` | 保存フェーズは RAPID_CROSSCHECK_MODE が届かないとき exitcode.txt=2 で終了し execution-spec.json を作らない / 保存フェーズは RAPID_CROSSCHECK_MODE が範囲外なら exitcode.txt=2 で終了し既存のファイルを変えない / 保存フェーズは自 slot の *_IMPL と RAPID_CROSSCHECK_MODE が両方欠けると *_IMPL の行だけを出す / 保存フェーズは自 slot の節が既にある再起動でも RAPID_CROSSCHECK_MODE が範囲外なら終了コード 2 で終了する(tier-facade.md) |
| リランの実行設定復元 | runner IF に `--execution-spec <path>` があれば書き込まない(background-rerun.sh が新 run ディレクトリへコピーし `run_id` / `parent_run_id` / `restored_at` を書き換える。UC「元の execution-spec.json から復元して新しい run_id で起動する」) | tier-facade | usecase `finalize_execution_spec` | 復元起動では保存しない(SPEC-009-02) |

## 計算ルール一覧

| 計算名 | 入力情報 | 計算式/ロジック | 出力情報 | 適用 tier |
|--------|---------|---------------|---------|----------|
| JSON 組み立て | ExecutionTarget、PARAM...、run_id、job_id、role、mode、環境変数 RELAY_GATE_RECORD_CROSSCHECK_MODE(無ければ RAPID_CROSSCHECK_MODE)/ BLUE_IMPL / GREEN_IMPL | 下記スキーマ。文字列は JSON エスケープ。配列は要素順保持。jq 非依存(printf / sed で生成・節挿入)。`impl_version` は自 slot の `BLUE_IMPL`(role=blue)/ `GREEN_IMPL`(role=green)を転記。`map_version` はジョブマップの任意列を転記し列が無ければ `null`。`host` / `user` はローカル実行なら `null` | execution-spec.json 本文 | tier-facade |
| 節追加 | 既存 JSON、SlotSpec | 既存の `slots` オブジェクト末尾に `"<role>": {...}` を追加。既存節と run 単位キーは文字列として保持する | 新 JSON | tier-facade |
| 保存先 URI | RELAY_GATE_ARTIFACT_ROOT、run_id | `$RELAY_GATE_ARTIFACT_ROOT/facade/<run_id>/execution-spec.json` | spec_uri | tier-facade |

### execution-spec.json スキーマ(canonical C1)

```json
{
  "schema_version": "1",
  "run_id": "20260830T113000-JOB001-3f9a1c2e",
  "parent_run_id": null,
  "job_id": "JOB001",
  "params": ["20260830"],
  "rapid_crosscheck_mode": "background",
  "slots": {
    "blue":  {"mode": "foreground", "host": "host-blue-01", "user": "batch", "script": "/opt/legacy/bin/job001.sh", "work_dir": "/var/legacy/work", "fixed_params": [], "hang_detect_limit_minutes": 0, "credential_ref": "ssh-key-blue", "map_version": "map-v3", "impl_version": "blue-2.9.1", "finalized_at": "2026-08-30T11:30:01Z"},
    "green": {"mode": "background", "host": "host-green-01", "user": "batch", "script": "/opt/app/bin/job001.sh", "work_dir": "/var/app/work", "fixed_params": ["--mode", "full"], "hang_detect_limit_minutes": 60, "credential_ref": "ssh-key-green", "map_version": "map-v3", "impl_version": "green-1.4.0", "finalized_at": "2026-08-30T11:30:00Z"}
  }
}
```

- `run_id` は facade が発行した値(`{ローカル yyyymmddThhmmss}-{job_id}-{8 桁 hex}`。成果物ディレクトリ名・管理 DB の `parallel_runs.run_id` と同じ値)
- `rapid_crosscheck_mode` は `foreground` / `background` / `off`(facade から環境変数 `RELAY_GATE_RECORD_CROSSCHECK_MODE` で渡された実際のモード。無い・範囲外なら `RAPID_CROSSCHECK_MODE` の値)。`RAPID_CROSSCHECK_MODE` が届かない・範囲外なら保存しない(分岐条件「保存前の環境変数の検査」)
- `slots.<role>.impl_version` は feature flag の `BLUE_IMPL` / `GREEN_IMPL`、`map_version` はジョブマップの任意列(無ければ `null`)、`host` / `user` はローカル実行なら `null`

## 状態遷移一覧

| 状態モデル | 遷移元 | 遷移先 | トリガー | 事前条件 | 事後処理 | 適用 tier |
|-----------|--------|--------|---------|---------|---------|----------|
| 該当なし | — | — | この UC は状態を遷移させない(並行稼働実行の STARTED 遷移は UC「slot 実行モードを選択して runner を起動する」。本 UC はその遷移時に保存する) | — | — | — |

## 関連 RDRA モデル

| モデル種別 | 要素名 | 関連 |
|-----------|--------|------|
| 業務 | 実装切替業務 | この UC が属する業務 |
| BUC | 実装切替ジョブ実行フロー | この UC を含む BUC |
| アクター | 運用者 | 受益者(障害調査・リランの根拠) |
| 情報 | 実行設定(execution-spec) | 保存対象。実装版の出所は feature flag の BLUE_IMPL / GREEN_IMPL、マップ版の出所はジョブマップ側の版(map_version) |
| 情報 | ジョブマップ | 解決元(前 UC)。map_version は末尾の任意列 |
| 情報 | ハング検知上限設定 | slots.<role>.hang_detect_limit_minutes |
| 情報 | 並行稼働実行(parallel_run) | execution_spec_uri が参照する。run_id は成果物ディレクトリ名と同じ値 |
| 条件 | 実行設定の確定条件 / 認証情報の非保存 / 成果物公開判定 / リランの実行設定復元 | 分岐条件一覧を参照 |
| 画面 | slot runner 実行設定確定出力(→ CLI 出力) | 実行ログ |

## 関連 USDM

| REQ ID | SPEC ID | 対応 BDD Scenario |
|---|---|---|
| REQ-001 | SPEC-001-01 | run 開始時に自 slot の節を保存する(SPEC-004-03) ※ AC「実装版は BLUE_IMPL / GREEN_IMPL を出所とする」の実行側。impl_version の出所 |
| REQ-004 | SPEC-004-03 | run 開始時に自 slot の節を保存する(SPEC-004-03) / 既存の節は上書きしない(SPEC-004-03) / 認証情報の値を保存しない(SPEC-004-03) |
| REQ-004 | SPEC-004-04 | ローカル実行と任意列なしのジョブマップでは host / user / credential_ref / map_version を null で保存する(SPEC-004-04) |
| REQ-003 | SPEC-003-03 | 一時ファイル経由で確定保存する(SPEC-003-03) |
| REQ-009 | SPEC-009-02 | 復元起動では保存しない(SPEC-009-02) |
| REQ-011 | SPEC-011-04 | execution-spec.json の run_id は成果物ディレクトリ名と管理 DB の run_id と同じ値である(SPEC-011-04) |

> 機械可読の正本は `spec-event.yaml` の `use_cases[].usdm`(本表と同内容)。「対応 BDD Scenario」列は本 UC の `Scenario:` 名(接尾の SPEC ID を含む完全名)を「 / 」で区切って列挙し、Scenario 名以外の補足は「※」以降に置く。区切りは人が読む用で、Scenario 名自体に「 / 」を含むものがあるため機械分割には使わず、機械照合は `spec-event.yaml` の `scenarios[]` を使う。

## E2E 完了条件(BDD)

### 正常系

```gherkin
Feature: execution-spec.json を確定保存する

  Scenario: run 開始時に自 slot の節を保存する(SPEC-004-03)
    Given green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version" で、JOB001 行が host=host-green-01 user=batch work_dir=/var/app/work script=/opt/app/bin/job001.sh fixed_params="[""--mode"",""full""]" hang_detect_limit_minutes=60 credential_ref=ssh-key-green map_version=map-v3 である
    And feature flag に BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off GREEN_IMPL=green-1.4.0 がある
    When ジョブスケジューラが relay-gate.sh JOB001 20260830 を実行する
    Then facade/<run_id>/execution-spec.json が存在する
    And run 単位キーは run_id=<run_id> parent_run_id=null job_id=JOB001 params=["20260830"] rapid_crosscheck_mode=off である
    And slots.green は mode=foreground host=host-green-01 user=batch script=/opt/app/bin/job001.sh work_dir=/var/app/work fixed_params=["--mode","full"] hang_detect_limit_minutes=60 credential_ref=ssh-key-green map_version=map-v3 impl_version=green-1.4.0 を含む(impl_version は GREEN_IMPL の値)
    And slots.blue は存在しない
    And 実装スクリプトの起動より前に確定保存されている

  Scenario: ローカル実行と任意列なしのジョブマップでは host / user / credential_ref / map_version を null で保存する(SPEC-004-04)
    Given blue-job-map.csv のヘッダーが "job_id,work_dir,script,fixed_params,hang_detect_limit_minutes" で JOB001 行がある
    And feature flag に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.9.1 がある
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then slots.blue は host=null user=null credential_ref=null map_version=null impl_version=blue-2.9.1 を含む

  Scenario: execution-spec.json の run_id は成果物ディレクトリ名と管理 DB の run_id と同じ値である(SPEC-011-04)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background がある
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then facade/<run_id>/execution-spec.json の run_id は <run_id> と等しく、parallel_runs.run_id とも等しい
    And <run_id> は ^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$ に一致する

  Scenario: blue と green の両方が保存すると両節が揃う
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background があり両ジョブマップに JOB001 の行(blue は hang_detect_limit_minutes=0、green は 60)がある
    When ジョブスケジューラが relay-gate.sh JOB001 を実行し両 runner が保存を終える
    Then execution-spec.json に slots.blue(mode=foreground hang_detect_limit_minutes=0)と slots.green(mode=background hang_detect_limit_minutes=60)の両方がある
    And run 単位キーは 1 組だけで、rapid_crosscheck_mode=background である
    And facade/<run_id>/execution-spec.lock は残っていない

  Scenario: 既存の節は上書きしない(SPEC-004-03)
    Given run_id=20260830T113000-JOB001-3f9a1c2e の execution-spec.json に slots.green が host=host-green-01 map_version=map-v3 で保存済みである
    And Runner Result はまだ公開されていない(前回の runner が保存の後・公開の前に停止した。green/ に exitcode.txt も aborted.txt もまだ無い)
    And その後 green-job-map.csv の JOB001 行を host=host-green-02 map_version=map-v4 に変更した
    When 同じ run_id で green runner を再度起動する
    Then slots.green は host=host-green-01 map_version=map-v3 のままで、slots.green は 1 つだけである
    And 実行ログに "execution-spec slot already exists run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出る

  Scenario: 一時ファイル経由で確定保存する(SPEC-003-03)
    Given green runner が execution-spec.json を保存しようとしている
    When 保存処理が完了する
    Then facade/<run_id>/execution-spec.json.tmp と execution-spec.lock は存在しない
    And facade/<run_id>/execution-spec.json は完全な JSON である

  Scenario: 復元起動では保存しない(SPEC-009-02)
    Given background-rerun.sh が新 run_id=20260830T150000-JOB001-9b8c7d6e のディレクトリに元の execution-spec.json をコピーしている
    When green runner を --execution-spec facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json 付きで起動する
    Then runner はジョブマップを読まず、execution-spec.json の更新日時は変わらない
```

### 異常系

```gherkin
  Scenario: 認証情報の値を保存しない(SPEC-004-03)
    Given ジョブマップの credential_ref 列が ssh-key-green である
    And 実行環境に SSH 秘密鍵 /home/batch/.ssh/id_green が存在する
    When run を開始する
    Then execution-spec.json に "ssh-key-green" は含まれるが "/home/batch/.ssh/id_green" と鍵の内容は含まれない(credential_ref が参照名なので、relay-gate が鍵パスや鍵の内容を書く経路は無い)

  Scenario: 成果物ディレクトリへ書き込めない場合は終了コード 6 で終了する
    Given facade/<run_id>/ が読み取り専用である
    When green runner が execution-spec.json を保存しようとする
    Then runner は終了コード 6 で終了する
    And 実行ログに "ERROR execution-spec write failed run_id=<run_id> role=green path=<path>" が出る
    And 実装スクリプトは起動されない

  Scenario: 残留した古い lock は強制取得する
    Given facade/<run_id>/execution-spec.lock が 120 秒前の mtime で残っている(前回の runner がクラッシュ)
    When green runner が保存しようとする
    Then lock を強制取得して保存を完了し、実行ログに "WARN stale execution-spec lock reclaimed run_id=<run_id> age_seconds=120" が出る
```

## ティア別仕様

- [facade / slot runner ティア](tier-facade.md)

### 統合契約

- [CLI コマンド契約](../../../_cross-cutting/api/cli-command-contract.yaml)(runner IF を uses。共通ライブラリ `lib/runner-spec.sh` の呼び方は runner IF の `standard_runner.runner_spec_library`)
- [AsyncAPI Spec](../../../_cross-cutting/api/asyncapi.yaml)(この UC は publish / subscribe しない)
- 復元起動: [元の execution-spec.json から復元して新しい run_id で起動する](../../../実行復旧業務/background%20側リランフロー/元の%20execution-spec.json%20から復元して新しい%20run_id%20で起動する/spec.md)
