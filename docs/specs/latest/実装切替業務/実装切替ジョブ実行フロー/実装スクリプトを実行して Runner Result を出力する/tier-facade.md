# 実装スクリプトを実行して Runner Result を出力する - facade / slot runner ティア仕様

## 変更概要

slot runner の実行フェーズ: usecase(SSH またはローカル実行 → 3 ファイル公開 → 状態導出 → (off 以外) slot_executions 更新 → (off 以外かつリラン由来 run) parallel_runs COMPLETED)、domain(状態導出規則: exitcode.txt / aborted.txt → 状態)、repository(Runner Result の原子的公開、execution-spec 読み込み、slot_executions / parallel_runs 更新)、gateway(SSH アダプタ、ファイルシステムアダプタ、RDB アダプタ)を新規実装する。完了通知の送信(gateway `completed_notifier`)は UC「速報クロスチェック runner へ完了通知を送信する」で定義する。relay-gate が提供する標準の slot runner(`runners/standard-runner.sh`。blue と green の両方に同じ実体を割り当てる)は、この実行フェーズのローカル実行と SSH 実行の両方を扱う(CLI 契約 runner IF の `standard_runner`)。

## コマンド契約

### $BLUE_RUNNER / $GREEN_RUNNER(runner IF。実行フェーズ)

- **書式**: `<runner> --run-id <run_id> --job-id <JOB_ID> --role blue|green --mode foreground|background [--execution-spec <path>] -- [PARAM...]`
- **アクセス権**: 内部呼び出し(facade.sh / background-rerun.sh)。実行ユーザーは facade と同じ OS ユーザー。SSH 先の認証は SSH 鍵(CTP-002)

#### 引数・オプション(本フェーズで使う項目)

| 名前 | 型 | 必須 | 既定値 | 説明 |
|------|---|------|-------|------|
| --run-id / --role | string / enum | Yes | なし | 成果物ディレクトリ `facade/<run_id>/<role>/` |
| --mode | enum | Yes | なし | 実行方法は同じ。実行ログと slot_executions の `mode` に記録 |
| --execution-spec | string | No | なし | 指定時: ジョブマップを読まず、このファイルの `slots.<role>` の host / user / script / work_dir / fixed_params と run 単位の `params` で起動。未指定時: 前フェーズの解決結果 |
| -- PARAM... | string[] | No | 0 個 | 通常起動で使う。復元起動(`--execution-spec`)では spec の run 単位キー `params` を使い、`--` 以降に PARAM があれば受け付けない(exitcode.txt=2、stderr.log `error: params are not allowed with --execution-spec run_id=... role=...`。契約 `shared_rules.argument_concatenation.execution_spec`) |

- **stdin**: なし(SSH は `-n` で stdin を閉じる(契約 external_interfaces SSH の launch))
- **環境変数**(facade.sh / background-rerun.sh が feature-flag.env を読んで渡す。runner は feature-flag.env を読まない): 既存 4 つ `RELAY_GATE_CONFIG_DIR` / `RELAY_GATE_ARTIFACT_ROOT` / `RELAY_GATE_LOG_DIR` / `RAPID_CROSSCHECK_MODE`(foreground / background / off。全 UC 共通)に加え、RAPID_CROSSCHECK_MODE が off 以外のとき `RAPID_CROSSCHECK_RUNNER`(完了通知の送信先実体。未設定・実行不可は実装起動前の設定検証で exitcode.txt=2(stderr.log `error: option required option=RAPID_CROSSCHECK_RUNNER` / `error: file not executable key=RAPID_CROSSCHECK_RUNNER path=...`。契約 runner IF exit_codes 2)。起動時に起動できなかった場合だけ完了通知失敗 = 条件「完了通知失敗の扱い」(実行ログ WARN、exit_code=127))、通常起動では自 slot の `BLUE_IMPL` / `GREEN_IMPL`(保存フェーズで使用)と、自 slot のジョブマップの場所 `BLUE_JOB_MAP_CSV` / `GREEN_JOB_MAP_CSV`(解決フェーズで使用。復元起動ではジョブマップを読まないため渡されない)

#### 読み込む設定(管理 DB 接続。RAPID_CROSSCHECK_MODE が off 以外のときのみ)

| キー | 所在 | 必須 | 検証 |
|---|---|---|---|
| RAPID_DB_CONN_REF | `$RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env`(情報「速報クロスチェック設定」。値は参照名のみ) | off 以外のとき Yes | ファイル不在・キー欠落は実装を起動せず exitcode.txt=2、stderr.log に `error: config file not found path: <path>` または `error: option required option=RAPID_DB_CONN_REF path: <path>`(3 ファイルは揃える)。off では読まない(契約 `config_files.rapid-crosscheck.env`) |

## 出力契約

- **stdout / stderr(プロセス)**: 出さない。実装の出力は成果物ファイルへ
- **成果物**(`facade/<run_id>/<role>/`):

| ファイル | 出力タイミング | 内容 |
|---|---|---|
| started-at.txt | SSH なら記録の置き場を確かめる接続が済んだあと、実装を起動する直前(その接続の失敗では書かない) | UTC ISO 8601 秒精度 Z 付き 1 行(Runner Result Contract。中身だけは UTC のまま。実行ログ・管理 DB・stdout に載せるときはローカルへ変換する) |
| stdout.log | 実行終了後(mv) | 実装の標準出力そのまま |
| stderr.log | 実行終了後(mv) | 実装の標準エラーそのまま。起動前の SSH 失敗時は末尾に `error: ssh failed host=... user=... exit_code=6` |
| exitcode.txt | 最後(mv) | 数値 1 行(改行 1 つ)。runner の終了コードと一致 |
| aborted.txt | 停止を確かめたあと(mv) | 中止時のみ生成。runner か、runner がいないときは abort-blue / abort-green が書く(中止日時 1 行。UTC ISO 8601 秒精度 Z 付き)。状態導出規則で exitcode.txt が無いときの ABORTED 判定に使う。runner は、TERM / INT / 停止の印を受けて停止を確かめたときだけ書く |
| outcome.txt | relay-gate の都合で終わるとき(exitcode.txt より先に公開) | `result-unknown`/ `stop-unconfirmed` の 1 行 |
| impl-process.txt / impl-exitcode.txt | ローカル実行の実装の開始時と終了時 | 契約 `shared_rules.local_record`。実装を包むシェルが書く |

- **状態導出規則**(条件「slot 実行の状態導出規則」。runner・abort・background-rerun・hang-detector で共通): exitcode.txt があれば 0 = SUCCEEDED / 非 0 = FAILED。無く aborted.txt があれば ABORTED。どちらも無ければ RUNNING。両方あれば exitcode.txt を優先する(中止後に実装が終了した場合)。outcome.txt が result-unknown / stop-unconfirmed の実行は、exitcode.txt(6)より先に aborted.txt(あれば ABORTED)を見て、無ければ RUNNING とみなす
- **実行方式**: `slots.<role>.host` / `user` が非 null なら SSH(標準の slot runner の起動形は `ssh -n -o BatchMode=yes -o ConnectTimeout=30 -o ServerAliveInterval=15 -o ServerAliveCountMax=4 user@host '<契約 shared_rules.remote_record.launch_form>'`。オプションはここに書いたものだけ。契約 `standard_runner.ssh_launch`)。両方 null(ジョブマップに host / user 列が無い・空)ならローカル実行: runner のプロセスユーザーで `cd work_dir && script args...` を直接起動する(stdin は `/dev/null`。`setsid` で切り離し、番号と終了コードを契約 `shared_rules.local_record` に残すため、runner が消えても実装は動き続け、結果が残る)。stdout / stderr / 終了コードの扱いと 3 ファイルは SSH と同じ
- **SSH 先の記録**: 先に別の接続で記録を残せる接続先かを確かめ、残せるなら、実装をプロセスグループで起動して、番号・開始時刻・boot_id と終了コードを残す(契約 `shared_rules.remote_record`)。残せない接続先では記録なしで起動し、切れたら結果不明とする。実装の umask は直接起動したときと変えない。接続が切れたら(ssh が 255 で終わったら)、つなぎ直さずに結果不明とする。実装自身が 255 で終わったときも区別できないので同じ。接続先の記録は消さず、一覧と見回りが本当の終了コードを読む。切れた後の出力は戻らないため、stderr.log の末尾に `warn: output may be incomplete after ssh disconnect` を足す。実装の終了コードを受け取れたときは、exitcode.txt の公開後に接続先の記録を消す(消せなくても終了コードは変えない)
- **running.lock の扱い**: foreground の runner は、facade から引き継いだ running.lock のファイル記述子(環境変数 `RELAY_GATE_RUNNING_LOCK_FD`)を持ち続ける。手元で実装を動かすときは、実装を包むシェルにも引き継ぎ、実装本体には閉じて渡す。runner だけが消えても、実装が終わるまで running.lock は外れない(契約 `shared_rules.running_lock`)
- **重なり**: 同じ JOB_ID と引数の実行が動いているかは確かめない(契約 `shared_rules.overlap`)
- **記録なしの実行**: 環境変数 `RELAY_GATE_RECORD=off` を受け取ったら(facade が置き場に書けないと判断したとき)、成果物・execution-spec.json・実装の記録を作らず、実装の標準出力と標準エラーを自分の標準出力と標準エラーへそのまま流し、実装の終了コードで終わる。結果不明・停止未確認・中断のときだけ、状態行を標準エラーの最後に出す(契約 `shared_rules.unwritable_artifact_root`)
- **停止**: TERM / INT、または `stop-requested.txt` を受けたら、契約 `shared_rules.stop_processing` の順で止める(どちらも 6。中断は aborted.txt、停止未確認は outcome.txt に残す)
- **終了コード**: exitcode.txt の値をそのまま返す(実装の終了コード。実装を起動する前の SSH 接続失敗(記録の置き場を確かめる接続の失敗を含む)は 6。起動後に接続が切れたら結果不明の 6)。relay-gate の 4 分類は実装の終了コードには適用しない。例外: 3 ファイルを揃えられない書き込み失敗は、foreground なら公開できないまま実装の終了コードで終わり(契約 `shared_rules.unwritable_artifact_root`)、background では 6。実装起動前の設定検証エラー(復元起動の spec 欠落・PARAM 併用・二重起動 / off 以外で rapid-crosscheck.env 不在・RAPID_DB_CONN_REF 欠落 / off 以外で RAPID_CROSSCHECK_RUNNER 未設定・実行不可)は 2(契約 runner IF exit_codes 2)

## UC ロジック

- **バリデーション**: 復元起動時は `slots.<role>` の必須フィールド(mode / host / user / script / work_dir / fixed_params。host / user はキーが存在し値は null 可。片方だけ null は不正)と run 単位の `params` を検証し、欠落は exitcode.txt=2 と stderr.log `error: execution-spec invalid path=... role=green missing=host` で終了。復元起動で `--` 以降に PARAM が 1 つでもあれば exitcode.txt=2 と stderr.log `error: params are not allowed with --execution-spec run_id=... role=...` で終了する(実装は起動しない)。RAPID_CROSSCHECK_MODE が off 以外のとき環境変数 `RAPID_CROSSCHECK_RUNNER` が未設定・実行不可なら実装を起動せず exitcode.txt=2 と stderr.log `error: option required option=RAPID_CROSSCHECK_RUNNER` / `error: file not executable key=RAPID_CROSSCHECK_RUNNER path=...` で終了する(契約 runner IF exit_codes 2)
- **確認プロンプト**: なし
- **冪等性**: 同じ run_id / role の成果物が既に確定(exitcode.txt あり)していれば実装を再実行せず、実行ログに WARN を出して既存の exitcode.txt の値で終了する(二重起動の防止。仮採用)。exitcode.txt が無く aborted.txt がある(中止済み)場合も実装を再実行せず、実行ログに `WARN slot already aborted run_id=... role=...` を出して終了コード 6(リランは background-rerun.sh で新 run_id にて行う)。started-at.txt だけがある(実行中または前回クラッシュ)場合、通常起動では、実装の記録(手元の impl-process.txt か SSH 先の pid)が残っていれば実装を起動せず、手元の impl-exitcode.txt があればその値、無ければ結果不明とする(1 回の起動の中で実装を 2 回動かさないため)。記録が無ければ上書きして再実行する(仮採用)。再実行するとき実装はそのときのジョブマップから解決した実行先で動き、保存済みの execution-spec.json の自 slot の節は使わない(CLI 契約 runner IF の idempotency)。`--execution-spec` 指定の復元起動では二重起動とみなし exitcode.txt=2 と stderr.log `error: restored run already started run_id=... role=...` で終了する(契約 runner IF の idempotency / exit_codes 2)
- **エラーハンドリング**:
  - 起動前の SSH 接続失敗(6)/ 実装の非 0: FAILED。3 ファイルを揃え、終了コードをそのまま返す
  - 3 ファイルの書き込み失敗: 実行ログに ERROR。foreground は公開をあきらめ、実装の終了コードで終わる(facade が保存できた分の出力と終了コードを返し、見回りが run-vanished として知らせる)。background は終了コード 6 で、exitcode.txt が無い状態は hang-detector が上限超過でハング疑いとして拾う
  - slot_executions UPDATE 失敗(off 以外): 成果物は確定済みなので実行ログに ERROR を残し、完了通知は試みる。runner の終了コードは exitcode.txt の値を維持する(DB 失敗で業務結果を変えない)
  - slot_executions 終端 UPDATE の更新件数 0(off 以外。該当行が無い / 既に RUNNING でない。中止後に実装が終了し管理 DB が ABORTED の場合を含む): 実行ログに `WARN management db not updated run_id=... role=...`(契約 runner IF idempotency の文言。abort-blue / abort-green と同文。ERROR ではない)を残し、INSERT はしない(行の作成主体は facade / background-rerun。runner 起動前に INSERT するため通常は発生しない)。終了コード(exitcode.txt)は変えず、完了通知は試みる
  - リラン由来 run の parallel_runs COMPLETED UPDATE(off 以外。execution-spec.json の `parent_run_id` が非 null かつ自 slot が background): slot_executions 更新の後に `UPDATE parallel_runs SET status='COMPLETED', completed_at=now WHERE run_id=? AND status='RUNNING'`。失敗・0 件は実行ログに `ERROR management db update failed table=parallel_runs run_id=...` / `WARN management db not updated table=parallel_runs run_id=...` を残し、終了コードは変えない。通常起動(parent_run_id=null)では行わない(facade の中継 UC が担う)
  - 完了通知の送信失敗(off 以外): 条件「完了通知失敗の扱い」。実行ログに `WARN completion notice failed run_id=... role=... runner=<RAPID_CROSSCHECK_RUNNER> exit_code=...` を残し、Runner Result と終了コードは変えない(詳細は UC「速報クロスチェック runner へ完了通知を送信する」)
- **クラッシュ耐性**:
  - runner が実行中に落ちた場合: `.tmp` だけが残り exitcode.txt が無い。foreground は、facade が残っていれば手元の実装の終わりを待って公開する(契約 `shared_rules.result_settlement`。番人だけが残っていれば、番人は終了コードだけを返す)。どちらもいなければ見回りが「途中で消えた」として知らせ、background は経過時間で判定する。実装は手元でもリモートでも動き続け、記録(番号と終了コード)から結果を確かめられる
  - `mv` の順序: stdout.log → stderr.log → exitcode.txt。exitcode.txt の存在で「3 ファイル完備」を判定できる
  - foreground の runner が落ちた場合: facade の `wait` は runner の異常終了コードを得る。実装の終了を待ち、記録の終了コードを公開する。分からなければ結果不明の終了コード 6(UC「foreground slot の結果をジョブスケジューラへ中継する」)
- **実行ログ**: SSH 実行は `INFO ssh exec started run_id=... role=green host=host-green-01 user=batch work_dir=/var/app/work script=/opt/app/bin/job001.sh` / `INFO ssh exec finished run_id=... role=green exit_code=0`。ローカル実行は同形で `INFO local exec started run_id=... role=... work_dir=... script=...` / `INFO local exec finished run_id=... role=... exit_code=N`(契約 slot runner IF 節の形式)。続けて `runner result published run_id=... role=green exit_code=0 status=SUCCEEDED` / `INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=...`(リラン由来 run のみ)
- **実行ログの行形式**: `_cross-cutting/ux-ui/ui-design.md` のログ行形式 `{script} {run_id} {ローカル出力日時} {LEVEL} {message}` に従う。情報「実行ログ」の属性「出力日時」はこの ローカル時刻列に対応する

## 設定契約

- 標準の slot runner の SSH 実行: 起動形は契約 `standard_runner.ssh_launch`(external_interfaces「SSH(実装スクリプトの実行)」の launch)のとおり `ssh -n -o BatchMode=yes -o ConnectTimeout=30 -o ServerAliveInterval=15 -o ServerAliveCountMax=4 {user}@{host} ...` で、付けるオプションはこれだけ。同じ項目が SSH 設定にあっても、コマンド行の値が優先される。鍵・ポート・踏み台・known_hosts などの接続の設定は、runner のプロセスユーザーの SSH 設定(`~/.ssh/config`)に任せる
- 標準の slot runner での `credential_ref`: ssh の引数にも接続先の決定にも使わず、execution-spec.json の `slots.<role>.credential_ref` へ転記するだけ(参照名の記録)。接続先は常にその行の `{user}@{host}`(契約 `standard_runner.credential_ref_usage`)
- 標準の slot runner が扱うのはローカル実行と SSH 実行で、それ以外の起動方式・プロトコル(特殊な接続)は、利用者が自作する runner に閉じ込める(自作の runner の接続方法は runner の中に閉じる)
- relay-gate が契約として定めるのは runner IF と Runner Result Contract のみ。標準の slot runner と自作の runner は、どちらもこの契約を満たす

## データモデル変更

### slot_executions(RAPID_CROSSCHECK_MODE が off 以外のみ。条件「slot 実行の状態導出規則」の管理 DB 側の規則に従い、aborted.txt または exitcode.txt の公開時点の状態を条件付き UPDATE(WHERE status='RUNNING')で一度だけ書く列。abort 後に exitcode.txt を公開した経路だけファイル正本の導出値と一致せず ABORTED のまま残る。正本: rdb-schema.yaml slot_executions.status / 契約 shared_rules.exitcode_to_status.slot_execution)

| カラム | 型 | 説明 | 変更種別 |
|--------|---|------|---------|
| status | string | RUNNING → SUCCEEDED / FAILED(条件付き UPDATE。ファイル正本の状態導出規則と同じ値) | 追加 |
| completed_at | datetime | SUCCEEDED / FAILED / ABORTED へ遷移した日時(ローカル時刻。確定公開時に設定) | 追加 |
| exit_code | integer | exitcode.txt の値 | 追加 |

### parallel_runs(RAPID_CROSSCHECK_MODE が off 以外、かつ execution-spec.json の parent_run_id が非 null の background slot のみ)

| カラム | 型 | 説明 | 変更種別 |
|--------|---|------|---------|
| status | string | RUNNING → COMPLETED(条件付き UPDATE。background slot リラン由来 run の終端) | 追加 |
| completed_at | datetime | slot 終端日時(ローカル時刻) | 追加 |

### ファイル(出力)

上記「出力契約」の 4 ファイル。変更種別はすべて「追加」。

## ビジネスルール

- 実行終了時に stdout.log / stderr.log / exitcode.txt を揃える。exitcode.txt は数値 1 行で runner の終了コードと一致する。起動前の SSH 失敗・起動失敗でも 3 ファイルを出力する。0 → SUCCEEDED、非 0 → FAILED(条件: Runner Result 完備条件)
- slot 実行の状態はファイル正本から導出する。exitcode.txt が無く aborted.txt があれば ABORTED、どちらも無ければ RUNNING。結果不明・停止未確認は中止まで RUNNING(条件: slot 実行の状態導出規則)。管理 DB slot_executions.status は同条件の管理 DB 側の規則に従い aborted.txt または exitcode.txt の公開時点の状態を条件付き UPDATE(WHERE status='RUNNING')で一度だけ書き、abort 後に実装が走り切って exitcode.txt を公開した経路だけ導出値(exitcode.txt 優先)と一致せず ABORTED のまま残る(再同期しない。dispatcher の条件「中止済み run の比較依頼作成除外」の判定材料。SPEC-005-02 AC6 / AC9。正本: rdb-schema.yaml slot_executions.status)
- RAPID_CROSSCHECK_MODE が off 以外のときだけ管理 DB を更新し完了通知を送る。off では 3 ファイルだけで完結する(条件: 速報クロスチェック有効判定)
- background slot リラン由来 run は slot の終端時に runner が parallel_run を COMPLETED にする(状態: 並行稼働実行 RUNNING → COMPLETED)
- 一時ファイル → リネーム。確定名の存在で完了を判定(条件: 成果物公開判定)
- 引数は固定引数 + PARAM の順序を維持し、各引数の空白・カンマを保つ(条件: 引数連結規則)
- SSH・OS・プロトコルの差異は runner 実体に閉じ込める(条件: 実装固有事項の runner への閉じ込め)
- 復元起動は最新ジョブマップを再解決しない(条件: リランの実行設定復元)

## ティア完了条件(BDD)

```gherkin
Feature: 実装スクリプトを実行して Runner Result を出力する - facade / slot runner ティア

  Scenario: runner は SSH 経由で実装を実行し 3 ファイルを exitcode.txt を最後に公開する
    Given ローカルの sshd(または ssh をスタブする PATH)で host=localhost user=<現在ユーザー> script=<stdout に "done" を出し終了コード 0 のスクリプト> が実行できる
    And 環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する
    Then 終了コード 0 で終了し、green/ に started-at.txt stdout.log stderr.log exitcode.txt が揃う
    And stdout.log は "done"、exitcode.txt は "0" の 1 行、.tmp ファイルは残っていない
    And 実行ログの "ssh exec finished run_id=20260830T113000-JOB001-3f9a1c2e role=green exit_code=0" は "runner result published" より前に出る

  Scenario: runner は起動後に SSH が切れたらつなぎ直さずに結果不明にする
    Given PATH 上の ssh を、prepare_form には "relay-gate-record=yes" を出し、実装の起動では "part" を出して 255 で終わるスタブに置き換えている
    When runner が foreground で実装を起動する
    Then 終了コード 6 で終了し、outcome.txt は "result-unknown" の 1 行、stdout.log は "part" で、ssh の起動は prepare_form と実装の起動の 2 回だけである

  Scenario: runner は SSH 接続失敗で exitcode.txt=6 と原因入り stderr.log を出す
    Given host=127.0.0.1 user=<user> を解決するジョブマップがあり、その接続先への SSH 接続は失敗する(ssh が 255 で終わる)
    And 環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している
    When `<runner> ... --role green --mode background` を実行する
    Then 終了コード 6 で終了し、exitcode.txt は "6"、stderr.log は "error: ssh failed host=127.0.0.1 user=<user> exit_code=6" を含む

  Scenario: runner は空白を含む引数を 1 引数として SSH コマンドに渡す
    Given fixed_params=["p2 p3"] で PARAM が a である
    And 実装スクリプトは "$#" と "$1" を stdout に出す
    When runner を実行する
    Then stdout.log に "2" と "p2 p3" が含まれる

  Scenario: runner は --execution-spec 指定時にジョブマップを読まない
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv が存在しない
    And facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json の slots.green が host=localhost script=<スクリプト> を持ち run 単位の params が ["x"] である
    When `<runner> --run-id 20260830T150000-JOB001-9b8c7d6e --job-id JOB001 --role green --mode background --execution-spec <そのパス>` を実行する
    Then 終了コード 0 で終了し、実行ログに "job map" を含む行は無い

  Scenario: runner は --execution-spec 指定時に PARAM の併用を終了コード 2 で拒否する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に slots.green と params=["20260830"] がある
    When `$GREEN_RUNNER --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background --execution-spec facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json -- 20260831` を実行する
    Then exitcode.txt は 2 で、stderr.log に "error: params are not allowed with --execution-spec run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出る
    And SSH コマンドは実行されない

  Scenario: runner は RAPID_CROSSCHECK_MODE=background で slot_executions を RUNNING から SUCCEEDED に更新する
    Given 管理 DB の slot_executions に run_id slot=green status=RUNNING の行がある
    And 環境変数 RAPID_CROSSCHECK_MODE=background で runner を起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)
    When 実装が終了コード 0 で終了する
    Then slot_executions の該当行は status=SUCCEEDED exit_code=0 で completed_at が設定されている

  Scenario: runner は slot_executions の更新件数が 0 でも exitcode.txt の値で終了する
    Given 管理 DB の slot_executions に run_id slot=green の行が無い
    And 環境変数 RAPID_CROSSCHECK_MODE=background で runner を起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)
    When 実装が終了コード 0 で終了する
    Then 終了コード 0 で終了し、実行ログに "WARN management db not updated run_id=<run_id> role=green" が出る
    And slot_executions に行は作成されない

  Scenario: runner は RAPID_CROSSCHECK_MODE=background で rapid-crosscheck.env が無ければ exitcode.txt=2 で終了する
    Given RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env が存在しない
    And 環境変数 RAPID_CROSSCHECK_MODE=background で runner を起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する
    Then 終了コード 2 で終了し、exitcode.txt は "2"、stderr.log に "error: config file not found path: <RELAY_GATE_CONFIG_DIR>/rapid-crosscheck.env" が出る
    And SSH コマンドは実行されない

  Scenario: runner は RAPID_CROSSCHECK_MODE=off で RDB クライアントを呼ばない
    Given RDB クライアント CLI を呼び出し記録用スタブに置き換えている
    And 環境変数 RAPID_CROSSCHECK_MODE=off で runner を起動する(RAPID_CROSSCHECK_RUNNER は未設定)
    When 実装が終了する
    Then RDB スタブの呼び出し記録は無く、3 ファイルは揃っており、完了通知は送られない

  Scenario: runner は host / user が null の slot を SSH せずローカル実行する
    Given execution-spec.json の slots.blue が host=null user=null work_dir=<一時ディレクトリ> script=<pwd と id -un を stdout に出すスクリプト> である
    And PATH 上の ssh を呼び出し記録用スタブに置き換えている
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` を実行する
    Then 終了コード 0 で終了し、ssh スタブの呼び出し記録は無い
    And stdout.log に <一時ディレクトリ> と runner のプロセスユーザー名が含まれ、実行ログに "INFO local exec started run_id=20260830T113000-JOB001-3f9a1c2e role=blue work_dir=<一時ディレクトリ> script=<スクリプト>" と "INFO local exec finished run_id=20260830T113000-JOB001-3f9a1c2e role=blue exit_code=0" が出る

  Scenario: judge_slot_status は結果不明と停止未確認を中止まで RUNNING とする
    Given foreground の outcome.txt=result-unknown と exitcode.txt=6 に、(追加なし) / (aborted.txt) を組み合わせ、background の outcome.txt=stop-unconfirmed と exitcode.txt=6 も用意する
    When 状態導出関数をそれぞれに呼ぶ
    Then 結果は順に RUNNING / ABORTED / RUNNING である

  Scenario: judge_slot_status はファイル正本から状態を導出する
    Given 成果物ディレクトリの組合せ (exitcode.txt=0) / (exitcode.txt=4) / (aborted.txt のみ) / (どちらも無し) / (exitcode.txt=0 と aborted.txt の両方) を用意する
    When 状態導出関数をそれぞれに呼ぶ
    Then 結果は順に SUCCEEDED / FAILED / ABORTED / RUNNING / SUCCEEDED である

  Scenario: runner はリラン由来 run の background slot 終端で parallel_runs を COMPLETED にする
    Given 管理 DB の parallel_runs に run_id=20260830T150000-JOB001-9b8c7d6e parent_run_id=20260830T113000-JOB001-3f9a1c2e status=RUNNING の行と slot_executions の slot=green status=RUNNING の行がある
    And facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json の parent_run_id が非 null で slots.green.mode が background である
    And 環境変数 RAPID_CROSSCHECK_MODE=background で runner を --execution-spec 付きで起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)
    When 実装が終了コード 0 で終了する
    Then slot_executions の該当行は status=SUCCEEDED、parallel_runs の該当行は status=COMPLETED で completed_at が設定されている
    And 実行ログに "parallel_run status changed from=RUNNING to=COMPLETED run_id=20260830T150000-JOB001-9b8c7d6e" が出る

  Scenario: runner は通常起動(parent_run_id=null)では parallel_runs を更新しない
    Given 管理 DB の parallel_runs に run_id parent_run_id=NULL status=RUNNING の行がある
    And 環境変数 RAPID_CROSSCHECK_MODE=background で runner を --mode background で起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)
    When 実装が終了コード 0 で終了する
    Then parallel_runs の該当行は status=RUNNING のままである(COMPLETED は facade の中継 UC が行う)

  Scenario: 標準の slot runner はローカル実行の行を SSH せず実行し 3 ファイルを揃え execution-spec.json の host と user を null にする
    Given RELAY_GATE_CONFIG_DIR/blue-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" で、JOB001 の行は host と user が両方空、work_dir=<一時ディレクトリ> script=<pwd と hostname の結果を stdout に出し終了コード 0 のスクリプト> fixed_params=[] である
    And PATH 上の ssh を呼び出し記録用スタブに置き換え、環境変数 RAPID_CROSSCHECK_MODE=off BLUE_IMPL=v1 を設定している
    When `<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` を実行する
    Then 終了コード 0 で終了し、ssh スタブの呼び出し記録は無い
    And blue/ に started-at.txt stdout.log stderr.log exitcode.txt が揃い、exitcode.txt は "0" の 1 行である
    And stdout.log に <一時ディレクトリ> と、runner を実行したホストのホスト名が含まれる
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.blue.host と slots.blue.user は null である

  Scenario: 標準の slot runner は SSH 実行の行をその host と user で SSH 実行し 3 ファイルを揃える
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" で、行 "JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60" がある
    And PATH 上の ssh を、起動引数を記録し、記録の置き場を確かめる接続(契約 prepare_form)には "relay-gate-record=yes"、実装の起動には "done" を stdout に出して終了コード 0 で終わるスタブに置き換え、環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している
    When 同じ実体を `<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` で実行する
    Then 終了コード 0 で終了し、実装の起動の ssh は 1 回だけで、その前に prepare_form の ssh が 1 回あり、どちらも記録した起動引数は先頭から順に "-n"、"-o"、"BatchMode=yes"、"-o"、"ConnectTimeout=30"、"-o"、"ServerAliveInterval=15"、"-o"、"ServerAliveCountMax=4"、"batch@host-green-01" で、実装の起動の ssh の次の引数に "/var/app/work" と "/opt/app/bin/job001.sh" が含まれる(ほかにオプションは無い。記録の片づけの ssh は数えない)
    And green/ に started-at.txt stdout.log stderr.log exitcode.txt が揃い、stdout.log は "done"、exitcode.txt は "0" の 1 行である
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.host は "host-green-01"、slots.green.user は "batch" である

  Scenario: 標準の slot runner は credential_ref を ssh の引数に使わず execution-spec.json へ転記する
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref" で、行 "JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60,prod-key" がある
    And PATH 上の ssh を、起動引数を記録し、prepare_form には "relay-gate-record=yes" を出して、どれも終了コード 0 で終わるスタブに置き換え、環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している
    When `<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する
    Then 終了コード 0 で終了し、実装の起動の ssh は 1 回だけで、記録したすべての ssh の接続先は "batch@host-green-01" である
    And 記録した起動引数のどれにも "prod-key" は含まれず、"-i" の引数も無い
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.credential_ref は "prod-key" である

  Scenario: runner が強制終了されても実装の番号と終了コードが残る
    Given ローカル実行の実装が実行中で、impl-process.txt に番号と開始時刻がある
    When runner へ KILL を送る
    Then 実装は動き続け、終わると impl-exitcode.txt に実装の終了コードが残る

  Scenario: runner だけが消えても、実装が終わるまで running.lock は外れない
    Given foreground のローカル実行の実装が実行中で、runner は running.lock のファイル記述子を引き継いでいる
    When runner へ KILL を送る
    Then 実装が終わるまで別のプロセスは running.lock を取れず、実装が終わると取れる

  Scenario: 実装は running.lock を引き継がない
    Given 実装が、終了後も残る子プロセスを 1 つ起動する
    When runner が終わる
    Then 子プロセスが残っていても、running.lock を別のプロセスが取れる

  Scenario: runner は成果物を公開できなくても実装の終了コードで終わる
    Given foreground の実装の実行中に、成果物の置き場が書き込みできなくなる
    When 実装が標準出力に "done" を書いて終了コード 4 で終わる
    Then runner は終了コード 4 で終わり、確定名の exitcode.txt は無く、ほかの場所に出力のファイルを作らない

  Scenario: runner は記録なしの実行で出力をそのまま流す
    Given 環境変数 RELAY_GATE_RECORD=off があり、実装は標準出力に "done"、標準エラーに "e1" を書いて終了コード 4 で終わる
    When runner を --mode foreground で起動する
    Then runner の標準出力は "done"、標準エラーは "e1"、終了コードは 4 で、facade/ の下に何も作られない

  Scenario Outline: 実装の動く環境は直接起動したときと変わらない
    Given <実行方式> の実装が、自分の umask を標準出力へ書き、作業ディレクトリに made.txt を作る
    When runner が foreground で実装を起動する
    Then stdout.log の umask と made.txt の権限は、`cd work_dir && script` を同じ方法で直接実行したときと同じである
    Examples:
      | 実行方式 |
      | SSH 実行 |
      | ローカル実行 |

  Scenario: TERM を受けてから時間をかけて終わる実装の停止を待つ
    Given 実装は TERM を受けると 5 秒かけて片付けて終わり、STOP_TIMEOUT_SEC は 30 である
    When runner が停止の要求を受ける
    Then 実装のプロセスグループに 1 つも残らなくなるまで aborted.txt は無く、5 秒後に aborted.txt が公開され、KILL は送られない

  Scenario: 実行中に接続先が再起動したら結果不明とする
    Given SSH 先で実装が実行中である
    When 接続先が再起動し、ssh が 255 で終わる
    Then runner はつなぎ直さずに outcome.txt=result-unknown と exitcode.txt=6 を公開する

  Scenario: 記録を残せない接続先でも実装を 2 回起動しない
    Given 接続先に setsid が無く、実装は 127 で終わる
    When runner が foreground で実装を起動する
    Then 実装は記録なしの形で 1 回だけ起動され、exitcode.txt は 127 である
    When 同じ接続先で実行中に ssh が 255 で終わる
    Then exitcode.txt は 6 で、実装はもう一度起動されない

  Scenario: 記録の置き場を確かめる接続に失敗したら起動前の失敗とする
    Given foreground の接続先へ ssh がつながらない
    When runner が foreground で実装を起動しようとする
    Then exitcode.txt は 6 で、started-at.txt は無く、検証の受け持ちは green を起動せずに skipped.txt へ "reason=foreground-not-started" を残す

  Scenario: 同じ run の再起動で前の実装が動いていれば起動しない
    Given runner が消え、SSH 先の記録に pid があって実装は動き続けており、exitcode.txt は無い
    When 同じ run_id / role で runner を通常起動する
    Then 実装は新しく起動されず、runner は待たずに outcome.txt=result-unknown と exitcode.txt=6 を公開し、SSH 先の実装は動き続けて接続先の記録に終了コードを残す
```
