# ジョブマップで JOB_ID から実行先を解決する - facade / slot runner ティア仕様

## 変更概要

slot runner の presentation(runner IF の引数解析)、usecase(解決フロー)、domain(ExecutionTarget と引数連結の純粋関数)、repository(ジョブマップ CSV の読み込み)、gateway(未定義時の Runner Result 出力)を新規実装する。runner 実体は `$BLUE_RUNNER` / `$GREEN_RUNNER` として差し替え可能で、本 UC の解決ロジックは relay-gate が提供する共通ライブラリ(`lib/runner-*.sh`)に置く。relay-gate が提供する標準の slot runner(`runners/standard-runner.sh`。ローカル実行と SSH 実行を扱う)は、この共通ライブラリを `source` して解決する。利用者が自作する runner も、この共通ライブラリを `source` して約束された関数を呼べば同じ解決になる(CLI 契約 runner IF の `standard_runner`。実装固有事項は runner 実体、共通契約はライブラリ)。

### 共通ライブラリ `lib/runner-resolve.sh` の呼び方(自作の runner へ約束する入口)

正本は CLI 契約 runner IF の `standard_runner.runner_resolve_library`(後方互換を保つ対象。変えるときは仕様の変更が要る)。下表は読むための索引で、引数・戻り値の細部は契約の節だけに従う。

| 関数 | 役割 | 結果の受け取り方 |
|---|---|---|
| `runner_resolve_reject_invocation <script> <run_id> <role> <message>` | runner IF の引数の違反の報告(下の「必須オプション欠落」) | 戻り値は常に 0 以外。終了コードは `RUNNER_RESOLVE_EXIT_CODE` |
| `resolve_execution_target <script> <run_id> <job_id> <role> [PARAM...]` | 解決の入口(本 UC のバリデーション (2)〜(9) と失敗時の Runner Result) | 戻り値 0 で `EXECUTION_TARGET_*`(9 個)・配列 `ARGUMENT_LIST`・`RUNNER_RESOLVE_MAP_PATH`。値が無い host / user / credential_ref / map_version は空文字(execution-spec.json の null)。0 以外なら `RUNNER_RESOLVE_EXIT_CODE` で終える |
| `parse_csv_row <line>` | 補助。CSV 1 行の分解 | 配列 `CSV_CELLS`。戻り値 1 はクォート不正 |
| `build_argument_list <fixed_params の JSON 配列の文字列> [PARAM...]` | 補助。引数連結 | 配列 `ARGUMENT_LIST`。戻り値 1 は JSON 配列として不正(`ARGUMENT_LIST` は空) |
| `runner_resolve_guard_existing_result <run_id> <role>` | 二重起動の判定。解決に成功した runner が後続の段へ進む前に呼ぶ | 戻り値 0 は続けてよい。0 以外なら `RUNNER_RESOLVE_EXIT_CODE` で終える |

- 呼ぶ前に環境変数 `RELAY_GATE_CONFIG_DIR` / `RELAY_GATE_ARTIFACT_ROOT` / `RELAY_GATE_LOG_DIR` を設定しておく。`source` した側の `set` のオプションと `trap` を変えず、`source` しただけでは何も出力しない
- `runner-spec.sh`(execution-spec.json の保存)の呼び方は runner IF の `standard_runner.runner_spec_library`(UC「execution-spec.json を確定保存する」)。残りの共通ライブラリ 2 ファイル(`runner-result.sh` / `runner-notify.sh`)の呼び方は約束の対象外

## コマンド契約

### $BLUE_RUNNER / $GREEN_RUNNER(runner IF。解決フェーズ)

- **書式**: `<runner> --run-id <run_id> --job-id <JOB_ID> --role blue|green --mode foreground|background [--execution-spec <path>] -- [PARAM...]`
- **アクセス権**: 内部呼び出し(facade.sh / background-rerun.sh)。運用者は直接起動しない

#### 引数・オプション

| 名前 | 型 | 必須 | 既定値 | 説明 |
|------|---|------|-------|------|
| --run-id | string | Yes | なし | facade が発行した run_id。成果物ディレクトリ名 |
| --job-id | string | Yes | なし | JOB_ID。ジョブマップの検索キー |
| --role | enum(blue / green) | Yes | なし | 自 slot。ジョブマップの選択(role=blue は環境変数 `BLUE_JOB_MAP_CSV`、role=green は `GREEN_JOB_MAP_CSV` の場所。未設定・空なら `<role>-job-map.csv`)と成果物ディレクトリ区分 |
| --mode | enum(foreground / background) | Yes | なし | 解決には使わない(execution-spec の `slots.<role>.mode` と完了通知で使う) |
| --execution-spec | string(パス) | No | なし | 指定時はジョブマップを読まず、このファイルの `slots.<role>` から実行先を復元する(UC「実装スクリプトを実行して Runner Result を出力する」の復元起動) |
| -- PARAM... | string[] | No | 0 個 | 追加引数。`--` 以降をすべて PARAM として順序保持 |
| --help | boolean | No | false | 使い方と `runner-if-version=1` を stdout に出して終了コード 0(解決は行わない。契約 runner IF) |

- **stdin**: なし

#### ジョブマップ(読み取り専用)

- パス: 環境変数 `BLUE_JOB_MAP_CSV`(role=blue)/ `GREEN_JOB_MAP_CSV`(role=green)の値(facade.sh が feature-flag.env から決めた場所を渡す。runner は値をそのまま使い、feature-flag.env を読まない)。環境変数が未設定・空のときは既定の場所 `$RELAY_GATE_CONFIG_DIR/<role>-job-map.csv`。stderr.log と実行ログの `map=` / `path:` には、使ったパスを出す。場所の規則の正本は CLI 契約 `config_files.feature-flag.env.job_map_location`(本 tier に複写しない)
- 形式: CSV(カンマ区切り、1 行目ヘッダー、1 行 1 job_id、文字コード UTF-8、改行コード LF)。列はヘッダー名で対応付ける(順序は元資料の並び `job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes` を推奨。検証は名前で行う)
  - 入力の守備範囲(バイト・行・構造の異常は exitcode.txt=2、読み込みは 1 時点の内容だけで判定、補助コマンドの失敗は exitcode.txt=6)は CLI 契約 `config_input_rules` に従う(値は複写しない)。実現手段は縛らない(ファイルを 1 回だけ読み切れば一時ファイルは不要)
  - 1 行取り出しの性能: `grep` などで JOB_ID の候補行を絞ってから該当行だけを bash で解析してよい(CLI 契約 `conventions.runtime_prerequisites.external_commands`。NFR B.2.1.1 の目標に近づける手段。設定ファイルの読み込みの性能は目標値で、位置付けは CLI 契約 `config_input_rules.performance_target`)。bash の最低版は 5.0(同 `bash_minimum_version`)
  - 必須列 5: `job_id` / `work_dir` / `script` / `fixed_params` / `hang_detect_limit_minutes`
  - 任意列: `host` / `user`(両方あるか両方無い。両方無い、または両方の値が空 = ローカル実行。片方だけある / 片方だけ空は違反)、`credential_ref` / `map_version`(末尾の任意列。ヘッダーに無ければ無いものとして扱う。値が空も可)
  - `impl_version` 列は無い(実装版は feature flag の BLUE_IMPL / GREEN_IMPL が所有)。未知列は `warn: unknown column column=<name> path: ...`
  - セル: 二重引用符で囲める(囲まない場合はカンマ・二重引用符を含められない)。囲んだセル内の二重引用符は `""` と二重化。`fixed_params` は JSON 配列文字列を格納するセルで、必ず二重引用符で囲む(例 `"[""p1"",""p2 p3""]"`。空は `"[]"` または `[]`)。bash 単独(外部 CSV パーサ非依存)で 1 文字ずつ状態機械で解析できる範囲に限定し、ネスト・複数行セルは不可
  - 列定義・検証ルールの正本は UC「slot ごとのジョブマップを定義する」
- 読み方: ヘッダー列名で列位置を決める。行頭 `#` の行と空行は無視する。job_id 完全一致

## 出力契約

- **stdout / stderr**: runner はプロセスの stdout / stderr に出さない。すべて成果物ファイルと実行ログへ出す
- **実行ログの行形式**: `_cross-cutting/ux-ui/ui-design.md` のログ行形式 `{script} {run_id} {ローカル出力日時} {LEVEL} {message}` に従う。情報「実行ログ」の属性「出力日時」はこの ローカル時刻列に対応する
- **実行ログ**: `INFO job map resolved job_id=... slot=... host=... map_version=...`(解決成功。ローカル実行なら `host=-`、map_version 列が無ければ `map_version=-`)/ `WARN unknown column column=... path: ...`(未知列)/ `WARN duplicate job_id in job map job_id=... lines=<n1,n2,...>`(重複行は先頭採用。lines= は validate-config.sh の重複報告と同じ規則で、その job_id が現れた全行の物理行番号を初出行を含めて出現順に並べる)/ `ERROR job_id=... not found in job map slot=... map=...`(未定義。stderr.log と同文。exitcode.txt=2)/ `ERROR option required option=--job-id`
- **成果物(未定義・解決失敗時)**: `facade/<run_id>/<role>/stdout.log`(空)、`stderr.log`(`error:` 1 行)、`exitcode.txt`(`2`)。`started-at.txt` は書かない(実装を起動していないため。書くのは実装を起動する直前だけで、検証の受け持ちはこれが無いまま `exitcode.txt` ができたことで「本番が始まらなかった」と判断する。CLI 契約 shared_rules.verification_worker.order)。ハング検知は「exitcode.txt あり・非 0」だけで実行エラーと判定する
- **終了コード**:

| コード | 意味 | 条件 |
|-------|------|------|
| 0 | 解決成功 | 次フェーズ(execution-spec 保存)へ進む。runner プロセスとしての終了コードは最終的に実装の exitcode.txt と一致させる |
| 2 | 入力・設定検証エラー | runner IF の引数不足・列挙外、ジョブマップファイルなし・読めない(通常のファイルでないものを含む)、入力の守備範囲の違反(NUL バイト・UTF-8 として不正なバイト列・BOM・CR。契約 `config_input_rules`)、ヘッダーの必須列欠落・host / user の片方だけ・列名の重複、CSV クォート不正、job_id 未定義、fixed_params 不正、hang_detect_limit_minutes が非負整数でない、host / user の片方だけ空、script / work_dir が空。exitcode.txt にも `2` を書く。script / work_dir のパスの形式(絶対 / 相対 / Windows 形式)は違反にしない |
| 6 | 実行エラー | 成果物ディレクトリへの書き込み失敗(3 ファイルを揃えられない場合。実行ログに ERROR)、ジョブマップ読み込みの補助コマンドの失敗(契約 `config_input_rules.internal_failure`。stderr.log に `error: internal command failed commands=... path: ...`、exitcode.txt=6) |

エラーメッセージ(stderr.log に書く。stderr ではない)。`map=` / `path:` には使ったジョブマップのパスを出す(下の例は、環境変数が未設定で既定の場所 /etc/relay-gate/green-job-map.csv を使った場合。環境変数 `GREEN_JOB_MAP_CSV=/srv/relay-gate/maps/green-jobs.csv` を受け取った場合は `map=/srv/relay-gate/maps/green-jobs.csv`):

| 状況 | 文言 |
|---|---|
| job_id 未定義 | `error: job_id=JOB999 not found in job map slot=green map=/etc/relay-gate/green-job-map.csv` |
| マップなし(使ったパスに何も無い) | `error: job map not found slot=green map=/etc/relay-gate/green-job-map.csv` |
| マップが読めない(あるが通常のファイルでない(ディレクトリなど)・読み取り権限が無い) | `error: config file is not readable path: /etc/relay-gate/green-job-map.csv`(全コマンド共通の定型文。`slot=` は付かない。判定と文言の正本は契約 `config_files.feature-flag.env.job_map_location.presence_report`) |
| ヘッダー不一致(必須列欠落 / host・user の片方だけ) | `error: job map header mismatch missing=user path: /etc/relay-gate/green-job-map.csv` |
| CSV クォート不正 | `error: csv quote is invalid line=2 path: /etc/relay-gate/green-job-map.csv` |
| 固定引数不正 | `error: fixed_params is not a json array of strings line=3 job_id=JOB003 value=p1 p2` |
| 上限不正 | `error: hang_detect_limit_minutes is not a non-negative integer line=3 job_id=JOB003 value=abc` |
| host / user の片方だけ空 | `error: user is empty line=2 job_id=JOB004 value=`(host のみ空は `error: host is empty ...`) |
| script / work_dir が空 | `error: script is empty line=2 job_id=JOB004 value=`(形式は検査しない。`G:\scripts\xxx.bat` / `./beam-batches` も受理して実行先へそのまま渡す) |
| 形式から外れた入力(守備範囲) | `error: nul byte is not allowed line=2 path: ...` / `error: encoding is not utf-8 line=N path: ...` / `error: byte order mark is not allowed line=1 path: ...` / `error: carriage return is not allowed line=N path: ...` + `hint: use LF line endings`(契約 `config_input_rules` と同文。ファイル内の全件を行番号の昇順に、同じ行は NUL → UTF-8 → BOM → CR の順に 1 種類 1 行。hint は最後の CR の error 行の次に 1 回。契約 `config_input_rules.byte_checks`) |
| 必須オプション欠落 | `error: option required option=--job-id`(横断規約の定型文。run_id / role が不明なら成果物は書けないため実行ログにのみ残す) |

## UC ロジック

- **バリデーション**: (1) runner IF の必須オプション → (2) ジョブマップファイルの存在と読み取り(何も無ければ `job map not found`、あるが通常のファイルでない・読めなければ `config file is not readable`。契約 `job_map_location.presence_report`)→ (3) ヘッダー(必須列 5 の存在、host / user は両方あるか両方無い、未知列は warn)→ (4) CSV セルのクォート整合(1 文字ずつの状態機械)→ (5) job_id 行の存在 → (6) host / user の空は両方同時のみ → (7) `fixed_params` が JSON 配列 → (8) `hang_detect_limit_minutes` が `^[0-9]+$` → (9) script / work_dir が非空(パスの形式は検査しない。Windows 形式・相対パスも受理。利用者決定 2026-09-22: ジョブマップは Windows / Linux 両対応のフルパス / 相対パス指定を受け取れる必要がある)。(2) の直後にバイト点検(NUL / UTF-8 / BOM / CR。契約 `config_input_rules`)を行い、違反は validate-config.sh と同じ順・同じ件数で全件出して(契約 `config_input_rules.byte_checks`)、解析せず exitcode.txt=2。JSON 配列の判定・要素抽出は UC「slot ごとのジョブマップを定義する」tier-facade の「JSON 配列の判定」と同じ実装を共有し、bash 単独で行う(契約 `conventions.runtime_prerequisites.external_commands`。jq 非依存。ネストした配列・オブジェクトは非対応で検証エラー)
- **確認プロンプト**: なし
- **冪等性**: 読み取りのみ。同じ入力なら同じ ExecutionTarget を返す。未定義時の 3 ファイルは既存があれば上書きしない(既にこの run の成果物がある = 二重起動。実行ログに WARN)
- **エラーハンドリング**: 解決失敗は usecase が 1 回だけ実行ログに ERROR を出し、gateway で 3 ファイルを揃えてから終了コード 2 で終了する。3 ファイルの書き込み自体に失敗したら終了コード 6(exitcode.txt が無い状態。ハング検知が上限超過でハング疑いとして拾う)
- **クラッシュ耐性**: 解決フェーズは副作用を持たない(ファイル書き込みは失敗時のみ)。途中で落ちても成果物のファイルは残らない(facade が作った role のディレクトリだけが残る)。再実行はジョブスケジューラの正規ジョブ(新 run_id)

## 設定契約

slot ジョブマップの列定義・検証ルール(`validate-config.sh --job-map`)は UC「slot ごとのジョブマップを定義する」の tier-facade.md を正本とする。この UC は読み取り専用で従う(arch CM-001)。

## データモデル変更

RDB テーブルは触らない。

### ファイル(読み込み)

| ファイル | 列 / 型 | 説明 | 変更種別 |
|---|---|---|---|
| slot ジョブマップ(環境変数 `BLUE_JOB_MAP_CSV` / `GREEN_JOB_MAP_CSV` の場所。未設定・空なら `$RELAY_GATE_CONFIG_DIR/<role>-job-map.csv`) | CSV。必須列 5(job_id / work_dir / script / fixed_params / hang_detect_limit_minutes)+ 任意列 host / user / credential_ref / map_version | 解決元 | 追加(参照) |

### ファイル(失敗時の出力)

| ファイル | 型 | 説明 | 変更種別 |
|---|---|---|---|
| `facade/<run_id>/<role>/stdout.log` | 空 | 実装未実行 | 追加 |
| `facade/<run_id>/<role>/stderr.log` | text | `error:` 1 行 | 追加 |
| `facade/<run_id>/<role>/exitcode.txt` | 数値 1 行 | `2` | 追加 |

## ビジネスルール

- JOB_ID の行がジョブマップ(CSV。元資料の列名)に存在するときのみ実行先を解決できる。host / user が無い・空ならローカル実行。未定義なら非 0 の exitcode.txt と原因を含む stderr.log を出力する(条件: ジョブマップ解決条件)
- 固定引数(JSON 配列)の後ろに PARAM... を順序を変えずに連結する。引数の数と各引数内の空白・カンマを維持する。空は `[]`(条件: 引数連結規則)
- 実行先の正本は該当 slot のジョブマップだけ(条件: 設定所有区分)
- 解決失敗でも stdout.log / stderr.log / exitcode.txt を揃える(条件: Runner Result 完備条件)

## ティア完了条件(BDD)

```gherkin
Feature: ジョブマップで JOB_ID から実行先を解決する - facade / slot runner ティア

  Scenario: runner はヘッダー列名で列位置を決めて実行先を解決する
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version" である
    And CSV 行 'JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,"[""--mode"",""full""]",60,ssh-key-green,map-v3' がある
    And 環境変数 GREEN_JOB_MAP_CSV は未設定である(既定の場所を使う)
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background -- 20260830` を解決フェーズまで実行する
    Then 解決結果は host=host-green-01 user=batch script=/opt/app/bin/job001.sh work_dir=/var/app/work hang_detect_limit_minutes=60 credential_ref=ssh-key-green map_version=map-v3 である
    And 引数列は --mode / full / 20260830 の 3 個である

  Scenario: parse_csv_row は二重化された二重引用符を 1 文字に戻す
    Given CSV 行 'JOB001,,,/var/app/work,/opt/app/bin/job001.sh,"[""p1"",""p2 p3"",""a,b""]",60' がある
    When CSV 行分解関数 `parse_csv_row` にこの行を渡して呼ぶ(呼び方は契約 runner IF の standard_runner.runner_resolve_library)
    Then 戻り値は 0 で、配列 CSV_CELLS のセルは 7 個で、fixed_params セルは ["p1","p2 p3","a,b"] であり host と user のセルは空である

  Scenario: runner は host と user の列が無いジョブマップをローカル実行として解決する
    Given RELAY_GATE_CONFIG_DIR/blue-job-map.csv のヘッダーが "job_id,work_dir,script,fixed_params,hang_detect_limit_minutes" である
    And 行 "JOB001,/var/app/work,/opt/app/bin/job001.sh,[],0" がある
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` を解決フェーズまで実行する
    Then 解決結果は host=null user=null(ローカル実行)credential_ref=null map_version=null である
    And 実行ログに "job map resolved job_id=JOB001 slot=blue host=- map_version=-" が出る

  Scenario: runner は host 列だけがあるヘッダーを終了コード 2 で拒否する
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,work_dir,script,fixed_params,hang_detect_limit_minutes" である
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する
    Then 終了コード 2 で終了し、stderr.log は "error: job map header mismatch missing=user path: <RELAY_GATE_CONFIG_DIR>/green-job-map.csv" を含む

  Scenario: runner は impl_version 列を未知列として warn にとどめる
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,impl_version" である
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を解決フェーズまで実行する
    Then 解決は成功し、実行ログに "WARN unknown column column=impl_version path: <RELAY_GATE_CONFIG_DIR>/green-job-map.csv" が出る

  Scenario: build_argument_list は空白とカンマを含む要素を 1 引数として維持する
    Given fixed_params が ["p1","p2 p3","a,b"] で PARAM が x y である
    When 引数連結関数 `build_argument_list` に '["p1","p2 p3","a,b"]' と x y を渡して呼ぶ
    Then 配列 ARGUMENT_LIST は p1 / "p2 p3" / "a,b" / x / y の 5 個である

  Scenario: 自作の runner は共通ライブラリの解決の入口を呼んで標準の slot runner と同じ結果を受け取る
    Given RELAY_GATE_CONFIG_DIR / RELAY_GATE_ARTIFACT_ROOT / RELAY_GATE_LOG_DIR を設定し、RELAY_GATE_CONFIG_DIR/blue-job-map.csv のヘッダーが "job_id,work_dir,script,fixed_params,hang_detect_limit_minutes" で行 'JOB001,/var/app/work,/opt/app/bin/job001.sh,"[""--mode"",""full""]",0' がある
    And 自作の runner が EXIT の trap を設定してから lib/runner-resolve.sh を source する
    When `resolve_execution_target my-runner.sh 20260830T113000-JOB001-3f9a1c2e JOB001 blue 20260830` を呼ぶ
    Then 戻り値は 0 で、EXECUTION_TARGET_EXEC は local、EXECUTION_TARGET_HOST と EXECUTION_TARGET_USER と EXECUTION_TARGET_CREDENTIAL_REF と EXECUTION_TARGET_MAP_VERSION は空文字、EXECUTION_TARGET_SCRIPT は /opt/app/bin/job001.sh である
    And 配列 ARGUMENT_LIST は --mode / full / 20260830 の 3 個で、RUNNER_RESOLVE_MAP_PATH は <RELAY_GATE_CONFIG_DIR>/blue-job-map.csv である
    And source の前後で set のオプションと EXIT の trap は変わらず、source と関数の呼び出しでプロセスの stdout と stderr には何も出ていない

  Scenario: 引数の違反の報告は run_id が分からないとき成果物を書かず RUNNER_RESOLVE_EXIT_CODE を 2 にする
    When 自作の runner が `runner_resolve_reject_invocation my-runner.sh "" green "option required option=--run-id"` を呼ぶ
    Then 戻り値は 0 以外で、RUNNER_RESOLVE_EXIT_CODE は 2 である
    And 実行ログに "ERROR option required option=--run-id" が出て、RELAY_GATE_ARTIFACT_ROOT/facade/ 配下にファイルは作られない

  Scenario: 自作の runner は解決できなかったとき RUNNER_RESOLVE_EXIT_CODE の値で終える
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB999 の行が無い
    When 自作の runner が `resolve_execution_target my-runner.sh 20260830T113000-JOB999-a1b2c3d4 JOB999 green` を呼ぶ
    Then 戻り値は 2 で、RUNNER_RESOLVE_EXIT_CODE は 2 である
    And RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB999-a1b2c3d4/green/exitcode.txt は "2" の 1 行である(関数が Runner Result を揃え済み)

  Scenario: 解決の入口は既存の exitcode.txt が 0 の二重起動のとき RUNNER_RESOLVE_STATUS_NOT_RESOLVED を返す
    Given RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB999-a1b2c3d4/green/exitcode.txt が "0" の 1 行で公開済みで、RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB999 の行が無い
    When 自作の runner が `resolve_execution_target my-runner.sh 20260830T113000-JOB999-a1b2c3d4 JOB999 green` を呼ぶ
    Then 戻り値は RUNNER_RESOLVE_STATUS_NOT_RESOLVED(1)で、RUNNER_RESOLVE_EXIT_CODE は 0 である
    And exitcode.txt は "0" の 1 行のまま変わらない

  Scenario: 二重起動の判定は既存の exitcode.txt が 0 のとき 0 以外を返して終了コード 0 を知らせる
    Given RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB001-3f9a1c2e/green/exitcode.txt が "0" の 1 行で公開済みである
    When 自作の runner が `runner_resolve_guard_existing_result 20260830T113000-JOB001-3f9a1c2e green` を呼ぶ
    Then 戻り値は 0 以外で、RUNNER_RESOLVE_EXIT_CODE は 0 である
    And 成果物ディレクトリのファイルは変わらない

  Scenario: runner は job_id 未定義のとき 3 ファイルを揃え started-at.txt を書かずに終了コード 2 で終了する
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB999 の行が無い
    When `<runner> --run-id 20260830T113000-JOB999-a1b2c3d4 --job-id JOB999 --role green --mode background` を実行する
    Then 終了コード 2 で終了する
    And RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB999-a1b2c3d4/green/ に stdout.log stderr.log exitcode.txt が揃い、started-at.txt は無い
    And exitcode.txt は "2" の 1 行、stderr.log は "error: job_id=JOB999 not found in job map slot=green map=<RELAY_GATE_CONFIG_DIR>/green-job-map.csv" を含む
    And 同ディレクトリに .tmp サフィックスのファイルは残っていない

  Scenario: runner は --job-id 欠落を終了コード 2 で拒否する
    Given 正しいジョブマップがある
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --role green --mode background` を実行する
    Then 終了コード 2 で終了し、実行ログに "ERROR option required option=--job-id" が出る

  Scenario: runner は環境変数 GREEN_JOB_MAP_CSV に渡されたパスのジョブマップで解決し既定の場所のジョブマップを使わない
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" で、行 "JOB001,host-default-99,other,/var/default,/opt/default/job001.sh,[],60" がある
    And RELAY_GATE_CONFIG_DIR とは別のディレクトリ maps の green-jobs.csv のヘッダーが同じ 7 列で、行 "JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60" がある
    And 環境変数 GREEN_JOB_MAP_CSV=<maps>/green-jobs.csv が設定されている
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を解決フェーズまで実行する
    Then 解決結果は host=host-green-01 user=batch script=/opt/app/bin/job001.sh work_dir=/var/app/work である(host-default-99 ではない)
    And 実行ログに "job map resolved job_id=JOB001 slot=green host=host-green-01 map_version=-" が出る

  Scenario: runner は環境変数 GREEN_JOB_MAP_CSV の値が空のとき既定の場所のジョブマップで解決する
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" で、行 "JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60" がある
    And 環境変数 GREEN_JOB_MAP_CSV が空文字で設定されている
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を解決フェーズまで実行する
    Then 解決結果は host=host-green-01 user=batch script=/opt/app/bin/job001.sh work_dir=/var/app/work である

  Scenario: runner は job_id 未定義の error 行の map= に環境変数で渡されたパスを出す
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB999 の行がある
    And RELAY_GATE_CONFIG_DIR とは別のディレクトリ maps の green-jobs.csv に JOB999 の行が無い
    And 環境変数 GREEN_JOB_MAP_CSV=<maps>/green-jobs.csv が設定されている
    When `<runner> --run-id 20260830T113000-JOB999-a1b2c3d4 --job-id JOB999 --role green --mode background` を実行する
    Then 終了コード 2 で終了し、exitcode.txt は "2" の 1 行である
    And stderr.log は "error: job_id=JOB999 not found in job map slot=green map=<maps>/green-jobs.csv" を含む

  Scenario: runner はジョブマップが無いときの error 行の map= に環境変数で渡されたパスを出す
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB001 の行がある
    And RELAY_GATE_CONFIG_DIR とは別のディレクトリ maps に green-jobs.csv は存在しない
    And 環境変数 GREEN_JOB_MAP_CSV=<maps>/green-jobs.csv が設定されている
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する
    Then 終了コード 2 で終了し、exitcode.txt は "2" の 1 行である
    And stderr.log は "error: job map not found slot=green map=<maps>/green-jobs.csv" を含む

  Scenario: runner は使ったパスにあるがディレクトリのジョブマップを config file is not readable で報告する
    Given RELAY_GATE_CONFIG_DIR とは別のディレクトリ maps に green-jobs.csv という名前のディレクトリがある
    And 環境変数 GREEN_JOB_MAP_CSV=<maps>/green-jobs.csv が設定されている
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する
    Then 終了コード 2 で終了し、exitcode.txt は "2" の 1 行である
    And stderr.log は "error: config file is not readable path: <maps>/green-jobs.csv" を含み、"job map not found" を含まない(契約 job_map_location.presence_report)

  Scenario: 標準の slot runner はローカル実行の行と SSH 実行の行をそれぞれ解決する
    Given RELAY_GATE_CONFIG_DIR/blue-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" で、行 "JOB001,,,/var/app/work,/opt/app/bin/job001.sh,[],0"(host と user が両方空)がある
    And RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが同じ 7 列で、行 "JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60" がある
    And 環境変数 BLUE_JOB_MAP_CSV と GREEN_JOB_MAP_CSV は未設定である
    When 標準の slot runner を `<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` で解決フェーズまで実行する
    And 同じ実体を `<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` で解決フェーズまで実行する
    Then role=blue の解決結果は host=null user=null(ローカル実行)script=/opt/app/bin/job001.sh work_dir=/var/app/work である
    And role=green の解決結果は host=host-green-01 user=batch(SSH 実行)script=/opt/app/bin/job001.sh work_dir=/var/app/work である
    And 実行ログに "job map resolved job_id=JOB001 slot=blue host=- map_version=-" と "job map resolved job_id=JOB001 slot=green host=host-green-01 map_version=-" が出る
```
