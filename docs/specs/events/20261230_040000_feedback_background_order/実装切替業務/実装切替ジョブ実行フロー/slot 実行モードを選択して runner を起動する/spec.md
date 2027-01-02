# slot 実行モードを選択して runner を起動する

## 概要

ジョブスケジューラか運用者が業務ジョブの入口 `relay-gate.sh JOB_ID [PARAM...]` を起動し、そこから呼ばれた facade が、feature flag 設定を起動のたびに読み込み、blue / green slot ごとに foreground / background / off の実行モードを選択して runner を起動する。両 slot foreground の構成は入力検証で拒否し、どの slot も起動しない。foreground slot を先に起動し、続けて検証の受け持ち(管理 DB への登録・background slot の起動・foreground 側の完了通知)を別のプロセスとして切り離して起動し、その成否を待たずに foreground の PID だけを待機する。検証側の不備と管理 DB の停止では foreground を止めない。run_id は `--run-id` で渡されればその値を使い、無ければ発行する。`RAPID_CROSSCHECK_MODE` が off 以外(foreground / background)のときだけ、検証の受け持ちが parallel_run を STARTED → RUNNING へ遷移させ、off のときは管理 DB に一切触れない。

## データフロー

```mermaid
graph LR
  subgraph SCHED["ジョブスケジューラ"]
    JOB["業務ジョブ定義\nrelay-gate.sh JOB_ID PARAM..."]
  end
  subgraph FACADE["tier-facade"]
    P["presentation\nJobLaunchRequest(JOB_ID, PARAM...)"]
    U["usecase\nLaunchSlotsCommand"]
    V["usecase\nRunVerificationCommand(検証の受け持ち。切り離したプロセス)"]
    D["domain\nSlotLaunchPlan(起動可否表 / foreground 排他)\nParallelRun(STARTED → RUNNING)"]
    R1["repository\nFeatureFlagConfig(9 キー: BLUE_MODE / GREEN_MODE / RAPID_CROSSCHECK_MODE / BLUE_IMPL / GREEN_IMPL / BLUE_RUNNER / GREEN_RUNNER / RAPID_CROSSCHECK_RUNNER / RAPID_CROSSCHECK_WORKER + 任意の 2 キー: BLUE_JOB_MAP_CSV / GREEN_JOB_MAP_CSV)\nRapidCrosscheckConfig(速報クロスチェック設定: RAPID_DB_CONN_REF。off 以外のみ)"]
    R2["repository\nParallelRunRepository / SlotExecutionRepository / RapidRunRepository"]
    G1["gateway\nRunnerProcessAdapter($BLUE_RUNNER / $GREEN_RUNNER)"]
    G2["gateway\nRdbClientAdapter"]
    P -->|"引数"| U
    U -->|"function 呼び出し"| D
    U --> R1
    U -->|"1. foreground の runner を起動"| G1
    U -->|"2. 切り離して起動(成否を待たない)"| V
    V --> R2
    R2 --> G2
    V -->|"3. background の runner を起動"| G1
  end
  subgraph FS["FS(設定ファイル / 成果物ディレクトリ)"]
    CFG[("feature flag env\n9 キー + 任意の 2 キー")]
    RCFG[("rapid-crosscheck.env\n速報クロスチェック設定(RAPID_DB_CONN_REF)")]
    ART[("facade/run_id/\nrole ディレクトリ")]
  end
  subgraph RDB["RDB(ジョブキュー兼管理 DB。relay-gate 内部データストア)"]
    PR[("parallel_runs\nstatus=STARTED → RUNNING")]
    SE[("slot_executions\nstatus=RUNNING")]
    RR[("rapid_runs\ncompletion_status=PENDING")]
  end
  JOB -->|"引数 JOB_ID PARAM..."| P
  R1 -->|"ファイル読み込み"| CFG
  R1 -->|"ファイル読み込み(off 以外のみ。参照名だけ)"| RCFG
  G1 -->|"プロセス起動 runner IF + 環境変数(RAPID_CROSSCHECK_MODE / RAPID_CROSSCHECK_RUNNER / BLUE_IMPL / GREEN_IMPL / BLUE_JOB_MAP_CSV / GREEN_JOB_MAP_CSV)"| ART
  G2 -->|"SQL INSERT / UPDATE(off 以外のみ)"| PR
  G2 -->|"SQL INSERT(起動前, pid=NULL)→ UPDATE pid(起動後)(off 以外のみ)"| SE
  G2 -->|"SQL INSERT(off 以外のみ。parallel_runs と同一トランザクション)"| RR
```

| レイヤー | データモデル | 変換内容 |
|---------|------------|---------|
| presentation | JobLaunchRequest(JOB_ID, PARAM...) | 引数検証(JOB_ID 必須・job_id 文字種)。feature flag の検証結果を終了コード 2 に変換(キーごとの検査で違反が 2 つ以上あるときは、最初の違反の error 行だけを出す。CLI 契約 facade.sh `config_violation_report`) |
| usecase | LaunchSlotsCommand | feature flag 読み込み → 起動計画作成 → run_id 発行 → foreground 起動 → 検証の受け持ちの起動(切り離し)→ foreground 待機 |
| usecase(検証の受け持ち) | RunVerificationCommand | (off 以外) parallel_run INSERT → background 起動 → (off 以外) RUNNING 更新 → foreground の exitcode.txt を確かめて完了通知。失敗は実行ログに残し、facade の終了コードと標準エラーを変えない |
| domain | SlotLaunchPlan | 実装スロット × slot 実行モードの起動可否表。foreground × foreground を拒否。起動順序(foreground → background)を決める純粋関数 |
| repository | FeatureFlagConfig / RapidCrosscheckConfig / ParallelRunRepository / SlotExecutionRepository / RapidRunRepository | env ファイルの読み込み(feature-flag.env。RAPID_CROSSCHECK_MODE が off 以外のときだけ速報クロスチェック設定 rapid-crosscheck.env の RAPID_DB_CONN_REF も読む。値は参照名のみ)。parallel_runs の INSERT(STARTED)+ rapid_runs の INSERT(PENDING)を同一トランザクションで、slot_executions の INSERT(RUNNING。runner 起動前に pid=NULL)と pid の UPDATE(起動後)、parallel_runs の条件付き UPDATE(RUNNING) |
| gateway | RunnerProcessAdapter / RdbClientAdapter | runner IF `<runner> --run-id --job-id --role --mode -- PARAM...` でのプロセス起動と PID 取得(feature flag の値は環境変数 `RAPID_CROSSCHECK_MODE` / `RAPID_CROSSCHECK_RUNNER` / `BLUE_IMPL` / `GREEN_IMPL` と、自 slot のジョブマップの場所 `BLUE_JOB_MAP_CSV` / `GREEN_JOB_MAP_CSV`(CLI 契約 `config_files.feature-flag.env.job_map_location` で決めた場所)で runner へ渡す。runner は feature-flag.env を読まない)。RDB クライアント CLI 呼び出し(ジョブキュー兼管理 DB は relay-gate 内部のデータストア) |

## 処理フロー

```mermaid
sequenceDiagram
  actor Sched as ジョブスケジューラ
  box rgb(240,255,240) tier-facade
    participant Pres as presentation(facade.sh)
    participant UC as usecase
    participant Dom as domain
    participant Ver as usecase(検証の受け持ち)
    participant Repo as repository
    participant GW as gateway
  end
  participant FS as FS(設定 / 成果物)
  participant DB as RDB(parallel_runs)
  participant Runner as slot runner(BLUE_RUNNER / GREEN_RUNNER)

  Sched->>Pres: relay-gate.sh JOB001 20260830 full(relay-gate.sh が facade.sh を呼ぶ)
  Pres->>Pres: 引数検証(JOB_ID 必須)
  Pres->>UC: LaunchSlotsCommand(JOB001, [20260830, full])
  UC->>Repo: feature flag を読み込む
  Repo->>FS: 9 キー(BLUE_MODE / GREEN_MODE / RAPID_CROSSCHECK_MODE / BLUE_IMPL / GREEN_IMPL / BLUE_RUNNER / GREEN_RUNNER / RAPID_CROSSCHECK_RUNNER / RAPID_CROSSCHECK_WORKER)と任意の 2 キー(BLUE_JOB_MAP_CSV / GREEN_JOB_MAP_CSV)
  FS-->>Repo: 設定値
  UC->>Dom: SlotLaunchPlan を作る
  Note over UC,Dom: 本番に必要なキーの違反が 2 つ以上あるときは、最初の違反の error 行だけを出して終了コード 2(契約 facade.sh config_violation_report)
  alt 本番に必要なものの違反(例 foreground slot 排他: BLUE_MODE=foreground かつ GREEN_MODE=foreground)
    Dom-->>UC: 検証エラー(both slots foreground)
    UC-->>Pres: error
    Pres-->>Sched: stderr error:, 終了コード 2(どの slot も起動しない)
  else 起動可否判定: off の slot は除外
    Dom-->>UC: 起動計画(foreground 1 つ, background 一覧。検証に必要なものの違反があれば検証を行わない理由)
  end
  UC->>UC: run_id を決める(--run-id があればその値。無ければ発行。ローカル TZ の時刻 + job_id + 8 桁 hex)
  Note over UC,Runner: slot 起動順序 1: foreground を先に起動する
  UC->>FS: run ディレクトリを作り、running.lock を持って runner へ引き継ぐ(書けなければ記録なしで本番だけを動かし、検証は行わない)
  UC->>GW: runner を foreground で起動(RAPID_CROSSCHECK_MODE=off を渡し、管理 DB への書き込みと完了通知を行わせない)
  GW->>Runner: <runner> --run-id --job-id --role --mode foreground -- PARAM...
  Runner-->>GW: PID
  Note over UC,Ver: slot 起動順序 2: 検証の受け持ちを切り離して起動し、成否を待たない(起動するのは relay-gate.sh。facade.sh を単独で動かすときだけ facade)
  UC-)Ver: RunVerificationCommand(run_id, 起動計画)
  par 本番
    UC->>GW: foreground の PID だけを待機
    GW-->>UC: foreground 終了
    UC-->>Pres: foreground の Runner Result パス(以降は UC「foreground slot の結果をジョブスケジューラへ中継する」)
  and 検証の受け持ち
    alt 検証に必要なものの違反
      Ver->>FS: skipped.txt(reason=config)と実行ログに理由を残して終わる(異常の一覧に kind=verification-not-started が残る)
    else foreground が始まらない(実行中、起動前の失敗、FOREGROUND_START_LIMIT_SEC の経過)
      Ver->>FS: skipped.txt(reason=foreground-not-started)を残して終わる。管理 DB に書かず、background も起動しない
    else 速報クロスチェック有効判定: RAPID_CROSSCHECK_MODE が off 以外(foreground / background)
      Ver->>Repo: rapid-crosscheck.env の RAPID_DB_CONN_REF(参照名のみ)を読む
      Ver->>GW: 管理 DB へ登録(COMPLETION_NOTICE_LIMIT_SEC で打ち切る)
      GW->>DB: 同一トランザクションで INSERT parallel_runs(status=STARTED) と INSERT rapid_runs(completion_status=PENDING)
      GW->>DB: INSERT slot_executions(foreground の slot)
      Note over Ver,DB: 登録に失敗したら実行ログに ERROR を残し、background は RAPID_CROSSCHECK_MODE=off で起動する(記録だけを残し、比較しない)
    else off
      Ver->>Ver: 管理 DB へ接続しない(速報クロスチェック設定も読まない)
    end
    loop background slot ごと(blue → green の順。停止の要求があれば起動しない)
      opt 登録に成功した
        GW->>DB: INSERT slot_executions(status=RUNNING, mode=background, pid=NULL)
      end
      Ver->>GW: runner を background で起動(環境変数 RAPID_CROSSCHECK_MODE / RAPID_CROSSCHECK_RUNNER / <ROLE>_IMPL / <ROLE>_JOB_MAP_CSV を渡す)
      GW->>Runner: <runner> --run-id --job-id --role --mode background -- PARAM...
      Runner-->>GW: PID
      opt 登録に成功した
        GW->>DB: UPDATE slot_executions SET pid=? WHERE run_id=? AND slot=?
      end
    end
    opt 登録に成功した
      GW->>DB: UPDATE parallel_runs SET status='RUNNING' WHERE run_id=? AND status='STARTED'
      Ver->>FS: foreground が片付くのを待つ(exitcode.txt、aborted.txt、または running.lock が外れて一定の時間)
      Ver->>GW: foreground の slot_executions の終端 UPDATE、完了通知、parallel_runs の COMPLETED UPDATE(中止なら ABORTED にして通知しない)
    end
  end
  opt TERM / INT を受けた(slot 中止可否判定)
    Sched->>Pres: TERM
    Pres->>GW: foreground と background の stop-requested.txt を書き、foreground の runner に停止を求める
    GW-->>Pres: 停止を確かめた / 確かめられない
    Pres-->>Sched: 6(中断か停止未確認)。stderr の最後に状態の 1 行
  end
```

## バリエーション一覧

| バリエーション名 | 値 | 処理内容 | 適用 tier | 適用箇所 |
|----------------|---|---------|----------|---------|
| 実装スロット | blue | `BLUE_MODE` / `BLUE_RUNNER` で起動可否と runner を決める。role=blue で起動 | tier-facade | facade.sh / domain `plan_slot_launch` |
| 実装スロット | green | `GREEN_MODE` / `GREEN_RUNNER` で起動可否と runner を決める。role=green で起動 | tier-facade | facade.sh / domain `plan_slot_launch` |
| slot 実行モード | foreground | 最初に起動し、その PID だけを待機して結果を中継する。同時に 1 slot だけ | tier-facade | domain `plan_slot_launch` / usecase `launch_slots` |
| slot 実行モード | background | foreground の後に、検証の受け持ちが起動する。facade は待機しない。成果物は同じ 3 ファイル | tier-facade | usecase `launch_slots` |
| slot 実行モード | off | runner を起動しない | tier-facade | domain `plan_slot_launch` |
| 運用モード | 並行稼働 | BLUE_MODE=foreground / GREEN_MODE=background / RAPID_CROSSCHECK_MODE=background。blue の結果を返す | tier-facade | facade.sh |
| 運用モード | 新実装の単独本番 | BLUE_MODE=off / GREEN_MODE=foreground / RAPID_CROSSCHECK_MODE=off。green の結果を返し、管理 DB に触れない | tier-facade | facade.sh |
| 運用モード | 次世代実装との並行稼働 | BLUE_MODE=background / GREEN_MODE=foreground / RAPID_CROSSCHECK_MODE=background。green の結果を返す | tier-facade | facade.sh |
| 速報クロスチェックモード | foreground | background と同じ。parallel_runs INSERT(STARTED)→ UPDATE(RUNNING)、rapid_runs INSERT、slot_executions INSERT / UPDATE を行う(両値の挙動差は RDRA に定義が無く、spec では区別しない) | tier-facade | usecase `launch_slots` / repository `parallel_run_repo` |
| 速報クロスチェックモード | background | parallel_runs INSERT(STARTED)→ UPDATE(RUNNING)、rapid_runs INSERT、slot_executions INSERT / UPDATE を行う | tier-facade | usecase `launch_slots` / repository `parallel_run_repo` |
| 速報クロスチェックモード | off | 管理 DB へ接続・書き込みしない(parallel_run も作らない)。run_id は成果物ディレクトリ用に発行する | tier-facade | usecase `launch_slots` |
| ジョブスケジューラ起動ジョブ種別 | 業務ジョブ(facade) | `relay-gate.sh JOB_ID [PARAM...]` だけを渡す | tier-facade | facade.sh |

## 分岐条件一覧

| 条件名 | 判定ルール | 適用 tier | 適用箇所 | BDD Scenario |
|--------|----------|----------|---------|-------------|
| foreground slot 排他 | `BLUE_MODE=foreground` かつ `GREEN_MODE=foreground` なら検証エラー。stderr に `error: foreground slot must be exactly one blue_mode=foreground green_mode=foreground` を出し終了コード 2。どの slot も起動しない | tier-facade | facade.sh / domain `validate_feature_flag` | 両 slot foreground は入力検証で拒否する(SPEC-001-02) |
| slot 起動可否判定 | mode が `off` の slot は起動しない。`foreground` / `background` の slot だけを起動する | tier-facade | domain `plan_slot_launch` | off の slot は起動しない(SPEC-001-01) |
| slot 起動順序 | foreground slot を起動し、次に検証の受け持ちを切り離して起動し、foreground の PID だけを `wait` する。検証の受け持ちを起動するのは入口の relay-gate.sh(`--only background`)で、facade.sh を部品として単独で動かすときだけ facade が `setsid` で切り離す。検証の受け持ちは、foreground が始まったことの確認(FOREGROUND_START_LIMIT_SEC まで。始まらなければ background を起動しない)→ 管理 DB への登録(off 以外。COMPLETION_NOTICE_LIMIT_SEC で打ち切る)→ background slot の起動 → foreground が片付くのを待って完了通知、の順に行う(契約 `shared_rules.verification_worker`)。登録に失敗しても background slot は起動し、その回は完了通知と比較をしない | tier-facade | usecase `launch_slots` / `run_verification` | foreground を先に起動し、その終了だけを待機する(SPEC-002-01) / 管理 DB が応答しないまま止まっていても本番の結果を返す |
| 速報クロスチェック有効判定 | `RAPID_CROSSCHECK_MODE` が `foreground` または `background` のとき速報クロスチェック設定(rapid-crosscheck.env)の `RAPID_DB_CONN_REF`(管理 DB 接続参照名。認証情報の値は含まない)で管理 DB に接続して parallel_run を作成し、runner に `RAPID_CROSSCHECK_RUNNER` を環境変数で渡す(両値は同じ挙動)。`off` のときは速報クロスチェック設定を読まず、管理 DB へ接続も書き込みもせず(repository を呼ばない)、parallel_run も作らない(速報クロスチェック設定が存在しなくても slot 実行できる) | tier-facade | usecase `launch_slots` | RAPID_CROSSCHECK_MODE=off では管理 DB に触れない(SPEC-005-04) / RAPID_CROSSCHECK_MODE=foreground でも background と同じく parallel_run を作成する(SPEC-005-04) / 速報クロスチェック設定には管理 DB 接続の参照名だけがあり認証情報の値は含まれない(SPEC-005-06) / RAPID_CROSSCHECK_MODE=off では速報クロスチェック設定が存在しなくても slot 実行できる(SPEC-005-06) |
| 確報クロスチェック非起動 | feature flag に確報の制御キーは無い。facade は final-crosscheck-runner.sh を起動しない | tier-facade | facade.sh | 確報クロスチェックを起動しない(SPEC-001-01) |
| facade の責務限定 | facade は JOB_ID と PARAM... だけを受け取り、比較対象・実行先・起動方式を判断しない。PARAM... を順序を変えず runner に渡す | tier-facade | facade.sh / usecase `launch_slots` | 並行稼働モードで blue foreground と green background を起動する |
| 実装固有事項の runner への閉じ込め | facade は `$BLUE_RUNNER` / `$GREEN_RUNNER` に設定された実体を runner IF で起動するだけ。実体の中身に依存しない | tier-facade | gateway `runner_process_adapter` | 並行稼働モードで blue foreground と green background を起動する |
| slot 中止可否判定 | facade が TERM / INT を受けたら、foreground と background の処理に停止を求め、foreground の停止を確かめてから中断(6)で終える。確かめられなければ停止未確認。background の停止を確かめられないことは終了コードに反映せず、見回りが知らせる。この間は新しい runner を起動しない。HUP では止めない(契約 `shared_rules.stop_processing`) | tier-facade | facade.sh の trap / usecase `stop_processing` | TERM を受けた facade は処理を止める(SPEC-010-03) / INT を受けた facade も処理を止めて 6 で終わる |
| 検証側の順番 | 検証の受け持ちは、background を起動する前に、本番の実績で前に終わっていた実行の検証側が終わるのを待つ。待つ相手の決め方・結果の読み方・上限・依存の定義・記録は CLI 契約 `shared_rules.background_order` が正本。本番は待たせない | tier-facade | usecase `order_background` / `run_verification`、repository `background_progress` / `job_order_repo` | 前のジョブの検証側が終わってから次の検証側を動かす(SPEC-018-01) / 本番が重なっていた実行の検証側は待たない(SPEC-018-01) / 順番の制御を切れば検証側は待たない(SPEC-018-01) / 前の検証側が失敗しても依存の定義が無ければ動かす(SPEC-018-02) / 前の検証側が失敗し依存の定義があれば動かさない(SPEC-018-02) / 前の検証側が上限まで終わらず依存の定義があれば動かさない(SPEC-018-02) |

## 計算ルール一覧

| 計算名 | 入力情報 | 計算式/ロジック | 出力情報 | 適用 tier |
|--------|---------|---------------|---------|----------|
| run_id 発行 | 起動日時(ホストのローカルタイムゾーン。プロセスの `TZ` に従う)、JOB_ID | `{ローカル yyyymmddThhmmss}-{job_id}-{8 桁 hex 乱数}`(例 `20260830T113000-JOB001-3f9a1c2e`)。時刻部にタイムゾーン指示子(`Z` / オフセット)は付けない。正規表現 `^[0-9]{8}T[0-9]{6}-{job_id}-[0-9a-f]{8}$`。`RELAY_GATE_NOW`(UTC)設定時はその値をローカルタイムゾーンへ変換した時刻を使う(本 spec の例示値は `TZ=UTC` 前提)。RAPID_CROSSCHECK_MODE によらず facade 単独で発行し、成果物ディレクトリ名と管理 DB の run_id は同じ値 | run_id | tier-facade |
| 起動計画 | BLUE_MODE、GREEN_MODE | background 集合 = {slot : mode=background}、foreground = {slot : mode=foreground}(要素数 0 または 1)、off は除外 | SlotLaunchPlan | tier-facade |
| 成果物ディレクトリ | RELAY_GATE_ARTIFACT_ROOT、run_id、role | `$RELAY_GATE_ARTIFACT_ROOT/facade/<run_id>/<role>/` | artifact_dir | tier-facade |
| parameters(JSON) | PARAM... | 各引数を順序どおり JSON 配列文字列にする(例 `["20260830","full"]`。空なら `[]`) | parallel_runs.parameters | tier-facade |
| 運用モード名 | BLUE_MODE、GREEN_MODE、RAPID_CROSSCHECK_MODE | UC「feature flag を設定する」の運用モード表に一致すれば `parallel` / `green_only` / `next_gen_parallel`、表に無い有効な組合せは `custom`(値の出所は契約 config_files.feature-flag.env.derived。validate-config.sh と同じ関数) | operation_mode(実行ログ `feature flag loaded` 行) | tier-facade |

## 状態遷移一覧

| 状態モデル | 遷移元 | 遷移先 | トリガー | 事前条件 | 事後処理 | 適用 tier |
|-----------|--------|--------|---------|---------|---------|----------|
| 並行稼働実行 | `[*]` | STARTED | 検証の受け持ちが、facade の発行した run_id で parallel_run を作成 | RAPID_CROSSCHECK_MODE が off 以外(foreground / background)、入力検証 OK | execution_spec_uri に `facade/<run_id>/execution-spec.json` を設定(保存は UC「execution-spec.json を確定保存する」) | tier-facade |
| 並行稼働実行 | STARTED | RUNNING | 検証の受け持ちが background slot の起動を終えた | parallel_runs.status=STARTED | 条件付き UPDATE(`WHERE run_id=? AND status='STARTED'`)。STARTED のまま運用者が中止した場合の STARTED → ABORTED は UC「実行を ABORTED へ遷移させる」 | tier-facade |
| slot 実行 | `[*]` | RUNNING | facade(foreground)か検証の受け持ち(background)が runner を起動し、runner が started-at.txt を出力 | 起動計画に含まれる slot | RAPID_CROSSCHECK_MODE が off 以外のとき、検証の受け持ちが slot_executions を INSERT する。background は runner 起動「前」に mode / artifact_dir / status=RUNNING / pid=NULL で INSERT し、起動後に pid を UPDATE する(即時終了する runner の終端 UPDATE より INSERT が先に確定する順序を保証。仮採用: _inference.md #7)。foreground は起動を遅らせないように起動の後で INSERT し、終端の UPDATE も検証の受け持ちが行う。状態の正本は成果物ファイル(条件「slot 実行の状態導出規則」: exitcode.txt も aborted.txt も無い = RUNNING)。管理 DB slot_executions.status は runner / abort-* の条件付き UPDATE(WHERE status='RUNNING')で一度だけ終端値を書き、abort 後に exitcode.txt を公開した経路だけ導出値と一致せず ABORTED のまま残る(正本: rdb-schema.yaml slot_executions.status) | tier-facade |
| 速報実行の完了状況 | `[*]` | 両系未完了(PENDING) | 検証の受け持ちが rapid_run を作成 | RAPID_CROSSCHECK_MODE が off 以外 | parallel_runs と同一トランザクションで rapid_runs を completion_status=PENDING で INSERT する(canonical C3。速報側の受信 UC は UPDATE のみ) | tier-facade |

## 関連 RDRA モデル

| モデル種別 | 要素名 | 関連 |
|-----------|--------|------|
| 業務 | 実装切替業務 | この UC が属する業務 |
| BUC | 実装切替ジョブ実行フロー | この UC を含む BUC |
| アクター | 運用者 | 受益者(ジョブ定義を変更せずに結果を受け取る) |
| 情報 | ジョブ起動要求 | JOB_ID / PARAM... の入力 |
| 情報 | feature flag 設定 | 起動のたびに読み込む。9 キー(BLUE_MODE / GREEN_MODE / RAPID_CROSSCHECK_MODE / BLUE_IMPL / GREEN_IMPL / BLUE_RUNNER / GREEN_RUNNER / RAPID_CROSSCHECK_RUNNER / RAPID_CROSSCHECK_WORKER)と、slot ジョブマップの場所を書く任意の 2 キー(BLUE_JOB_MAP_CSV / GREEN_JOB_MAP_CSV)。設定版は持たない |
| 情報 | slot runner 割当 | BLUE_RUNNER / GREEN_RUNNER |
| 情報 | 速報クロスチェック設定 | 属性: 管理 DB 接続参照名(RAPID_DB_CONN_REF。値は置かず参照名のみ)/ lease 期間(秒。RAPID_LEASE_SEC)/ worker の poll 間隔(秒。RAPID_POLL_INTERVAL_SEC)。`$RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env`。所有者は基盤適用設計者(設定所有区分)。検証の受け持ちは RAPID_CROSSCHECK_MODE が off 以外のとき RAPID_DB_CONN_REF だけを読む(lease / poll は速報クロスチェック worker が読む)。off では読まず、存在しなくても slot 実行できる。適用 tier: tier-facade |
| 情報 | 並行稼働実行(parallel_run) | RAPID_CROSSCHECK_MODE が off 以外のとき作成・更新。run_id 形式 `{ローカル yyyymmddThhmmss}-{job_id}-{8 桁 hex}`(off でも facade 単独で発行) |
| 情報 | slot 実行 | 起動した slot の mode / PID / 成果物ディレクトリ |
| 情報 | 速報実行(rapid_run) | RAPID_CROSSCHECK_MODE が off 以外のとき run 開始時に作成 |
| 情報 | 実行ログ | 起動・PID・待機を run_id 付きで記録 |
| 条件 | foreground slot 排他 / slot 起動可否判定 / slot 起動順序 / slot 中止可否判定 / 速報クロスチェック有効判定 / 確報クロスチェック非起動 / facade の責務限定 / 実装固有事項の runner への閉じ込め | 分岐条件一覧を参照 |
| バリエーション | 実装スロット / slot 実行モード / 運用モード / 速報クロスチェックモード(foreground / background / off) | バリエーション一覧を参照 |
| 画面 | facade slot 起動出力(→ CLI 出力) | stderr の検証エラーと実行ログ |
| イベント | JOB_ID 付き facade 起動 / parallel_run の登録 | トリガー / 副作用 |
| 外部システム | ジョブスケジューラ | 起動元 |
| 内部データストア | ジョブキュー兼管理 DB(RDB) | RAPID_CROSSCHECK_MODE が off 以外のときの書き込み先(relay-gate 内部の構成要素。外部システムではない) |
| 状態 | 並行稼働実行 / slot 実行 / 速報実行の完了状況 | 状態遷移一覧を参照 |

## 関連 USDM

| REQ ID | SPEC ID | 対応 BDD Scenario |
|---|---|---|
| REQ-001 | SPEC-001-01 | 並行稼働モードで blue foreground と green background を起動する(SPEC-001-01) / off の slot は起動しない(SPEC-001-01) / 確報クロスチェックを起動しない(SPEC-001-01) |
| REQ-001 | SPEC-001-02 | 両 slot foreground は入力検証で拒否する(SPEC-001-02) |
| REQ-001 | SPEC-001-03 | 新実装の単独本番モードでは green だけを起動し管理 DB に触れない(SPEC-001-03) / 次世代並行稼働モードでは blue background と green foreground を起動する(SPEC-001-03) ※ 実行側。AC「ジョブ定義を変更しないで feature flag だけを変更すると並行稼働と単独本番を切り替えられる」の検証側(validate-config.sh --feature-flag が operation_mode=green_only を返す)は UC〈feature flag を設定する〉の Scenario「ジョブ定義を変えずに feature flag だけで運用モードを切り替える(SPEC-001-03)」で覆う |
| REQ-002 | SPEC-002-01 | foreground を先に起動し、その終了だけを待機する(SPEC-002-01) / background の runner の実体が無くても foreground は動く(SPEC-002-01) / 成果物の置き場に書けなくても本番は動く |
| REQ-002 | SPEC-002-03 | 並行稼働モードで blue foreground と green background を起動する(SPEC-001-01) |
| REQ-004 | SPEC-004-01 | feature flag に書いたジョブマップの場所を自 slot の runner へ渡し、書いていない slot の runner へは既定の場所を渡す / 値が空のジョブマップの場所のキーがある slot の runner は固定の名前のジョブマップで実行先を解決する(SPEC-004-01) ※ 起動側(facade が場所を決めて runner へ渡す)。1 件目は AC「相対パスは feature-flag.env のあるディレクトリを基準に解決する(カレントディレクトリは別)」「片方の slot だけキーを書くと、書いた slot はその場所、書かない slot は固定の名前」「キーが無い slot は固定の名前」に、2 件目は AC「キーの値が空のとき、その slot の runner は固定の名前のジョブマップで解決する」に対応。AC「検証コマンドと slot runner が同じファイルを使う」の検証側は UC〈feature flag を設定する〉、受け取った場所で実行先を解決する側は UC〈ジョブマップで JOB_ID から実行先を解決する〉で覆う |
| REQ-004 | SPEC-004-04 | 管理 DB が応答しないまま止まっていても本番の結果を返す |
| REQ-005 | SPEC-005-04 | RAPID_CROSSCHECK_MODE=off では管理 DB に触れない(SPEC-005-04) / RAPID_CROSSCHECK_MODE=background では parallel_run を STARTED から RUNNING にする(SPEC-011-01) / RAPID_CROSSCHECK_MODE=foreground でも background と同じく parallel_run を作成する(SPEC-005-04) |
| REQ-005 | SPEC-005-06 | 速報クロスチェック設定には管理 DB 接続の参照名だけがあり認証情報の値は含まれない(SPEC-005-06) / RAPID_CROSSCHECK_MODE=off では速報クロスチェック設定が存在しなくても slot 実行できる(SPEC-005-06) |
| REQ-011 | SPEC-011-01 | RAPID_CROSSCHECK_MODE=background では parallel_run を STARTED から RUNNING にする(SPEC-011-01) |
| REQ-011 | SPEC-011-04 | run_id はローカルタイムゾーンの時刻と job_id と 8 桁 hex で発行され成果物と管理 DB で同値である(SPEC-011-04) / RAPID_CROSSCHECK_MODE=off では管理 DB に触れない(SPEC-005-04) / 渡された run_id で本番と検証を別々に動かす(SPEC-011-04) ※ 2 件目は facade 単独で run_id を発行することの検証 |
| REQ-010 | SPEC-010-03 | TERM を受けた facade は処理を止める(SPEC-010-03) / INT を受けた facade も処理を止めて 6 で終わる |
| REQ-017 | SPEC-017-01 | 同じジョブが実行中でも起動する(SPEC-017-01) |
| REQ-018 | SPEC-018-01 | 前のジョブの検証側が終わってから次の検証側を動かす(SPEC-018-01) / 本番が重なっていた実行の検証側は待たない(SPEC-018-01) / 順番の制御を切れば検証側は待たない(SPEC-018-01) |
| REQ-018 | SPEC-018-02 | 前の検証側が失敗しても依存の定義が無ければ動かす(SPEC-018-02) / 前の検証側が失敗し依存の定義があれば動かさない(SPEC-018-02) / 前の検証側が上限まで終わらず依存の定義があれば動かさない(SPEC-018-02) |

> 機械可読の正本は `spec-event.yaml` の `use_cases[].usdm`(本表と同内容)。「対応 BDD Scenario」列は本 UC の `Scenario:` 名(接尾の SPEC ID を含む完全名)を「 / 」で区切って列挙し、Scenario 名以外の補足は「※」以降に置く。区切りは人が読む用で、Scenario 名自体に「 / 」を含むものがあるため機械分割には使わず、機械照合は `spec-event.yaml` の `scenarios[]` を使う。

## E2E 完了条件(BDD)

### 正常系

```gherkin
Feature: slot 実行モードを選択して runner を起動する

  Scenario: 並行稼働モードで blue foreground と green background を起動する(SPEC-001-01)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background BLUE_IMPL=v1 GREEN_IMPL=v2 BLUE_RUNNER=/opt/relay-gate/runners/blue-runner.sh GREEN_RUNNER=/opt/relay-gate/runners/green-runner.sh RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh RAPID_CROSSCHECK_WORKER=/opt/relay-gate/rapid-crosscheck-worker.sh が定義されている
    And 両 slot のジョブマップに job_id=JOB001 の行がある
    When ジョブスケジューラが relay-gate.sh JOB001 20260830 full を実行する
    Then blue runner が --role blue --mode foreground -- 20260830 full で先に起動される
    And green runner が --role green --mode background -- 20260830 full でその後に起動される
    And blue runner の環境変数に RAPID_CROSSCHECK_MODE=off が、green runner の環境変数に RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh が、それぞれ自 slot の BLUE_IMPL=v1 または GREEN_IMPL=v2 が設定されている
    And facade は blue の PID だけを待機する
    And parallel_runs に run_id の行が status=RUNNING job_id=JOB001 parameters=["20260830","full"] で存在する

  Scenario: foreground を先に起動し、その終了だけを待機する(SPEC-002-01)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background が定義されている
    And green の実装スクリプトは 600 秒、blue の実装スクリプトは 5 秒で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then facade は blue の終了後 10 秒以内に終了する
    And facade 終了時点で facade/<run_id>/green/exitcode.txt は存在しない(green は実行中)
    And 実行ログに "slot started slot=blue mode=foreground" が "slot started slot=green mode=background" より前に記録される

  Scenario: 新実装の単独本番モードでは green だけを起動し管理 DB に触れない(SPEC-001-03)
    Given ジョブスケジューラのジョブ定義は並行稼働モードのときと同じ relay-gate.sh JOB001 のままで、変更していない
    And feature flag に BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off が定義されている
    And 管理 DB の接続設定が存在しない
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then blue runner は起動されない
    And green runner が --role green --mode foreground で起動される
    And facade は管理 DB へ接続せず終了する
    And facade/<run_id>/green/ に started-at.txt が存在する

  Scenario: 次世代並行稼働モードでは blue background と green foreground を起動する(SPEC-001-03)
    Given feature flag に BLUE_MODE=background GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=background が定義されている
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then green runner が --mode foreground で先に起動される
    And blue runner が --mode background でその後に起動される
    And facade は green の PID だけを待機する

  Scenario: off の slot は起動しない(SPEC-001-01)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off が定義されている
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then green runner は起動されない
    And facade/<run_id>/green/ ディレクトリは作成されない

  Scenario: RAPID_CROSSCHECK_MODE=background では parallel_run を STARTED から RUNNING にする(SPEC-011-01)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background が定義されている
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then parallel_runs に status=STARTED の行が INSERT された後に status=RUNNING へ更新される
    And execution_spec_uri が <RELAY_GATE_ARTIFACT_ROOT>/facade/<run_id>/execution-spec.json を指す
    And rapid_runs に run_id の行が completion_status=PENDING で存在する

  Scenario: RAPID_CROSSCHECK_MODE=off では管理 DB に触れない(SPEC-005-04)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off が定義されている
    And 管理 DB の接続設定が存在しない
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then blue と green の runner が起動される
    And 各 runner の環境変数に RAPID_CROSSCHECK_MODE=off が設定され RAPID_CROSSCHECK_RUNNER は設定されない
    And parallel_runs / slot_executions / rapid_runs に行は作成されない
    And facade 単独で発行した run_id 形式の成果物ディレクトリ facade/<run_id>/ が作成される

  Scenario: RAPID_CROSSCHECK_MODE=foreground でも background と同じく parallel_run を作成する(SPEC-005-04)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=foreground が定義されている
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then parallel_runs に run_id の行が status=RUNNING で存在する
    And rapid_runs に run_id の行が completion_status=PENDING で存在する
    And green runner の環境変数に RAPID_CROSSCHECK_MODE=foreground と RAPID_CROSSCHECK_RUNNER が設定されている
    And blue runner の環境変数は RAPID_CROSSCHECK_MODE=off で、execution-spec.json の rapid_crosscheck_mode は foreground である

  Scenario: 速報クロスチェック設定には管理 DB 接続の参照名だけがあり認証情報の値は含まれない(SPEC-005-06)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background が定義されている
    And 速報クロスチェック設定 <RELAY_GATE_CONFIG_DIR>/rapid-crosscheck.env に RAPID_DB_CONN_REF=mgmt-db RAPID_LEASE_SEC=600 RAPID_POLL_INTERVAL_SEC=30 が定義されている
    When 運用者が速報クロスチェック設定の内容を確認し、ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then rapid-crosscheck.env にはパスワード・接続文字列などの認証情報の値は無く、管理 DB 接続の参照名 RAPID_DB_CONN_REF だけがある
    And 検証の受け持ちは参照名 mgmt-db で管理 DB に接続し parallel_runs に run_id の行を作成する
    And 実行ログにも stderr にも参照名から解決した接続情報の値は出ない

  Scenario: RAPID_CROSSCHECK_MODE=off では速報クロスチェック設定が存在しなくても slot 実行できる(SPEC-005-06)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off が定義されている
    And <RELAY_GATE_CONFIG_DIR>/rapid-crosscheck.env が存在しない
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then blue と green の runner が起動される
    And facade は rapid-crosscheck.env を読まず、終了コードは foreground の exitcode.txt の値である
    And facade/<run_id>/blue/ と facade/<run_id>/green/ に started-at.txt が存在する

  Scenario: feature flag に書いたジョブマップの場所を自 slot の runner へ渡し、書いていない slot の runner へは既定の場所を渡す
    Given 設定ファイル置き場が /etc/relay-gate で、/etc/relay-gate/feature-flag.env に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=v1 GREEN_IMPL=v2 と、起動引数と環境変数を記録するスタブ runner を指す BLUE_RUNNER / GREEN_RUNNER と、BLUE_JOB_MAP_CSV=./blue-jobs.csv が定義されている
    And feature flag に GREEN_JOB_MAP_CSV の行は無い
    And /etc/relay-gate/blue-job-map.csv も存在する
    When ジョブスケジューラが /etc/relay-gate とは別の作業ディレクトリ /work で relay-gate.sh JOB001 を実行する
    Then blue runner が --role blue --mode foreground で起動され、環境変数 BLUE_JOB_MAP_CSV=/etc/relay-gate/./blue-jobs.csv が設定されている
    And green runner が --role green --mode background で起動され、環境変数 GREEN_JOB_MAP_CSV=/etc/relay-gate/green-job-map.csv が設定されている
    And blue runner の環境変数 BLUE_JOB_MAP_CSV は /work/blue-jobs.csv でも /etc/relay-gate/blue-job-map.csv でもない

  Scenario: 値が空のジョブマップの場所のキーがある slot の runner は固定の名前のジョブマップで実行先を解決する(SPEC-004-01)
    Given 設定ファイル置き場が /etc/relay-gate で、/etc/relay-gate/feature-flag.env に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=v1 GREEN_IMPL=v2 と、標準の slot runner /opt/relay-gate/runners/standard-runner.sh を指す BLUE_RUNNER / GREEN_RUNNER と、値が空の行 `GREEN_JOB_MAP_CSV=` が定義されている
    And /etc/relay-gate/blue-job-map.csv に JOB001 の行があり、/etc/relay-gate/green-job-map.csv に行 `JOB001,,,/var/app/work,/opt/app/bin/green-job001.sh,[],60` がある(host と user が空のローカル実行の行)
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then green runner は環境変数 GREEN_JOB_MAP_CSV=/etc/relay-gate/green-job-map.csv を受け取って起動される(空の値は渡らない)
    And facade/<run_id>/execution-spec.json の slots.green は script=/opt/app/bin/green-job001.sh work_dir=/var/app/work hang_detect_limit_minutes=60 である(/etc/relay-gate/green-job-map.csv の JOB001 の行)
    And facade/<run_id>/green/stderr.log に "error: job map not found" で始まる行は無い

  Scenario: run_id はローカルタイムゾーンの時刻と job_id と 8 桁 hex で発行され成果物と管理 DB で同値である(SPEC-011-04)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background が定義されている
    And TZ=UTC で RELAY_GATE_NOW=2026-08-30T11:30:00Z が設定されている
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then 発行された run_id は正規表現 ^20260830T113000-JOB001-[0-9a-f]{8}$ に一致し、末尾に Z を含まない
    And 成果物ディレクトリ名 facade/<run_id>/ と parallel_runs.run_id は同じ値である

  Scenario: 確報クロスチェックを起動しない(SPEC-001-01)
    Given feature flag に確報クロスチェックの制御キーは存在しない
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then final-crosscheck-runner.sh は起動されない

  Scenario: 前のジョブの検証側が終わってから次の検証側を動かす(SPEC-018-01)
    Given 前のジョブの本番が終わってから次のジョブの本番が始まり、前のジョブの検証側がまだ動いている
    When 次のジョブの検証側を起動する
    Then 次の本番の結果は待たずに返り、次の検証側の実装は前の検証側が終わってから始まる

  Scenario: 本番が重なっていた実行の検証側は待たない(SPEC-018-01)
    Given 前のジョブの本番と次のジョブの本番が重なっており、前のジョブの検証側がまだ動いている
    When 次のジョブの検証側を起動する
    Then 次の検証側の実装は前の検証側を待たずに始まる

  Scenario: 順番の制御を切れば検証側は待たない(SPEC-018-01)
    Given 検証側の順番の制御を切った設定で、前のジョブの検証側がまだ動いている
    When 次のジョブの検証側を起動する
    Then 次の検証側の実装は前の検証側を待たずに始まる

  Scenario: 前の検証側が失敗しても依存の定義が無ければ動かす(SPEC-018-02)
    Given 前のジョブの検証側が失敗しており、依存の定義が無い
    When 次のジョブの検証側を起動する
    Then 次の検証側の実装は動き、成功しなかった前の実行が記録に残る

  Scenario: 前の検証側が失敗し依存の定義があれば動かさない(SPEC-018-02)
    Given 前のジョブの検証側が失敗しており、次のジョブの前として依存の定義に書いてある
    When 次のジョブの検証側を起動する
    Then 次の検証側の実装は動かず、理由が成果物に残り、見回りが検証の未開始として知らせる

  Scenario: 前の検証側が上限まで終わらず依存の定義があれば動かさない(SPEC-018-02)
    Given 前のジョブの検証側が待つ上限を過ぎても終わらず、次のジョブの前として依存の定義に書いてある
    When 次のジョブの検証側を起動する
    Then 次の検証側の実装は動かず、前が終わらなかったことが理由として残る
```

### 異常系

```gherkin
  Scenario: 両 slot foreground は入力検証で拒否する(SPEC-001-02)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=background が定義されている
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then 終了コード 2 で終了する
    And stderr に "error: foreground slot must be exactly one blue_mode=foreground green_mode=foreground" が出る
    And blue runner も green runner も起動されない
    And parallel_runs に行は作成されない

  Scenario: JOB_ID が無い起動は拒否する
    Given feature flag が正しく定義されている
    When ジョブスケジューラが relay-gate.sh を引数なしで実行する
    Then 終了コード 2 で終了する
    And stderr に "error: JOB_ID required" が出る
    And どの runner も起動されない

  Scenario: 未知の実行モードは拒否する
    Given feature flag に BLUE_MODE=parallel GREEN_MODE=background が定義されている
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then 終了コード 2 で終了する
    And stderr に "error: invalid value key=BLUE_MODE value=parallel" が出る
    And stderr の次行に "hint: use foreground, background or off" が出る
    And どの runner も起動されない

  Scenario: 設定の違反が 2 つあるときは検証コマンドの error 行の順で最初の違反の 1 行だけを出す
    Given /etc/relay-gate/feature-flag.env に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.3.1 BLUE_RUNNER=relative/blue-runner.sh と実行可能な runner を指す GREEN_RUNNER が定義され、GREEN_IMPL の行は無い
    And /etc/relay-gate/relative/blue-runner.sh は存在しない
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then 終了コード 2 で終了する
    And stderr は "error: file not executable key=BLUE_RUNNER path=/etc/relay-gate/relative/blue-runner.sh" の 1 行だけである
    And stderr に "error: option required option=GREEN_IMPL" で始まる行は出ない
    And blue runner も green runner も起動されない

  Scenario: RAPID_CROSSCHECK_MODE=background で管理 DB に接続できない
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background が定義されている
    And 管理 DB が停止している
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then blue と green の runner が起動される
    And ジョブスケジューラが受け取る標準出力・標準エラー・終了コードは blue のものと同一である
    And 速報クロスチェック runner は起動されず、次の見回りで kind=management-db-unavailable が 1 回だけ出る

  Scenario: background の runner の実体が無くても foreground は動く(SPEC-002-01)
    Given feature flag の GREEN_RUNNER が存在しないファイルを指し、blue は foreground で正しく設定されている
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then blue の結果がそのまま返る
    And 異常の一覧に kind=verification-not-started の行が残る

  Scenario: 渡された run_id で本番と検証を別々に動かす(SPEC-011-04)
    Given 起動スクリプトが run_id=20260830T113000-JOB001-3f9a1c2e を発行した
    When facade.sh --run-id 20260830T113000-JOB001-3f9a1c2e --only foreground JOB001 と、facade.sh --run-id 20260830T113000-JOB001-3f9a1c2e --only background JOB001 を別々のコンテナで起動する
    Then 同じ facade/20260830T113000-JOB001-3f9a1c2e/ の下に blue と green の成果物が残る

  Scenario: 同じジョブが実行中でも起動する(SPEC-017-01)
    Given relay-gate.sh JOB001 20260830 の foreground が実行中である
    When relay-gate.sh JOB001 20260830 をもう一度実行する
    Then 新しい run_id で実装が起動され、終了コードは 2 つ目の実装の終了コードである

  Scenario: TERM を受けた facade は処理を止める(SPEC-010-03)
    Given コンテナを使わない構成で relay-gate.sh JOB001 が動いており、blue(foreground)と green(background)の実装が実行中で、RAPID_CROSSCHECK_MODE=background である
    When 呼び出し元が relay-gate.sh のプロセスに TERM を送る
    Then blue と green の実装のプロセスグループが止まり、facade/<run_id>/blue/ と facade/<run_id>/green/ に aborted.txt が残る
    And 検証の受け持ちは parallel_runs と foreground の slot_executions を ABORTED にし、完了通知を送らない
    And relay-gate.sh は終了コード 6 で終わり、標準エラーの最後の行が "relay-gate: status=aborted" で始まる

  Scenario: INT を受けた facade も処理を止めて 6 で終わる
    Given 端末から relay-gate.sh JOB001 を実行し、foreground の実装が実行中である
    When 端末から INT を送る
    Then 実装のプロセスグループが止まり、relay-gate.sh は終了コード 6 で終わり、標準エラーの最後の行が "relay-gate: status=aborted" で始まる

  Scenario: 管理 DB が応答しないまま止まっていても本番の結果を返す
    Given RAPID_CROSSCHECK_MODE=background で、管理 DB は接続を受け付けるが応答を返さない
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then 標準出力・標準エラー・終了コードは blue のものと同一で、facade は blue の終了後 10 秒以内に終わる
    And 検証の受け持ちは COMPLETION_NOTICE_LIMIT_SEC で登録を打ち切り、green を起動し、comparison-skipped.txt を残す

  Scenario: 成果物の置き場に書けなくても本番は動く
    Given RELAY_GATE_ARTIFACT_ROOT が書き込みできない
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then blue の実装が 1 回動き、標準出力と終了コードは blue のものと同一である
    And 標準エラーに "warn: artifact root is not writable; foreground runs without records path:" で始まる行が 1 行出て、green は起動されない

  Scenario: 端末から起動した本番は、端末が切断されても最後まで動く
    Given 運用者が端末から relay-gate.sh JOB001 をコンテナなしで起動し、blue の実装が実行中である
    When 端末が切断され、relay-gate.sh・facade・runner へ HUP が届く
    Then blue の実装は最後まで 1 回だけ動き、blue の exitcode.txt に実装の終了コードが公開される
```

> Scenario「設定の違反が 2 つあるときは検証コマンドの error 行の順で最初の違反の 1 行だけを出す」は、CLI 契約 `commands` の `facade.sh` の `config_violation_report`(違反が 2 つ以上あるときに出す 1 行の選び方)を判定する。USDM の受け入れ条件には現れない細部のため、「関連 USDM」表には載せない。

## ティア別仕様

- [facade / slot runner ティア](tier-facade.md)

### 統合契約

- [CLI コマンド契約](../../../_cross-cutting/api/cli-command-contract.yaml)(`facade.sh` を defines)
- [AsyncAPI Spec](../../../_cross-cutting/api/asyncapi.yaml)(この UC は publish / subscribe しない)
- 後続 UC: [ジョブマップで JOB_ID から実行先を解決する](../ジョブマップで%20JOB_ID%20から実行先を解決する/spec.md) / [foreground slot の結果をジョブスケジューラへ中継する](../foreground%20slot%20の結果をジョブスケジューラへ中継する/spec.md)
