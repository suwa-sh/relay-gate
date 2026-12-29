# execution-spec.json を確定保存する - facade / slot runner ティア仕様

## 変更概要

slot runner の usecase(保存フェーズ)、domain(ExecutionSpec / SlotSpec の JSON 化と節追加)、repository(lock 付きの一度きり追加)、gateway(`mkdir` lock、一時ファイル → `mv`)を新規実装する。CLI の入口は runner IF(UC「ジョブマップで JOB_ID から実行先を解決する」)と共通で、本 UC は解決直後・実装実行前に呼ばれる内部フェーズ。execution-spec.json は **run 単位で 1 ファイル**、slot ごとの `slots.<role>` 節を各 runner が書く(canonical C1)。保存の段は relay-gate が提供する共通ライブラリ `lib/runner-spec.sh` に置き、標準の slot runner と自作の runner は同じ呼び方で使う(下記)。

### 共通ライブラリ `lib/runner-spec.sh` の呼び方(自作の runner へ約束する入口)

正本は CLI 契約 runner IF の `standard_runner.runner_spec_library`(後方互換を保つ対象。変えるときは仕様の変更が要る)。下表は読むための索引で、引数・戻り値の細部は契約の節だけに従う。

| 関数 | 役割 | 結果の受け取り方 |
|---|---|---|
| `finalize_execution_spec <script> <run_id> <job_id> <role> <mode> [PARAM...]` | 保存の入口(本 UC のバリデーションと書き込み手順。通常起動だけで呼ぶ) | 戻り値 0 は保存した、または自 slot の節が既にあった。保存先は `RUNNER_SPEC_URI`。0 以外は保存していない。`RUNNER_SPEC_EXIT_CODE`(2 または 6)で終える。Runner Result は関数の中で揃え済み |

- 呼ぶ前提: 同じシェルで `resolve_execution_target` と `runner_resolve_guard_existing_result`(`lib/runner-resolve.sh`。UC「ジョブマップで JOB_ID から実行先を解決する」)が戻り値 0 を返していること。関数は `EXECUTION_TARGET_*` を読む
- 読む環境変数: `RELAY_GATE_CONFIG_DIR` / `RELAY_GATE_ARTIFACT_ROOT`(保存先の基準)/ `RELAY_GATE_LOG_DIR`、`RAPID_CROSSCHECK_MODE`、自 slot の `BLUE_IMPL` / `GREEN_IMPL`、`RELAY_GATE_NOW`(設定時。`finalized_at`)
- `lib/runner-spec.sh` を `source` すると、解決のライブラリが未読み込みなら一緒に読み込まれ、読み込み済みなら読み直さない(解決の結果を消さない)。`source` した側の `set` のオプションと `trap` を変えず、プロセスの stdout / stderr には何も出さない
- 保存の段の規則(lock・節の追加・エラーの文言・検査の順)の正本は本 UC と runner IF のまま。契約の節は呼び方だけを定める

## コマンド契約

### $BLUE_RUNNER / $GREEN_RUNNER(runner IF。保存フェーズ)

- **書式**: `<runner> --run-id <run_id> --job-id <JOB_ID> --role blue|green --mode foreground|background [--execution-spec <path>] -- [PARAM...]`
- **アクセス権**: 内部呼び出し(facade.sh / background-rerun.sh)

#### 引数・オプション(本フェーズで使う項目)

| 名前 | 型 | 必須 | 既定値 | 説明 |
|------|---|------|-------|------|
| --run-id | string | Yes | なし | 保存先 `facade/<run_id>/` と run 単位キー `run_id` |
| --job-id | string | Yes | なし | run 単位キー `job_id` |
| --role | enum | Yes | なし | `slots.<role>` のキー |
| --mode | enum | Yes | なし | `slots.<role>.mode` |
| --execution-spec | string | No | なし | 指定時は本フェーズをスキップする |
| -- PARAM... | string[] | No | 0 個 | run 単位キー `params`(最初の runner が書く) |

- **stdin**: なし
- **環境変数**(facade.sh が feature-flag.env を読んで渡す。runner は feature-flag.env を読まない): `RELAY_GATE_RECORD_CROSSCHECK_MODE`(run 単位キー `rapid_crosscheck_mode` に書く値。foreground の runner には動きを止めるために `RAPID_CROSSCHECK_MODE=off` が渡るため、実際のモードはこちらで受け取る。未設定・空・列挙外なら `RAPID_CROSSCHECK_MODE` の値を書き、列挙外のときは実行ログに `WARN` を残す。保存は止めない)、`RAPID_CROSSCHECK_MODE`(foreground / background / off)、`BLUE_IMPL`(role=blue の `slots.blue.impl_version`)/ `GREEN_IMPL`(role=green の `slots.green.impl_version`)。復元起動(`--execution-spec`)では `*_IMPL` は渡されず、spec の値を使う。通常起動での検査(facade.sh を介さずに runner を起動し、値が届かない・範囲外のときに当たる。facade.sh 経由では facade.sh が検査済みの値を必ず渡す):

| 検査の順 | 環境変数 | 不正の条件 | stderr.log の 1 行 |
|---|---|---|---|
| 1 | 自 slot の `BLUE_IMPL` / `GREEN_IMPL` | 未設定・空 | `error: option required option=GREEN_IMPL`(role=blue なら `BLUE_IMPL`) |
| 2 | `RAPID_CROSSCHECK_MODE` | 未設定・空 | `error: option required option=RAPID_CROSSCHECK_MODE` |
| 2 | `RAPID_CROSSCHECK_MODE` | foreground / background / off 以外 | `error: invalid value env=RAPID_CROSSCHECK_MODE value=<値>`(値の制御文字は CLI 契約 `conventions.output_format.control_chars` の可視表記) |

  - どれも設定検証エラー。Runner Result を揃えて exitcode.txt=2、runner は終了コード 2。`execution-spec.json` は作らず、既存のファイルも変えない(null や既定値で埋めて保存しない。値が無いことを off とみなさない)
  - 最初に当たった 1 つだけを stderr.log に出す。hint の行は付けない(feature-flag.env の検査の `key=` と `hint: use foreground, background or off` は facade.sh / validate-config.sh のもの)
  - 2 つの検査は、lock を取って既存の `execution-spec.json` を読むより先に行う。自 slot の節が既にあり exitcode.txt がまだ無い再起動でも、不正なら終了コード 2(exitcode.txt が既にある再起動は、二重起動の判定が既存の値で先に終える)
  - 復元起動は保存しないため、この検査の対象外
  - `RELAY_GATE_NOW`(設定時。`finalized_at`)の形式の検査はこの表に含めない(CLI 契約 `conventions.environment_variables` の規則。保存の段は形式が正しい値を前提とする)
  - この検査で止めたときの実行ログの行は約束しない(結果の正本は stderr.log と exitcode.txt)

## 出力契約

- **stdout / stderr**: なし(実行ログのみ)
- **実行ログの行形式**: `_cross-cutting/ux-ui/ui-design.md` のログ行形式 `{script} {run_id} {ローカル出力日時} {LEVEL} {message}` に従う。情報「実行ログ」の属性「出力日時」はこの ローカル時刻列に対応する
- **成果物**: `facade/<run_id>/execution-spec.json`(UTF-8、末尾改行、パーミッション 0640。仮採用)。一時的に `execution-spec.lock`(ディレクトリ)と `execution-spec.json.tmp` が現れる
- **終了コード**:

| コード | 意味 | 条件 |
|-------|------|------|
| 0 | 保存完了 または 自 slot 節が既存(何もしない) または 復元起動でスキップ | 次フェーズへ |
| 2 | 入力・設定検証エラー | 通常起動: 自 slot の `BLUE_IMPL` / `GREEN_IMPL` が未設定・空、`RAPID_CROSSCHECK_MODE` が未設定・空・列挙外(上記の環境変数の検査。exitcode.txt=2。`execution-spec.json` を書かない)。復元起動: `--execution-spec` のファイルなし / spec の run_id・job_id が引数と不一致 / 必須フィールド欠落(exitcode.txt=2。検証の正本は UC「実装スクリプトを実行して Runner Result を出力する」) |
| 6 | 実行エラー | lock 取得のタイムアウト(30 秒。仮採用)・一時ファイル書き込み失敗・`mv` 失敗は stderr.log `error: execution-spec write failed run_id=... role=... path=...`、既存 JSON の解析失敗(`slots` なし・run_id 不一致を含む)は `error: execution-spec invalid path=... run_id=...`。いずれも Runner Result 3 ファイル(`exitcode.txt=6`)を可能な限り揃える |

## UC ロジック

- **書き込み手順**(repository `save_slot_spec_once`):
  1. `mkdir <run_dir>/execution-spec.lock` で排他を取得する。失敗したら 0.5 秒待って再試行(最大 30 秒)。lock の mtime が 60 秒より古ければ残留とみなして強制取得する(`rmdir` → `mkdir`。実行ログに `WARN stale execution-spec lock reclaimed run_id=... age_seconds=...`。仮採用)
  2. `execution-spec.json` があれば読む。無ければ run 単位キー(`schema_version` / `run_id` / `parent_run_id=null` / `job_id` / `params` / `rapid_crosscheck_mode`)と空の `slots` で新規作成する
  3. `slots.<role>` が既にあれば何もしない(実行ログに `INFO execution-spec slot already exists`)。無ければ自 slot の節を追加する。他 slot の節と run 単位キーは変更しない
  4. `execution-spec.json.tmp` へ全体を書き、`mv` で `execution-spec.json` を置換する
  5. `rmdir execution-spec.lock` で解放する(手順 2〜4 が失敗しても必ず解放する)
- **バリデーション**: ExecutionTarget が揃っていること(前フェーズで検証済み)。`credential_ref` / `map_version` は列が無い・空なら `null`。`host` / `user` はローカル実行なら `null`。通常起動では、書き込み手順 1 の前に、自 slot の `BLUE_IMPL` / `GREEN_IMPL` が非空であること → `RAPID_CROSSCHECK_MODE` が foreground / background / off のいずれかであること、の順に確かめ、最初に当たった 1 つで終了コード 2 にする(上記の環境変数の検査。保存の段は実装の実行の段の検査(off 以外のときの `RAPID_CROSSCHECK_RUNNER` と rapid-crosscheck.env)より前)。復元起動(`--execution-spec`)の spec なし・run_id 不一致・欠落は 2(契約 runner IF exit_codes 2)。通常起動で既存 JSON が解析できない・`slots` を持たない・`run_id` が `--run-id` と一致しない場合は契約どおり 6(stderr.log は `error: execution-spec write failed ...` ではなく `error: execution-spec invalid path=... run_id=...`。上記の終了コード表と同じ)
- **確認プロンプト**: なし
- **冪等性**: 同一 run・同一 role で何度起動しても節は増えない(内容比較なし)。blue / green が同時に保存しても lock により逐次化され、両節が揃う
- **エラーハンドリング**: 書き込み失敗は usecase が 1 回だけ実行ログに ERROR を出し、gateway で Runner Result 3 ファイルを揃えて終了コード 6 で終了する。実装スクリプトは起動しない
- **クラッシュ耐性**:
  - lock 取得後・`mv` 前に落ちた場合: `.tmp` と `lock` が残る。確定名は変更されていない(前の内容のまま、または未作成)。次の runner が lock の mtime(60 秒超)で残留を検出して強制取得し、`.tmp` は上書きする
  - `mv` 後・`rmdir` 前に落ちた場合: 確定名は正しい。lock 残留は同様に回収される
  - 同一 run_id での再起動: 自 slot 節があれば何もしないため安全。保存の後・公開の前に停止した runner(`exitcode.txt` も `aborted.txt` も無い。`started-at.txt` があるかどうかによらない)を同じ run_id / role で通常起動すると、保存の段は保存済みの節を読み戻さず `EXECUTION_TARGET_*` を書き換えないので、実装は解決の段がそのときのジョブマップから解決した実行先で動く。再起動の前にジョブマップを変更していると、保存済みの節と実際に動かした実行先が食い違いうる(CLI 契約 runner IF の idempotency)

## 設定契約

参照する設定は前 UC で解決済みの ExecutionTarget と環境変数 `RELAY_GATE_RECORD_CROSSCHECK_MODE` / `RAPID_CROSSCHECK_MODE` / `BLUE_IMPL` / `GREEN_IMPL`(facade が feature-flag.env から渡す。値が届かない・範囲外のときはコマンド契約の環境変数の検査で終了コード 2)のみ。設定ファイルを直接読まない。

## データモデル変更

RDB テーブルは触らない(`parallel_runs.execution_spec_uri` は facade が起動時に決めた URI を書き済み。本 UC は URI どおりの場所に保存する)。

### ファイル: `facade/<run_id>/execution-spec.json`(情報: 実行設定(execution-spec)。canonical C1)

run 単位キー:

| フィールド | 型 | 説明 | 書き手 | 変更種別 |
|--------|---|------|---|---------|
| schema_version | string | `"1"` | 最初の runner | 追加 |
| run_id | string | run_id(`{ローカル yyyymmddThhmmss}-{job_id}-{8 桁 hex}`。成果物ディレクトリ名・管理 DB と同じ値) | 最初の runner | 追加 |
| parent_run_id | string / null | リラン元。facade 起動では null(rerun がコピー時に書き換える) | 最初の runner | 追加 |
| job_id | string | JOB_ID | 最初の runner | 追加 |
| params | string[] | PARAM...(順序保持) | 最初の runner | 追加 |
| rapid_crosscheck_mode | string | foreground / background / off(環境変数 `RELAY_GATE_RECORD_CROSSCHECK_MODE`。無ければ `RAPID_CROSSCHECK_MODE`。`RAPID_CROSSCHECK_MODE` が無い・範囲外なら保存しない) | 最初の runner | 追加 |
| slots | object | role → SlotSpec。mode=off の slot は節を持たない | 各 runner | 追加 |

`slots.<role>`(SlotSpec):

| フィールド | 型 | 説明 | 変更種別 |
|--------|---|------|---------|
| mode | string | foreground / background | 追加 |
| host | string / null | 実行先ホスト。ローカル実行(ジョブマップに host / user 列が無い・空)なら null | 追加 |
| user | string / null | 実行ユーザー。ローカル実行なら null | 追加 |
| script | string | 実装スクリプトパス | 追加 |
| work_dir | string | 作業ディレクトリ | 追加 |
| fixed_params | string[] | 固定引数(fixed_params セルを解析した JSON 配列) | 追加 |
| hang_detect_limit_minutes | integer | この role のハング検知上限 | 追加 |
| credential_ref | string / null | 認証情報参照名(ジョブマップの任意列の値を加工せずに転記。形式の検査・除去はしない)。認証情報の値そのものは書かない | 追加 |
| map_version | string / null | マップ版(ジョブマップの任意列 map_version。列が無ければ null) | 追加 |
| impl_version | string | 実装版(feature flag の BLUE_IMPL / GREEN_IMPL。環境変数経由) | 追加 |
| finalized_at | string | 節の確定保存日時(UTC ISO 8601 秒精度、`Z` 付き。例 `2026-08-30T11:30:01Z`。execution-spec.json は Runner Result Contract のファイル成果物なので started-at.txt / aborted.txt と同じく中身は UTC のまま。表示・実行ログへ出すときはローカルへ変換する。`RELAY_GATE_NOW` 設定時はその値) | 追加 |

## ビジネスルール

- run 開始時に自 slot の節を一度だけ保存し、以後ジョブマップを変更しても上書きしない(条件: 実行設定の確定条件)
- 同じ run_id / role の通常起動の再起動では、保存済みの節は実装の起動に使わず変えもしない。実装はそのときのジョブマップから解決した実行先で動くため、再起動の前にジョブマップを変更していると保存済みの節と食い違いうる(条件: 実行設定の確定条件)
- 認証情報は参照名だけを保存する。credential_ref 列の値は加工せずに転記し、鍵ファイルの中身などを relay-gate が読んで書くことはない(条件: 認証情報の非保存)
- lock で排他し、一時ファイルへ書いてから確定名へリネームする(条件: 成果物公開判定)
- `--execution-spec` 指定の復元起動では保存しない(条件: リランの実行設定復元)

## ティア完了条件(BDD)

特に断りの無い場面は、facade.sh 経由の起動と同じく、環境変数 `RAPID_CROSSCHECK_MODE` と自 slot の `BLUE_IMPL` / `GREEN_IMPL` に正しい値が渡されている前提とする。

```gherkin
Feature: execution-spec.json を確定保存する - facade / slot runner ティア

  Scenario: save_slot_spec_once はファイルが無ければ run 単位キーと自 slot 節で新規作成する
    Given RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB001-3f9a1c2e/ が空である
    And RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB001 の行(hang_detect_limit_minutes=60)がある
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background -- 20260830` を環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=green-1.4.0 で保存フェーズまで実行する
    Then execution-spec.json が存在し、.tmp と .lock は存在しない
    And JSON の run_id は "20260830T113000-JOB001-3f9a1c2e"、parent_run_id は null、params は ["20260830"]、rapid_crosscheck_mode は "off" である
    And slots.green.mode は "background"、slots.green.hang_detect_limit_minutes は 60、slots.green.impl_version は "green-1.4.0" であり、slots.blue は無い

  Scenario: save_slot_spec_once はローカル実行と任意列なしを null で保存する
    Given RELAY_GATE_CONFIG_DIR/blue-job-map.csv のヘッダーが "job_id,work_dir,script,fixed_params,hang_detect_limit_minutes" で JOB001 の行がある
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` を環境変数 RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.9.1 で保存フェーズまで実行する
    Then slots.blue.host / user / credential_ref / map_version は JSON の null であり、slots.blue.impl_version は "blue-2.9.1" である

  Scenario: 保存フェーズは自 slot の *_IMPL が無ければ exitcode.txt=2 で終了する
    Given 正しいジョブマップがある
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を GREEN_IMPL 未設定で保存フェーズまで実行する
    Then 終了コード 2 で終了し、stderr.log に "error: option required option=GREEN_IMPL" が含まれ、execution-spec.json に slots.green は無い

  Scenario: save_slot_spec_once は既存ファイルに自 slot 節を追加し他 slot 節を変更しない
    Given execution-spec.json に slots.blue(host=host-blue-01)だけがある
    When green runner の保存フェーズを実行する
    Then slots.blue.host は host-blue-01 のままで、slots.green が追加されている
    And run_id / job_id / params は変わっていない

  Scenario: save_slot_spec_once は同 run 同 role で再起動しても節を増やさない
    Given execution-spec.json に slots.green(host=host-green-01)があり、green/ に exitcode.txt も aborted.txt もまだ無い
    And ジョブマップの host を host-green-02 に変更した
    When 同じ run_id で green runner の保存フェーズを実行する
    Then 終了コード 0 で、slots.green.host は host-green-01 のままで slots.green は 1 つだけである
    And 実行ログに "INFO execution-spec slot already exists run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出る

  Scenario: save_slot_spec_once は blue と green の同時保存で両節を揃える
    Given 空の run ディレクトリがある
    When blue runner と green runner の保存フェーズを同時に起動する
    Then 両方が終了コード 0 で終了し、execution-spec.json に slots.blue と slots.green が両方あり lock は残っていない

  Scenario: save_slot_spec_once は credential_ref に参照名だけを書く
    Given ジョブマップの credential_ref が ssh-key-green である
    When 保存フェーズを実行する
    Then slots.green.credential_ref は "ssh-key-green" であり、ファイル全体に "/home/" や "BEGIN" を含む文字列は無い

  Scenario: save_slot_spec_once は形式に合わない credential_ref も加工せずに転記する
    Given ジョブマップの credential_ref が /home/batch/.ssh/id_green である(ジョブマップの検証では warn して受理される値)
    And 実行環境に SSH 秘密鍵 /home/batch/.ssh/id_green が存在する
    When 保存フェーズを実行する
    Then slots.green.credential_ref は "/home/batch/.ssh/id_green" であり、鍵ファイルの内容はファイル全体のどこにも含まれない

  Scenario: 保存フェーズは --execution-spec 指定時に何も書かない
    Given execution-spec.json が 2026-08-30T11:30:01(TZ=UTC 前提)の更新日時で存在する
    When `<runner> --run-id 20260830T150000-JOB001-9b8c7d6e --job-id JOB001 --role green --mode background --execution-spec <path>` を保存フェーズまで実行する
    Then execution-spec.json の更新日時は変わらない

  Scenario: save_slot_spec_once は 60 秒より古い lock を強制取得する
    Given run ディレクトリに mtime が 120 秒前の execution-spec.lock がある
    When green runner の保存フェーズを実行する
    Then 終了コード 0 で保存が完了し、実行ログに "WARN stale execution-spec lock reclaimed run_id=<run_id> age_seconds=120" が出る

  Scenario: 保存フェーズは書き込み失敗で終了コード 6 と 3 ファイルを出す
    Given facade/<run_id>/ が読み取り専用である
    When 保存フェーズを実行する
    Then 終了コード 6 で終了し、実行ログに "ERROR execution-spec write failed" が出る

  Scenario Outline: 保存フェーズは RAPID_CROSSCHECK_MODE が届かないとき exitcode.txt=2 で終了し execution-spec.json を作らない
    Given RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB001-3f9a1c2e/ が空で、正しいジョブマップがある
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を GREEN_IMPL=green-1.4.0 と RAPID_CROSSCHECK_MODE <状態> で保存フェーズまで実行する(facade.sh を介さない起動)
    Then 終了コード 2 で終了し、green/ に stdout.log / stderr.log / exitcode.txt が揃い、exitcode.txt は "2" の 1 行である
    And stderr.log は "error: option required option=RAPID_CROSSCHECK_MODE" の 1 行で、"hint:" で始まる行は無い
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json は存在しない

    Examples:
      | 状態 |
      | 未設定 |
      | 空文字 |

  Scenario: 保存フェーズは RAPID_CROSSCHECK_MODE が範囲外なら exitcode.txt=2 で終了し既存のファイルを変えない
    Given execution-spec.json に slots.blue だけがある(rapid_crosscheck_mode=background)
    When green runner の保存フェーズを GREEN_IMPL=green-1.4.0 RAPID_CROSSCHECK_MODE=maybe で実行する(facade.sh を介さない起動)
    Then 終了コード 2 で終了し、exitcode.txt は "2" の 1 行である
    And stderr.log は "error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe" の 1 行で、"hint:" で始まる行は無い
    And execution-spec.json の内容は変わらず、slots.green は無い

  Scenario: 保存フェーズは自 slot の *_IMPL と RAPID_CROSSCHECK_MODE が両方欠けると *_IMPL の行だけを出す
    Given RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB001-3f9a1c2e/ が空で、正しいジョブマップがある
    When green runner の保存フェーズを GREEN_IMPL と RAPID_CROSSCHECK_MODE の両方が未設定で実行する
    Then 終了コード 2 で終了し、stderr.log は "error: option required option=GREEN_IMPL" の 1 行で、"RAPID_CROSSCHECK_MODE" を含む行は無い
    And exitcode.txt は "2" の 1 行で、facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json は存在しない

  Scenario: 保存フェーズは自 slot の節が既にある再起動でも RAPID_CROSSCHECK_MODE が範囲外なら終了コード 2 で終了する
    Given execution-spec.json に slots.green(host=host-green-01)があり、green/ に exitcode.txt も aborted.txt もまだ無い
    When 同じ run_id で green runner の保存フェーズを GREEN_IMPL=green-1.4.0 RAPID_CROSSCHECK_MODE=maybe で実行する
    Then 終了コード 2 で終了し、stderr.log は "error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe" の 1 行である
    And execution-spec.json の内容は変わらず、実行ログに "execution-spec slot already exists" は出ない

  Scenario: 自作の runner は解決と二重起動の判定の後に保存の入口を呼んで保存先を受け取る
    Given RELAY_GATE_CONFIG_DIR / RELAY_GATE_ARTIFACT_ROOT / RELAY_GATE_LOG_DIR と RAPID_CROSSCHECK_MODE=off GREEN_IMPL=green-1.4.0 を設定し、RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB001 の行(hang_detect_limit_minutes=60)がある
    And 自作の runner が EXIT の trap を設定してから lib/runner-resolve.sh を source し、`resolve_execution_target my-runner.sh 20260830T113000-JOB001-3f9a1c2e JOB001 green 20260830` と `runner_resolve_guard_existing_result 20260830T113000-JOB001-3f9a1c2e green` が戻り値 0 を返した
    When 続けて lib/runner-spec.sh を source し、`finalize_execution_spec my-runner.sh 20260830T113000-JOB001-3f9a1c2e JOB001 green background 20260830` を呼ぶ
    Then 戻り値は 0 で、RUNNER_SPEC_URI は <RELAY_GATE_ARTIFACT_ROOT>/facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json である
    And そのファイルの slots.green.mode は "background"、slots.green.hang_detect_limit_minutes は 60、params は ["20260830"] である(source しても EXECUTION_TARGET_* は消えていない)
    And source の前後で set のオプションと EXIT の trap は変わらず、source と関数の呼び出しでプロセスの stdout と stderr には何も出ていない

  Scenario: 保存の入口は保存しなかったとき RUNNER_SPEC_EXIT_CODE で終える値を知らせる
    Given 自作の runner が解決の入口と二重起動の判定を戻り値 0 で終え、GREEN_IMPL が未設定である
    When `finalize_execution_spec my-runner.sh 20260830T113000-JOB001-3f9a1c2e JOB001 green background` を呼ぶ
    Then 戻り値は 0 以外で、RUNNER_SPEC_EXIT_CODE は 2 である
    And green/exitcode.txt は "2" の 1 行で(関数が Runner Result を揃え済み)、execution-spec.json は存在しない

  Scenario: foreground の runner は実際の速報クロスチェックのモードを保存する
    Given 環境変数 RAPID_CROSSCHECK_MODE=off と RELAY_GATE_RECORD_CROSSCHECK_MODE=background が渡されている
    When foreground の runner が execution-spec.json を新しく作る
    Then rapid_crosscheck_mode は "background" である
```
