# slot 実行モードを選択して runner を起動する - facade / slot runner ティア仕様

## 変更概要

`facade.sh` の入口(presentation)、slot 起動フロー(usecase)、起動可否・foreground 排他の判定表(domain)、feature flag / parallel_run の repository、runner プロセス起動と RDB クライアントの gateway を新規実装する。foreground 結果の中継は UC「foreground slot の結果をジョブスケジューラへ中継する」に委ねる。

## コマンド契約

### facade.sh

- **書式**: `facade.sh JOB_ID [PARAM...]`
- **アクセス権**: ジョブスケジューラの業務ジョブ定義から同期起動(OS ユーザーはジョブスケジューラの実行ユーザー)。運用者の直接起動も同じ契約

#### 引数・オプション

| 名前 | 型 | 必須 | 既定値 | 説明 |
|------|---|------|-------|------|
| JOB_ID | string | Yes | なし | 業務ジョブ識別子。英数字・`_`・`-` のみ(run_id の区切りと衝突させないため) |
| PARAM... | string[] | No | なし(0 個) | ジョブスケジューラから渡す追加引数。順序を変えずに runner へ `--` の後ろに渡す。オプション(`--help` / `--verbose`)は JOB_ID より前にのみ置ける。JOB_ID(最初の `--` 始まりでない引数)以降はすべて PARAM として runner へ渡す(`--` 始まりを含む)。JOB_ID より前の未知の `--` 始まりは `error: unknown option option=--foo` で終了コード 2(契約 `option_placement`) |
| --help | boolean | No | false | 使い方を stdout に出して終了コード 0 |
| --verbose | boolean | No | false | `info:` を実行ログに出す(中継経路のため stderr には出さない) |

- **stdin**: なし(読まない。foreground runner にも渡さない)

#### 読み込む設定(feature flag env)

キーは元の方針資料の 9 キーと、slot ジョブマップの場所を書く任意の 2 キー(`BLUE_JOB_MAP_CSV` / `GREEN_JOB_MAP_CSV`)。設定版(`CONFIG_VERSION`)は持たない。

| キー | 値 | 必須 | 検証 |
|---|---|---|---|
| BLUE_MODE / GREEN_MODE | foreground / background / off | Yes | 列挙外は `error: invalid value key=<KEY> value=...` で終了コード 2。foreground がちょうど 1 slot でなければ(両方 foreground / 両方 background または off)`error: foreground slot must be exactly one blue_mode=... green_mode=...` で終了コード 2 |
| RAPID_CROSSCHECK_MODE | foreground / background / off | Yes | 列挙外は終了コード 2。foreground と background は同じ挙動(判定は「off か off 以外か」) |
| BLUE_IMPL / GREEN_IMPL | 実装版(非空文字列) | mode≠off の slot で Yes | 欠落・空は `error: option required option=<KEY> path: ...` で終了コード 2(mode=off の slot は検証しない)。自 slot の runner に環境変数で渡す(execution-spec.json の `slots.<role>.impl_version` の出所) |
| BLUE_RUNNER / GREEN_RUNNER | runner 実体スクリプトのパス(絶対パスまたは相対パス) | mode≠off の slot で Yes | 相対パスの値は `$RELAY_GATE_CONFIG_DIR/feature-flag.env` のあるディレクトリを基準に解決する(プロセスの作業ディレクトリは基準にしない。CLI 契約 `config_files.feature-flag.env.runner_path_resolution`)。解決後のパスが実行可能ファイルでなければ `error: file not executable key=<KEY> path=<解決後のパス>` で終了コード 2(mode=off の slot は検証しない)。起動するのは解決後のパス |
| RAPID_CROSSCHECK_RUNNER | 速報クロスチェック runner 実体のパス(絶対パスまたは相対パス) | RAPID_CROSSCHECK_MODE≠off のとき Yes | 上と同じ解決と実行可能検証(環境変数で渡すのは解決後のパス)。slot runner が完了通知(blue-completed / green-completed)を送る先として環境変数で渡す |
| RAPID_CROSSCHECK_WORKER | 速報クロスチェック worker 実体のパス(絶対パスまたは相対パス) | RAPID_CROSSCHECK_MODE≠off のとき Yes | 上と同じ解決と実行可能検証。facade は起動に使わない(検証のみ) |
| BLUE_JOB_MAP_CSV / GREEN_JOB_MAP_CSV | slot ジョブマップの場所(絶対パスまたは相対パス) | No(任意) | 起動する slot ごとに、CLI 契約 `config_files.feature-flag.env.job_map_location` で場所を決め、自 slot の runner へ同じ名前の環境変数で渡す(キーが無い・値が空のときは既定の場所 `$RELAY_GATE_CONFIG_DIR/<slot>-job-map.csv` を渡す。相対パスの解決は runner のキーと同じ `runner_path_resolution`)。facade はジョブマップの存在を検査しない(不在は slot runner が Runner Result で返す)。mode=off の slot のキーは解決しない |

- 未知キー(9 キーと任意の 2 キーのどちらでもなく、`FINAL_` で始まらないキー)は `warn: unknown key key=<KEY> path: ...`(終了コードは変えない)。上記 9 キー以外に必須キーは無い(任意の 2 キーは、無くても値が空でも違反にも warn にもならない)
- キーごとの検査で違反が 2 つ以上あるときに出す error 行は、CLI 契約 `commands` の facade.sh の `config_violation_report` に従う(検証コマンドの error 行の順で最初に出る違反の 1 行と、続く hint だけ)
- 設定ファイルの所在: `$RELAY_GATE_CONFIG_DIR/feature-flag.env`(仮採用: _inference.md #5)。起動のたびに読み込み、キャッシュしない

#### 読み込む設定(速報クロスチェック設定 = 管理 DB 接続。RAPID_CROSSCHECK_MODE が off 以外のときのみ)

情報「速報クロスチェック設定」(`$RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env`。所有者: 基盤適用設計者(設定所有区分))。属性は管理 DB 接続参照名(RAPID_DB_CONN_REF)/ lease 期間(秒。RAPID_LEASE_SEC)/ worker の poll 間隔(秒。RAPID_POLL_INTERVAL_SEC)の 3 つで、facade が読むのは RAPID_DB_CONN_REF だけ(lease / poll は速報クロスチェック worker が読む。契約 `config_files.rapid-crosscheck.env.readers`)。

| キー | 所在 | 必須 | 検証 |
|---|---|---|---|
| RAPID_DB_CONN_REF(属性「管理 DB 接続参照名」) | `$RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env` | off 以外のとき Yes | ファイル不在は `error: config file not found path: <path>`、キー欠落は `error: option required option=RAPID_DB_CONN_REF path: <path>`。いずれも終了コード 2(runner を起動しない)。off では読まず、ファイルが存在しなくても slot 実行できる(契約 `config_files.rapid-crosscheck.env`) |

- 値は接続情報の参照名のみ(arch CTP-002)。認証情報の値(パスワード・接続文字列)は速報クロスチェック設定に置かない。facade は参照名から解決した接続情報を実行ログ・stderr に出さない

#### 起動する runner IF(呼び出し側の契約)

`<runner> --run-id <run_id> --job-id <JOB_ID> --role blue|green --mode foreground|background -- [PARAM...]`

- background は `&` で起動し PID を記録する。foreground も `&` で起動して PID を記録し、すべて起動後に foreground の PID だけを `wait` する
- runner に引き継ぐ環境変数: 既存 4 つ `RELAY_GATE_CONFIG_DIR` / `RELAY_GATE_ARTIFACT_ROOT` / `RELAY_GATE_LOG_DIR` / `RAPID_CROSSCHECK_MODE`(全 UC 共通)に加え、RAPID_CROSSCHECK_MODE が off 以外のとき `RAPID_CROSSCHECK_RUNNER`(完了通知の送信先実体。feature-flag.env の値を解決した後の絶対パス)、通常起動では自 slot の実装版 `BLUE_IMPL`(role=blue)/ `GREEN_IMPL`(role=green)と、自 slot のジョブマップの場所 `BLUE_JOB_MAP_CSV`(role=blue)/ `GREEN_JOB_MAP_CSV`(role=green。契約 `job_map_location` で決めた場所。feature-flag.env にキーが無い・値が空のときも既定の場所を渡す)。runner は feature-flag.env を読まない。RAPID_DB_CONN_REF は渡さず、runner が off 以外のとき `rapid-crosscheck.env`(情報「速報クロスチェック設定」)を自分で読む。復元起動(background-rerun の `--execution-spec`)では impl_version を spec から読むため BLUE_IMPL / GREEN_IMPL は渡さず、ジョブマップを読まないため BLUE_JOB_MAP_CSV / GREEN_JOB_MAP_CSV も渡さない
- runner の実体仕様は UC「slot runner の実体スクリプトを割り当てる」を参照

## 出力契約

- **stdout**: facade 自身は何も出さない。foreground の `stdout.log` の中継のみ(UC「foreground slot の結果をジョブスケジューラへ中継する」)
- **stderr**: foreground の `stderr.log` の中継。runner 起動前の検証・実行エラーと runner の起動失敗は `error: ... key=value` 1 行 + 任意の `hint:` 1 行。feature flag のキーごとの検査で違反が 2 つ以上あっても、出す error 行は最初の違反の 1 行だけ(契約 facade.sh `config_violation_report`。未知キーの warn 行は error 行より前に全件出す。入力の守備範囲の違反はこの規則の対象外で、検証コマンドと同じ順・同じ件数で全件出す)。foreground の終了後は、3 ファイルがそろっていれば stderr.log の内容のほかに何も出さない。そろわない(exitcode.txt が無い / 数値 1 行でない / stdout.log・stderr.log が読めない。終了コード 6)ときだけは例外で、中継をせず `error: foreground runner result incomplete run_id=... role=...` と、次の行に `artifact_dir: <path>` の 2 行を出す(UC「foreground slot の結果をジョブスケジューラへ中継する」)。foreground の起動後に起きたそのほかの失敗(管理 DB の UPDATE 失敗など)は実行ログだけに出す
- **終了コード**:

| コード | 意味 | 条件 |
|-------|------|------|
| foreground の exitcode.txt の値 | 中継 | foreground slot が終了し 3 ファイルが揃った(この UC の正常終了) |
| 2 | 入力・設定検証エラー | JOB_ID 欠落 / JOB_ID の文字種違反 / 未知のオプション / mode 列挙外 / foreground slot がちょうど 1 つでない(両方 foreground、または両方 background / off) / 必須キー(BLUE_IMPL / GREEN_IMPL / BLUE_RUNNER / GREEN_RUNNER / RAPID_CROSSCHECK_RUNNER / RAPID_CROSSCHECK_WORKER)の欠落・空 / 解決後の実体パスに実体なし・実行権限なし / RAPID_CROSSCHECK_MODE 列挙外 / `FINAL_` で始まるキー / feature flag ファイルなし(validate-config.sh --feature-flag と同じ検証関数。canonical C8。対応ジョブマップの所在は検査しない。違反が 2 つ以上あるときに出す error 行は契約 facade.sh `config_violation_report`)/ off 以外のとき rapid-crosscheck.env 不在・RAPID_DB_CONN_REF 欠落 |
| 6 | 実行エラー | runner 起動前の管理 DB 書き込み失敗(parallel_runs INSERT(STARTED)、rapid_runs INSERT、slot_executions INSERT)、runner プロセスの起動失敗(exec 不可)、成果物ディレクトリ作成失敗、run_id 発行失敗、foreground の Runner Result がそろわない(exitcode.txt が無い / 数値 1 行でない / stdout.log・stderr.log が読めない)。全 slot 起動後の parallel_runs STARTED→RUNNING UPDATE 失敗、slot_executions.pid UPDATE 失敗、中継後の COMPLETED UPDATE 失敗は終了コードに反映しない(実行ログ ERROR のみ。契約 facade.sh exit 6 / UC「foreground slot の結果をジョブスケジューラへ中継する」) |

エラーメッセージ(固定文言):

| 状況 | stderr |
|---|---|
| JOB_ID なし | `error: JOB_ID required` + `hint: usage: facade.sh JOB_ID [PARAM...]` |
| 両 slot foreground | `error: foreground slot must be exactly one blue_mode=foreground green_mode=foreground` |
| foreground なし | `error: foreground slot must be exactly one blue_mode=background green_mode=off` |
| mode 列挙外 | `error: invalid value key=BLUE_MODE value=parallel` + `hint: use foreground, background or off`(KEY が RAPID_CROSSCHECK_MODE / BLUE_MODE / GREEN_MODE のとき。契約 config_files.feature-flag.env.error_messages) |
| 必須キー欠落・空 | `error: option required option=GREEN_IMPL path: /etc/relay-gate/feature-flag.env` |
| 相対パスの runner 実体なし・実行不可(`GREEN_RUNNER=./green-runner.sh`、設定ファイルが /etc/relay-gate/feature-flag.env) | `error: file not executable key=GREEN_RUNNER path=/etc/relay-gate/./green-runner.sh` |
| runner 実体なし・実行不可 | `error: file not executable key=GREEN_RUNNER path=/opt/relay-gate/runners/green-runner.sh` |
| 違反が 2 つ以上(`BLUE_RUNNER=relative/blue-runner.sh` の実体なしと GREEN_IMPL の欠落。設定ファイルが /etc/relay-gate/feature-flag.env) | `error: file not executable key=BLUE_RUNNER path=/etc/relay-gate/relative/blue-runner.sh` の 1 行だけ(`error: option required option=GREEN_IMPL ...` は出さない。契約 facade.sh `config_violation_report`) |
| 未知キー(warn。終了コードは変えない。error 行があるときは error 行より前) | `warn: unknown key key=CONFIG_VERSION path: /etc/relay-gate/feature-flag.env` |
| 管理 DB 接続失敗(off 以外) | `error: management db connection failed run_id=... conn_ref=<RAPID_DB_CONN_REF>`(ui-design.md の定型文) |
| 管理 DB INSERT 失敗(off 以外、runner 起動前) | `error: management db insert failed table=parallel_runs|rapid_runs|slot_executions run_id=...`(定型文。UPDATE 失敗は runner 起動済みのため stderr に出さず実行ログ ERROR のみ) |
| foreground の Runner Result がそろわない(foreground の終了後。終了コード 6) | `error: foreground runner result incomplete run_id=... role=...` + 次の行に `artifact_dir: <path>`(UC「foreground slot の結果をジョブスケジューラへ中継する」) |
| 管理 DB 接続設定なし(off 以外) | `error: config file not found path: /etc/relay-gate/rapid-crosscheck.env` / `error: option required option=RAPID_DB_CONN_REF path: /etc/relay-gate/rapid-crosscheck.env` |

## UC ロジック

- **設定ファイルの読み込み(共通規約の参照)**: 読む設定ファイル(env / CSV)の入力の守備範囲は CLI 契約 `config_input_rules` に従う(形式(UTF-8 / LF)から外れた NUL バイト・不正な文字コード・BOM・CR と、env の invalid line・同じキーが 2 行以上ある設定(`error: duplicate key key=<KEY> lines=<n1,n2,...> path: ...`。どちらの行の値も使わない。報告の順は `config_input_rules.env_files`)は契約と同文の error 行で拒否して終了コード 2、読み込みは 1 時点の内容だけで判定、補助コマンドの失敗は終了コード 6。値は本 tier に複写しない。判定する BDD は UC「slot ごとのジョブマップを定義する」に置く)。stdout / stderr / 実行ログに出す任意入力の制御文字は `ui-design.md`「制御文字の表記」の可視表記にする。bash の最低版は 5.0(契約 `conventions.runtime_prerequisites`)
- **バリデーション**(presentation → domain。runner を 1 つも起動する前にすべて実施):
  1. 引数: JOB_ID 必須、`^[A-Za-z0-9_-]+$`
  2. feature flag: 検査する項目、ほかの検査との前後、違反が 2 つ以上あるときに出す error 行(最初の違反の 1 行と、続く hint だけ)、未知キーの warn 行の位置は、CLI 契約 `commands` の facade.sh の `config_violation_report` に従う(error 行どうしの順の正本は `config_files.feature-flag.env.error_order`。本 tier は検査の順を持たない)。実体パスの解決は `runner_path_resolution`(相対パスは設定ファイルのあるディレクトリが基準)。対応ジョブマップの所在は検査しない
  2'. 速報クロスチェック設定(RAPID_CROSSCHECK_MODE≠off のときだけ): rapid-crosscheck.env の存在 → RAPID_DB_CONN_REF の存在。off では読まない
  3. 検証 NG なら run_id を発行せず、成果物ディレクトリも作らない
- **確認プロンプト**: なし(非対話)
- **冪等性**: 起動のたびに新しい run_id を発行する。同じ JOB_ID を 2 回起動すると 2 つの run になる(重複防止はジョブスケジューラの責務)。parallel_runs.run_id は主キーであり衝突時は終了コード 6
- **起動順序**(usecase `launch_slots`):
  1. run_id 発行(`{ローカル yyyymmddThhmmss}-{job_id}-{8 桁 hex}`。RAPID_CROSSCHECK_MODE によらず常に facade 単独で発行)→ `facade/<run_id>/` と起動対象 role のディレクトリを作成
  2. off 以外のとき parallel_runs INSERT(STARTED)と rapid_runs INSERT(completion_status=PENDING)を **同一トランザクション** で実行する(canonical C3。facade が INSERT の主体。速報側は UPDATE のみ)
  3. background slot をすべて起動(blue → green の固定順。仮採用)。slot ごとに: off 以外のとき runner 起動「前」に slot_executions INSERT(status=RUNNING, pid=NULL)→ runner 起動(環境変数 RAPID_CROSSCHECK_MODE / RAPID_CROSSCHECK_RUNNER(off 以外)/ 自 slot の BLUE_IMPL または GREEN_IMPL / 自 slot の BLUE_JOB_MAP_CSV または GREEN_JOB_MAP_CSV を渡す)→ PID 取得 → off 以外のとき `UPDATE slot_executions SET pid=? WHERE run_id=? AND slot=?`
  4. foreground slot を起動(step 3 と同じ順序: off 以外のとき INSERT(pid=NULL)→ 起動 → pid UPDATE)
  5. off 以外のとき parallel_runs を条件付き UPDATE(STARTED → RUNNING)
  - INSERT を起動前に行う理由: 即時に終了する runner(ジョブマップ未定義・SSH 即失敗)の終端 UPDATE(`WHERE status='RUNNING'`)が facade の INSERT より先に走って 0 件になる競合を防ぐ(round-1 F-004)
  6. foreground の PID を `wait`。background の PID は wait しない(`disown`)
- **エラーハンドリング**: domain / repository / gateway のエラーは usecase で 1 回だけ実行ログに ERROR を出し presentation に返す(CLR-001)。step 2 で失敗したら runner を起動しない。step 3〜4 の途中で runner 起動に失敗したら、起動済みの background runner はそのまま実行を継続させ(停止しない)、終了コード 6 で終了する。実行ログに起動済み PID を残す。起動に失敗した slot の slot_executions 行(pid=NULL・RUNNING)は `UPDATE ... SET status='FAILED', completed_at=now WHERE run_id=? AND slot=? AND status='RUNNING'` でベストエフォートに閉じる(失敗しても終了コード 6 は変えない)。slot_executions の INSERT 失敗は終了コード 6(当該 slot を起動しない)。pid UPDATE 失敗と全 slot 起動後の parallel_runs STARTED→RUNNING UPDATE 失敗は runner 起動済みのため実行ログ ERROR のみ(終了コードは変えない。契約 facade.sh exit 6)
- **クラッシュ耐性**:
  - step 1〜2 の間に落ちた場合: parallel_runs に STARTED の行が残ることがある。hang-detector は STARTED の run を走査対象にせず、運用者が run-lineage で確認できる。再実行はジョブスケジューラの正規ジョブ(新 run_id)
  - step 3〜6 の間に facade が落ちた場合: runner プロセスは親を失っても継続する(`setsid` で起動。仮採用)。成果物は runner が完結させる。parallel_runs は RUNNING のまま残り、foreground の中継は行われない(ジョブスケジューラには facade の異常終了が伝わる)
  - 管理 DB は STARTED / RUNNING の 2 段更新のみで、ロールバック不要
- **実行ログ**(`$RELAY_GATE_LOG_DIR/facade.sh.log`。契約 facade.sh execution_log と同順): `INFO feature flag loaded blue_mode=... green_mode=... rapid_crosscheck_mode=... blue_impl=... green_impl=... operation_mode=parallel|green_only|next_gen_parallel|custom`(operation_mode は validate-config.sh と同じ導出関数で、値は英字コード(契約 config_files.feature-flag.env.derived)。UC「切り替えた運用モードで業務ジョブを実行する」が参照。`config_version=` は出さない)/ `INFO run started run_id=... job_id=...` / `INFO parallel_run status changed from=STARTED to=RUNNING run_id=...`(off 以外)/ `INFO slot started slot=green mode=background pid=12345` / `INFO waiting foreground slot=blue pid=12346` / `INFO foreground finished slot=blue exit_code=0` / `ERROR management db update failed table=slot_executions run_id=...`(pid UPDATE 失敗。終了コードは変えない)/ `ERROR management db update failed table=parallel_runs run_id=...`(全 slot 起動後の STARTED→RUNNING UPDATE 失敗。runner は起動済みのため終了コードは変えない。契約 facade.sh execution_log)
- **実行ログの行形式**: `_cross-cutting/ux-ui/ui-design.md` のログ行形式 `{script} {run_id} {ローカル出力日時} {LEVEL} {message}` に従う。情報「実行ログ」の属性「出力日時」はこの ローカル時刻列に対応する

## 設定契約

feature flag(env)の列定義と検証は UC「feature flag を設定する」の tier-facade.md を正本とする。この UC はその契約を読み取り専用で従う(arch CM-001 conformist)。

速報クロスチェック設定(rapid-crosscheck.env。情報「速報クロスチェック設定」)のキー定義は契約 `config_files.rapid-crosscheck.env` を正本とし、この UC は RAPID_DB_CONN_REF を読み取り専用で従う(RAPID_LEASE_SEC / RAPID_POLL_INTERVAL_SEC は UC「速報比較依頼を claim する」が定義)。

## データモデル変更

### parallel_runs(情報: 並行稼働実行。RAPID_CROSSCHECK_MODE が off 以外のみ。ジョブキュー兼管理 DB は relay-gate 内部のデータストア)

| カラム | 型 | 説明 | 変更種別 |
|--------|---|------|---------|
| run_id | string(PK) | `{ローカル yyyymmddThhmmss}-{job_id}-{hex8}`(成果物ディレクトリ名と同じ値) | 追加 |
| parent_run_id | string(null 可) | リラン元。facade 起動では NULL | 追加 |
| job_id | string | JOB_ID | 追加 |
| parameters | text | PARAM... の JSON 配列文字列 | 追加 |
| execution_spec_uri | string | `<ARTIFACT_ROOT>/facade/<run_id>/execution-spec.json` | 追加 |
| status | string | STARTED / RUNNING / COMPLETED / ABORTED | 追加 |
| requested_at | datetime | 発行日時(ローカル時刻) | 追加 |
| completed_at | datetime(null 可) | 中継完了日時 | 追加 |

### slot_executions(情報: slot 実行。off 以外のみ。INSERT 順序は仮採用: _inference.md #7。status は runner / abort-* の条件付き UPDATE(WHERE status='RUNNING')で一度だけ終端値を書く列。abort 後に exitcode.txt を公開した経路だけファイル正本(条件「slot 実行の状態導出規則」)の導出値と一致せず ABORTED のまま残る。正本: rdb-schema.yaml slot_executions.status)

| カラム | 型 | 説明 | 変更種別 |
|--------|---|------|---------|
| run_id | string(PK) | run_id | 追加 |
| slot | string(PK) | blue / green | 追加 |
| mode | string | foreground / background | 追加 |
| pid | integer(null 可) | runner の PID。起動前の INSERT では NULL、起動後に UPDATE で設定 | 追加 |
| artifact_dir | string | `facade/<run_id>/<slot>/` | 追加 |
| status | string | RUNNING / SUCCEEDED / FAILED / ABORTED | 追加 |
| exit_code | integer(null 可) | 終了時に exitcode.txt の値。起動時は NULL | 追加 |
| started_at | datetime | 起動日時 | 追加 |
| completed_at | datetime(null 可) | SUCCEEDED / FAILED / ABORTED へ遷移した日時(ローカル時刻) | 追加 |

### rapid_runs(情報: 速報実行。off 以外のみ。parallel_runs と同一トランザクションで facade が INSERT。canonical C3)

| カラム | 型 | 説明 | 変更種別 |
|--------|---|------|---------|
| run_id | string(PK) | run_id | 追加 |
| completion_status | string | PENDING で作成 | 追加 |
| blue_status / green_status | string(null 可) | 作成時 NULL | 追加 |

### ファイル

| ファイル | 説明 | 変更種別 |
|---|---|---|
| `facade/<run_id>/` | run ディレクトリ(facade が作成) | 追加 |
| `facade/<run_id>/<role>/` | role ディレクトリ(起動対象 role のみ。facade が作成) | 追加 |

## ビジネスルール

- blue と green の両方が foreground の構成は許可しない。入力検証で検出し、どの slot も起動しない(条件: foreground slot 排他)
- off の slot は起動しない(条件: slot 起動可否判定)
- background をすべて起動 → foreground 起動 → foreground の PID だけを待機(条件: slot 起動順序)
- RAPID_CROSSCHECK_MODE が foreground / background のときのみ parallel_run を作成し、off では管理 DB に接続も書き込みもしない(parallel_run も作らない)。run_id 自体はモードによらず facade 単独で発行する(成果物ディレクトリ名に必要)(条件: 速報クロスチェック有効判定)
- facade は確報クロスチェックを起動しない(条件: 確報クロスチェック非起動)
- facade は JOB_ID と PARAM... だけを受け取り、比較対象・実行先・起動方式を判断しない(条件: facade の責務限定 / 実装固有事項の runner への閉じ込め)

## ティア完了条件(BDD)

```gherkin
Feature: slot 実行モードを選択して runner を起動する - facade / slot runner ティア

  Scenario: facade_sh は background を先に起動し foreground だけを wait する
    Given RELAY_GATE_CONFIG_DIR/feature-flag.env に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=v1 GREEN_IMPL=v2 BLUE_RUNNER=<記録用スタブ runner> GREEN_RUNNER=<記録用スタブ runner> がある
    And スタブ runner は起動引数・環境変数・起動時刻をファイルに記録し、green は 30 秒 sleep、blue は exitcode.txt に 0 を書いて即終了する
    When `facade.sh JOB001 20260830 full` を実行する
    Then 終了コード 0 で終了し、green の起動記録が blue より先である
    And green の起動引数は "--run-id <run_id> --job-id JOB001 --role green --mode background -- 20260830 full" である
    And green の記録した環境変数に GREEN_IMPL=v2 と RAPID_CROSSCHECK_MODE=off があり RAPID_CROSSCHECK_RUNNER は無い
    And <run_id> は正規表現 ^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$ に一致する
    And facade の終了時に green のスタブはまだ実行中である

  Scenario: facade_sh は両 slot foreground を終了コード 2 で拒否する
    Given feature-flag.env に BLUE_MODE=foreground GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off がある
    When `facade.sh JOB001` を実行する
    Then 終了コード 2 で stderr に "error: foreground slot must be exactly one blue_mode=foreground green_mode=foreground" が出る
    And スタブ runner の起動記録は存在しない
    And RELAY_GATE_ARTIFACT_ROOT/facade/ 配下にディレクトリは作成されない

  Scenario: facade_sh は RAPID_CROSSCHECK_MODE=background で parallel_runs を STARTED から RUNNING へ更新する
    Given feature-flag.env に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=background BLUE_IMPL=v1 RAPID_CROSSCHECK_RUNNER=<実行可能なスタブ> RAPID_CROSSCHECK_WORKER=<実行可能なスタブ> がある
    And 管理 DB が起動している
    When `facade.sh JOB001` を実行する
    Then parallel_runs に run_id job_id=JOB001 parameters=[] の行が 1 件ある
    And parallel_runs.run_id は成果物ディレクトリ facade/<run_id>/ の名前と同じ値である
    And 実行ログに "parallel_run status changed from=STARTED to=RUNNING run_id=<run_id>" が出る
    And 実行ログの "feature flag loaded" 行に "blue_impl=v1" と "operation_mode=custom" が含まれ "config_version=" は含まれない
    And blue のスタブ runner が記録した環境変数に RAPID_CROSSCHECK_RUNNER=<実行可能なスタブ> がある

  Scenario: facade_sh は RAPID_CROSSCHECK_MODE=foreground を background と同じに扱う
    Given feature-flag.env に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=foreground があり管理 DB が起動している
    When `facade.sh JOB001` を実行する
    Then parallel_runs に run_id の行が 1 件あり rapid_runs に completion_status=PENDING の行が 1 件ある
    And 実行ログに "parallel_run status changed from=STARTED to=RUNNING run_id=<run_id>" が出る

  Scenario: facade_sh は runner 起動前に slot_executions を pid=NULL で INSERT し起動後に pid を更新する
    Given feature-flag.env に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background があり管理 DB が起動している
    And RDB クライアント CLI のパスに SQL を順序つきで記録して実 DB へ転送するラッパーを置く
    And green のスタブ runner は起動直後に exitcode.txt=2 を書いて終了し、自分の slot_executions 行を RUNNING → FAILED に更新する
    When `facade.sh JOB001` を実行する
    Then 記録された SQL は slot_executions の INSERT(slot=green, pid NULL)が green runner 起動より前で、pid の UPDATE がその後である
    And 最終的に slot_executions の slot=green の行は status=FAILED exit_code=2 で pid が設定されている(runner 側の終端 UPDATE が 0 件にならない)

  Scenario: facade_sh は RAPID_CROSSCHECK_MODE=background で rapid-crosscheck.env が無ければ終了コード 2 で終了する
    Given feature-flag.env に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=background BLUE_IMPL=v1 BLUE_RUNNER=<記録用スタブ runner> RAPID_CROSSCHECK_RUNNER=<実行可能なスタブ> RAPID_CROSSCHECK_WORKER=<実行可能なスタブ> がある(feature-flag.env のキーごとの検査を通る設定)
    And RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env が存在しない
    When `facade.sh JOB001` を実行する
    Then 終了コード 2 で stderr に "error: config file not found path: <RELAY_GATE_CONFIG_DIR>/rapid-crosscheck.env" が出る
    And どの runner も起動されない

  Scenario: facade_sh は速報クロスチェック設定の RAPID_DB_CONN_REF を参照名としてだけ使い認証情報の値を出さない(SPEC-005-06)
    Given feature-flag.env に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=background があり管理 DB が起動している
    And RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env に RAPID_DB_CONN_REF=mgmt-db RAPID_LEASE_SEC=600 RAPID_POLL_INTERVAL_SEC=30 だけがあり、パスワード・接続文字列の値は無い
    And RDB クライアント CLI のパスに引数と環境変数を記録して実 DB へ転送するラッパーを置く
    When `facade.sh JOB001` を実行する
    Then parallel_runs に run_id の行が 1 件ある
    And RDB クライアントラッパーの記録には参照名 mgmt-db があり、実行ログと stderr には参照名から解決した接続情報の値が無い

  Scenario: facade_sh は RAPID_CROSSCHECK_MODE=off で RDB クライアントを呼ばず rapid-crosscheck.env も読まない(SPEC-005-06)
    Given feature-flag.env に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off がある
    And RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env が存在しない
    And RDB クライアント CLI のパスに呼び出し記録用スタブを置く
    When `facade.sh JOB001` を実行する
    Then 終了コード 0 で終了し、RDB クライアントスタブの呼び出し記録は存在しない
    And blue と green のスタブ runner の起動記録がある

  Scenario: facade_sh は runner 実体が実行不可なら終了コード 2 で終了する
    Given feature-flag.env に BLUE_MODE=foreground BLUE_IMPL=v1 BLUE_RUNNER=<実行可能な runner> GREEN_MODE=background GREEN_IMPL=v2 GREEN_RUNNER=/opt/relay-gate/runners/missing.sh RAPID_CROSSCHECK_MODE=off がある
    When `facade.sh JOB001` を実行する
    Then 終了コード 2 で stderr に "error: file not executable key=GREEN_RUNNER path=/opt/relay-gate/runners/missing.sh" が出る
    And blue runner も起動されない

  Scenario: facade_sh は未知キーを warn にとどめ 9 キー以外を必須にしない
    Given feature-flag.env に 9 キーがすべて正しく定義され、加えて CONFIG_VERSION=2026-08-30 がある
    When `facade.sh JOB001` を実行する
    Then stderr に "warn: unknown key key=CONFIG_VERSION path: <RELAY_GATE_CONFIG_DIR>/feature-flag.env" が出るが終了コードは foreground の exitcode.txt の値である

  Scenario: facade_sh は JOB_ID 欠落を終了コード 2 で拒否する
    Given feature-flag.env が正しく定義されている
    When `facade.sh` を引数なしで実行する
    Then 終了コード 2 で stderr に "error: JOB_ID required" が出る

  Scenario: facade_sh は相対パスの runner を設定ファイルのあるディレクトリ基準で起動し速報 runner を解決後のパスで渡す
    Given RELAY_GATE_CONFIG_DIR/feature-flag.env に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=background BLUE_IMPL=v1 BLUE_RUNNER=./blue-runner.sh RAPID_CROSSCHECK_RUNNER=./rapid-crosscheck-runner.sh RAPID_CROSSCHECK_WORKER=./rapid-crosscheck-worker.sh がある
    And RELAY_GATE_CONFIG_DIR のディレクトリに、起動引数と環境変数を記録して exitcode.txt に 0 を書く実行可能なスタブ blue-runner.sh と、実行可能な rapid-crosscheck-runner.sh / rapid-crosscheck-worker.sh があり、管理 DB が起動している
    And RELAY_GATE_CONFIG_DIR は末尾に `/` の無い絶対パスで、そのディレクトリに RAPID_DB_CONN_REF を書いた rapid-crosscheck.env と、JOB001 の行を含む blue-job-map.csv がある
    And 作業ディレクトリにするディレクトリ work(RELAY_GATE_CONFIG_DIR とは別)に、起動されたら記録を残す別の実行可能な blue-runner.sh がある
    When work を作業ディレクトリにして `facade.sh JOB001` を実行する
    Then 終了コード 0 で、RELAY_GATE_CONFIG_DIR のスタブ blue-runner.sh が 1 回起動され、work の blue-runner.sh は起動されていない
    And スタブが記録した環境変数 RAPID_CROSSCHECK_RUNNER は "<RELAY_GATE_CONFIG_DIR>/./rapid-crosscheck-runner.sh" である(契約 config_files.feature-flag.env.runner_path_resolution)

  Scenario: facade_sh は相対パスの runner 実体が無ければ解決後のパスを報告して終了コード 2 で終了する
    Given RELAY_GATE_CONFIG_DIR/feature-flag.env に BLUE_MODE=foreground BLUE_IMPL=v1 BLUE_RUNNER=<実行可能な runner の絶対パス> GREEN_MODE=background GREEN_IMPL=v2 GREEN_RUNNER=./green-runner.sh RAPID_CROSSCHECK_MODE=off がある
    And RELAY_GATE_CONFIG_DIR は末尾に `/` の無い絶対パスで、そのディレクトリに green-runner.sh は無く、作業ディレクトリにするディレクトリ work に実行可能な green-runner.sh がある
    When work を作業ディレクトリにして `facade.sh JOB001` を実行する
    Then 終了コード 2 で stderr に "error: file not executable key=GREEN_RUNNER path=<RELAY_GATE_CONFIG_DIR>/./green-runner.sh" が出る
    And どの runner も起動されず、stderr に "path is not absolute" を含む行は出ない

  Scenario: facade_sh は設定の違反が 2 つあるとき検証コマンドの error 行の順で最初の違反の 1 行だけを出す
    Given RELAY_GATE_CONFIG_DIR/feature-flag.env に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.3.1 BLUE_RUNNER=relative/blue-runner.sh GREEN_RUNNER=<記録用スタブ runner> があり、GREEN_IMPL の行は無い
    And RELAY_GATE_CONFIG_DIR は末尾に `/` の無い絶対パスで、<RELAY_GATE_CONFIG_DIR>/relative/blue-runner.sh は無い
    When `facade.sh JOB001` を実行する
    Then 終了コード 2 で、stderr は "error: file not executable key=BLUE_RUNNER path=<RELAY_GATE_CONFIG_DIR>/relative/blue-runner.sh" の 1 行だけである
    And stderr に "option=GREEN_IMPL" を含む行は出ない
    And その 1 行は、同じファイルを `validate-config.sh --feature-flag <RELAY_GATE_CONFIG_DIR>/feature-flag.env` で検証したときの stderr の最初の error 行と同じである
    And スタブ runner の起動記録は存在せず、RELAY_GATE_ARTIFACT_ROOT/facade/ 配下にディレクトリは作成されない

  Scenario: facade_sh は最初の違反に hint が続くとき error 行と hint の 2 行だけを出す
    Given RELAY_GATE_CONFIG_DIR/feature-flag.env に BLUE_MODE=foreground GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=maybe だけがある
    When `facade.sh JOB001` を実行する
    Then 終了コード 2 で、stderr は 1 行目 "error: invalid value key=RAPID_CROSSCHECK_MODE value=maybe"、2 行目 "hint: use foreground, background or off" の 2 行だけである
    And stderr に "foreground slot must be exactly one" を含む行も "option required" を含む行も出ない
    And RELAY_GATE_ARTIFACT_ROOT/facade/ 配下にディレクトリは作成されない

  Scenario: facade_sh は未知キーの warn 行を最初の違反の error 行より前に出す
    Given RELAY_GATE_CONFIG_DIR/feature-flag.env に CONFIG_VERSION=2026-08-30 BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.3.1 BLUE_RUNNER=relative/blue-runner.sh GREEN_RUNNER=<記録用スタブ runner> があり、GREEN_IMPL の行は無い
    And RELAY_GATE_CONFIG_DIR は末尾に `/` の無い絶対パスで、<RELAY_GATE_CONFIG_DIR>/relative/blue-runner.sh は無い
    When `facade.sh JOB001` を実行する
    Then 終了コード 2 で、stderr は 1 行目 "warn: unknown key key=CONFIG_VERSION path: <RELAY_GATE_CONFIG_DIR>/feature-flag.env"、2 行目 "error: file not executable key=BLUE_RUNNER path=<RELAY_GATE_CONFIG_DIR>/relative/blue-runner.sh" の 2 行だけである
    And スタブ runner の起動記録は存在しない

  Scenario: facade_sh は相対パスの BLUE_JOB_MAP_CSV を設定ファイルのあるディレクトリ基準で解決して blue の runner へ渡しキーの無い green の runner へ既定の場所を渡す
    Given RELAY_GATE_CONFIG_DIR/feature-flag.env に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=v1 GREEN_IMPL=v2 BLUE_RUNNER=<記録用スタブ runner> GREEN_RUNNER=<記録用スタブ runner> BLUE_JOB_MAP_CSV=./maps/blue-jobs.csv があり、GREEN_JOB_MAP_CSV の行は無い
    And RELAY_GATE_CONFIG_DIR は末尾に `/` の無い絶対パスで、<RELAY_GATE_CONFIG_DIR>/maps/blue-jobs.csv も <RELAY_GATE_CONFIG_DIR>/green-job-map.csv も存在しない
    And スタブ runner は起動引数と環境変数をファイルに記録し、exitcode.txt に 0 を書いて終了する
    And facade.sh を起動するプロセスの環境に BLUE_JOB_MAP_CSV=/tmp/other-blue.csv と GREEN_JOB_MAP_CSV=/tmp/other-green.csv がある
    When RELAY_GATE_CONFIG_DIR とは別のディレクトリ work を作業ディレクトリにして `facade.sh JOB001` を実行する
    Then 終了コード 0 で終了し、blue のスタブの起動引数は "--run-id <run_id> --job-id JOB001 --role blue --mode foreground --" である
    And blue のスタブが記録した環境変数 BLUE_JOB_MAP_CSV は "<RELAY_GATE_CONFIG_DIR>/./maps/blue-jobs.csv" である(契約 config_files.feature-flag.env.job_map_location)
    And green のスタブが記録した環境変数 GREEN_JOB_MAP_CSV は "<RELAY_GATE_CONFIG_DIR>/green-job-map.csv" である
    And stderr に "job map not found" を含む行は出ない(facade はジョブマップの存在を検査しない)

  Scenario: facade_sh は値が空の GREEN_JOB_MAP_CSV の行がある設定で green の runner へ既定の場所を渡す
    Given RELAY_GATE_CONFIG_DIR/feature-flag.env に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=v1 GREEN_IMPL=v2 BLUE_RUNNER=<記録用スタブ runner> GREEN_RUNNER=<記録用スタブ runner> があり、加えて値が空の行 `GREEN_JOB_MAP_CSV=` がある
    And RELAY_GATE_CONFIG_DIR は末尾に `/` の無い絶対パスである
    And スタブ runner は起動引数と環境変数をファイルに記録し、exitcode.txt に 0 を書いて終了する
    When `facade.sh JOB001` を実行する
    Then 終了コード 0 で終了し、green のスタブが記録した環境変数 GREEN_JOB_MAP_CSV は "<RELAY_GATE_CONFIG_DIR>/green-job-map.csv" である(空の値ではない。契約 config_files.feature-flag.env.job_map_location)
    And stderr に "warn: unknown key key=GREEN_JOB_MAP_CSV" を含む行は出ない
```
