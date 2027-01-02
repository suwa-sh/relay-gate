# foreground slot の結果をジョブスケジューラへ中継する

## 概要

facade が foreground slot の終了を待ったのち、その `stdout.log` を標準出力へ、`stderr.log` を標準エラーへ、`exitcode.txt` の値を終了コードとして、装飾・プレフィックス・追記を一切付けずにジョブスケジューラへ中継する。background slot の完了や速報クロスチェックの結果は応答に含めず待機もしない。中継は管理 DB に触れない。`RAPID_CROSSCHECK_MODE` が off 以外(foreground / background)のときは、切り離した検証の受け持ちが foreground の終了を確かめて parallel_run を RUNNING → COMPLETED にする(facade が起動した run のみ。foreground slot を持たないリラン由来 run の COMPLETED は slot runner / 速報クロスチェック worker が担う)。

## データフロー

```mermaid
graph LR
  subgraph FACADE["tier-facade"]
    U["usecase\nRelayForegroundResultCommand"]
    V["usecase\nRunVerificationCommand(検証の受け持ち)"]
    D["domain\nParallelRun(RUNNING → COMPLETED)"]
    R1["repository\nRunnerResultRepository(foreground の 3 ファイル読み込み)"]
    R2["repository\nParallelRunRepository"]
    P["presentation\nSchedulerResponse(stdout / stderr / 終了コード)"]
    G["gateway\nRdbClientAdapter"]
    U --> R1
    V -->|"function 呼び出し"| D
    V --> R2
    R2 --> G
    U -->|"function 呼び出し"| P
  end
  subgraph FS["FS(成果物ディレクトリ)"]
    ART[("facade/run_id/fg_role/\nstdout.log stderr.log exitcode.txt")]
  end
  subgraph RDB["RDB(ジョブキュー兼管理 DB。relay-gate 内部データストア)"]
    PR[("parallel_runs\nstatus=RUNNING → COMPLETED")]
  end
  subgraph SCHED["ジョブスケジューラ"]
    JOB["業務ジョブの実行結果\n標準出力 / 標準エラー / 終了コード"]
  end
  R1 -->|"ファイル読み込み"| ART
  ART -->|"relayed.txt で中継成功を確かめる"| V
  G -->|"SQL UPDATE(off 以外のみ)"| PR
  P -->|"無加工中継"| JOB
```

| レイヤー | データモデル | 変換内容 |
|---------|------------|---------|
| usecase | RelayForegroundResultCommand | foreground の `wait` 完了 → 3 ファイル完備確認(exitcode.txt が無ければ、手元の実装の終わりを待って確かめる)→ presentation へ中継依頼 → received.txt |
| usecase(検証の受け持ち) | RunVerificationCommand | foreground の中継成功を relayed.txt で確かめる → (off 以外) COMPLETED 更新。失敗は実行ログに残し、応答を変えない |
| repository | RunnerResultRepository | `exitcode.txt` が 0〜255 の数値 1 行であり、両ログが読み取れる通常ファイルなら、ログのパスと終了コードを返す。ログ本文は presentation が流す |
| presentation | SchedulerResponse | `cat stdout.log` → fd1、`cat stderr.log` → fd2、検証済みの終了コードを返す。変換なし。relay-gate の都合で終わるときだけ、最後に状態の 1 行を fd2 へ足す |
| domain | ParallelRun | RUNNING → COMPLETED の遷移可否 |
| gateway | RdbClientAdapter | 条件付き UPDATE |

## 処理フロー

```mermaid
sequenceDiagram
  actor Sched as ジョブスケジューラ
  box rgb(240,255,240) tier-facade
    participant Pres as presentation(facade.sh)
    participant UC as usecase
    participant Ver as usecase(検証の受け持ち)
    participant Dom as domain
    participant Repo as repository
    participant GW as gateway
  end
  participant FS as FS(成果物)
  participant DB as RDB(parallel_runs)

  UC->>UC: foreground の PID を wait(前 UC から継続)
  UC->>Repo: foreground の Runner Result を取得
  Repo->>FS: facade/<run_id>/<fg_role>/exitcode.txt の存在確認
  opt exitcode.txt が無いまま runner が消えた(結果不明の判定)
    UC->>FS: SSH ならすぐに結果不明。手元なら running.lock が外れるのを待ち、impl-exitcode.txt を読む
    FS-->>UC: 終了コードの記録がある → その値 / 無い → 結果不明
    UC->>FS: 終了コードの記録があれば、stdout.log / stderr.log を確定名にし、exitcode.txt を公開する
  end
  alt Runner Result 完備条件: 終了コードが有効で両ログが読み取れる通常ファイル
    FS-->>Repo: 3 ファイルのパス + exit_code
    Repo-->>UC: RunnerResult
    UC->>Pres: 中継
    Pres->>Sched: stdout.log → 標準出力(無加工)
    Pres->>Sched: stderr.log → 標準エラー(無加工)
    opt relay-gate の都合で終わる(outcome.txt がある、中断)
      Pres->>Sched: stderr の最後に状態の 1 行 "relay-gate: status=..."
    end
    opt 両ログの中継に成功し、速報比較が有効
      UC->>FS: relayed.txt
    end
    UC->>FS: received.txt(relay-gate.sh から呼ばれたときは relay-gate.sh が残す)
    Pres-->>Sched: 終了コード = exitcode.txt の値
  else 置き場に書けず、3 ファイルを公開できなかった
    Pres-->>Sched: 保存できた分の出力を中継し、stderr に "warn: runner result is not saved" で始まる 1 行、終了コードは実装の値
  else 結果を確定する処理で有効な終了コードの記録が見つからない
    UC->>FS: outcome.txt に result-unknown、exitcode.txt に 6
    Pres-->>Sched: 残っている出力を中継し、stderr の最後に "relay-gate: status=result-unknown rerun=check run_id=..."、終了コード 6
  else exitcode.txt が無いか不正 / 両ログが読める通常ファイルとしてそろわない
    Pres-->>Sched: stderr "error: foreground runner result incomplete run_id=... role=..." + 次行 "artifact_dir: ..."、終了コード 6
  end
  opt 速報比較が有効で foreground の中継が成功した場合(応答とは別に進む)
    Ver->>FS: relayed.txt で foreground の中継成功を確かめる
    Ver->>Dom: RUNNING → COMPLETED
    Ver->>Repo: parallel_run を COMPLETED に
    Repo->>GW: RDB
    GW->>DB: UPDATE parallel_runs SET status='COMPLETED', completed_at=now WHERE run_id=? AND status='RUNNING'
  end
  Note over Sched,DB: background slot と速報クロスチェックは待たない・応答に含めない
```

## バリエーション一覧

| バリエーション名 | 値 | 処理内容 | 適用 tier | 適用箇所 |
|----------------|---|---------|----------|---------|
| slot 実行モード | foreground | この slot の 3 ファイルだけを中継する | tier-facade | usecase `relay_foreground_result` |
| slot 実行モード | background | 待機しない。応答に含めない | tier-facade | usecase `relay_foreground_result` |
| Runner Result 成果物種別 | stdout.log | 標準出力へ無加工 | tier-facade | presentation `relay_stdout` |
| Runner Result 成果物種別 | stderr.log | 標準エラーへ無加工 | tier-facade | presentation `relay_stderr` |
| Runner Result 成果物種別 | exitcode.txt | 終了コードへ | tier-facade | presentation `relay_exit_code` |
| Runner Result 成果物種別 | started-at.txt | 中継しない | tier-facade | — |
| 速報クロスチェックモード | foreground | background と同じ。検証の受け持ちが、foreground の中継の成功後に parallel_runs を COMPLETED にする | tier-facade | repository `parallel_run_repo` |
| 速報クロスチェックモード | background | 検証の受け持ちが、foreground の中継の成功後に parallel_runs を COMPLETED にする | tier-facade | repository `parallel_run_repo` |
| 速報クロスチェックモード | off | 管理 DB に触れない(parallel_run は存在しない) | tier-facade | usecase `relay_foreground_result` |
| ジョブスケジューラ起動ジョブ種別 | 業務ジョブ(facade) | 応答先 | tier-facade | presentation |

## 分岐条件一覧

| 条件名 | 判定ルール | 適用 tier | 適用箇所 | BDD Scenario |
|--------|----------|----------|---------|-------------|
| ジョブスケジューラ応答の決定 | 標準出力 = foreground の stdout.log、標準エラー = stderr.log、終了コード = exitcode.txt。バイト単位で同一。background と速報の結果は反映しない。relay-gate の都合で終わったとき(outcome.txt がある、中断、foreground を起動した後の relay-gate 自身のエラー)だけ、標準エラーの最後に状態行を 1 行足す。終了コードの値では判断しない。成果物の置き場に書けないときだけ、中継の前に `warn:` を 1 行出す。中継を終えたら received.txt を残す(relay-gate.sh から呼ばれたときは relay-gate.sh が残す)。並行稼働実行の COMPLETED への更新は、応答を待たせないように検証の受け持ちが行う | tier-facade | presentation `relay_*` / usecase `relay_foreground_result` | foreground の 3 ファイルをそのまま中継する(SPEC-002-02) / 実装が relay-gate の値と同じ終了コードを返しても状態行を出さない |
| 速報結果の位置付け | 速報比較の状態・exitcode を応答に混ぜない。速報が失敗しても応答は変わらない | tier-facade | usecase `relay_foreground_result` | 速報クロスチェックが失敗しても応答は変わらない(SPEC-005-05) |
| CLI による提示 | 応答は stdout / stderr / 終了コードだけ。UI・追加の連携データは無い | tier-facade | presentation | foreground の 3 ファイルをそのまま中継する |
| 速報クロスチェック有効判定 | RAPID_CROSSCHECK_MODE が foreground / background のときだけ、検証の受け持ちが parallel_runs を更新。中継は管理 DB に触れない | tier-facade | usecase `run_verification` | 中継完了で parallel_run を COMPLETED にする(SPEC-011-01) |
| Runner Result 完備条件 | exitcode.txt が無く、runner がシグナルで消えたか実装の記録があるときは結果の確定を試みる。SSH の実行ならすぐに結果不明とする。手元の実行なら実装の終わりを待ち、終了コードの記録があれば出力と終了コードを公開してその値を返し、無ければ結果不明(契約 `shared_rules.result_settlement`)。置き場に書けずに公開できなかったときは、保存できた分の出力と実装の終了コードを返す(契約 `shared_rules.unwritable_artifact_root`)。通常の中継には、0〜255 の数値 1 行の exitcode.txt と読み取れる通常ファイルの stdout.log・stderr.log が必要。そろわなければ中継せず、標準エラー 2 行と終了コード 6 を返す(契約 `shared_rules.runner_result_incomplete`) | tier-facade | repository `runner_result_repo` | runner が消えて結果を確かめられない場合は結果不明で終える / runner が消えても実装の結果を返す |

## 計算ルール一覧

| 計算名 | 入力情報 | 計算式/ロジック | 出力情報 | 適用 tier |
|--------|---------|---------------|---------|----------|
| 終了コード | exitcode.txt | 0〜255 の十進数 1 行を読み、末尾の改行は省略可。規則に合わなければ完備違反として終了コード 6 | 終了コード | tier-facade |
| 中継順序 | stdout.log、stderr.log | stdout を先に全量、次に stderr を全量(インターリーブは再現しない。仮採用) | 標準出力 / 標準エラー | tier-facade |

## 状態遷移一覧

| 状態モデル | 遷移元 | 遷移先 | トリガー | 事前条件 | 事後処理 | 適用 tier |
|-----------|--------|--------|---------|---------|---------|----------|
| 並行稼働実行 | RUNNING | COMPLETED | 検証の受け持ちが `relayed.txt` で foreground の中継成功を確かめた | RAPID_CROSSCHECK_MODE が off 以外、parallel_runs.status=RUNNING、facade が起動した run(parent_run_id=null) | completed_at を設定。background / 速報の完了は待たない。リラン由来 run(foreground slot なし)の同遷移は UC「実装スクリプトを実行して Runner Result を出力する」/「比較ツールでジョブ単位比較を実行して結果を登録する」が担う | tier-facade |

## 関連 RDRA モデル

| モデル種別 | 要素名 | 関連 |
|-----------|--------|------|
| 業務 | 実装切替業務 | この UC が属する業務 |
| BUC | 実装切替ジョブ実行フロー | この UC を含む BUC |
| アクター | 運用者 | 受益者 |
| 情報 | Runner Result | 中継元 |
| 情報 | ジョブスケジューラ応答 | 中継先(属性: run_id / 標準出力 / 標準エラー / 終了コード。応答は時刻を持たず、実行日時の履歴はジョブスケジューラの責務) |
| 情報 | 並行稼働実行(parallel_run) | COMPLETED 更新 |
| 情報 | slot 実行 | foreground slot の特定 |
| 条件 | ジョブスケジューラ応答の決定 / 速報結果の位置付け / CLI による提示 / 速報クロスチェック有効判定 / Runner Result 完備条件 / 結果不明の判定 | 分岐条件一覧を参照 |
| バリエーション | slot 実行モード / Runner Result 成果物種別 / 速報クロスチェックモード(foreground / background / off)/ ジョブスケジューラ起動ジョブ種別 | バリエーション一覧を参照 |
| 画面 | facade 応答出力(→ CLI 出力) | stdout / stderr / 終了コード |
| イベント | foreground 結果の無加工中継 | 応答 |
| 外部システム | ジョブスケジューラ | 応答先 |
| 内部データストア | ジョブキュー兼管理 DB(RDB) | RAPID_CROSSCHECK_MODE が off 以外のときの更新先(relay-gate 内部の構成要素) |
| 状態 | 並行稼働実行 | 状態遷移一覧を参照 |

## 関連 USDM

| REQ ID | SPEC ID | 対応 BDD Scenario |
|---|---|---|
| REQ-002 | SPEC-002-02 | foreground の 3 ファイルをそのまま中継する(SPEC-002-02) / 速報クロスチェックが失敗しても応答は変わらない(SPEC-005-05) |
| REQ-005 | SPEC-005-05 | 速報クロスチェックが失敗しても応答は変わらない(SPEC-005-05) |
| REQ-011 | SPEC-011-01 | 中継完了で parallel_run を COMPLETED にする(SPEC-011-01) |
| REQ-012 | SPEC-012-01 | foreground の 3 ファイルをそのまま中継する(SPEC-002-02) |

> 機械可読の正本は `spec-event.yaml` の `use_cases[].usdm`(本表と同内容)。「対応 BDD Scenario」列は本 UC の `Scenario:` 名(接尾の SPEC ID を含む完全名)を「 / 」で区切って列挙し、Scenario 名以外の補足は「※」以降に置く。区切りは人が読む用で、Scenario 名自体に「 / 」を含むものがあるため機械分割には使わず、機械照合は `spec-event.yaml` の `scenarios[]` を使う。

## E2E 完了条件(BDD)

### 正常系

```gherkin
Feature: foreground slot の結果をジョブスケジューラへ中継する

  Scenario: foreground の 3 ファイルをそのまま中継する(SPEC-002-02)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background がある
    And blue の実装は stdout に "processed 120 rows" を、stderr に "warn: skipped 2 rows" を出し終了コード 0 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then ジョブスケジューラが受け取る標準出力は "processed 120 rows" とバイト単位で同一である
    And 標準エラーは "warn: skipped 2 rows" とバイト単位で同一である
    And 終了コードは 0 である
    And 標準出力・標準エラーに run_id や relay-gate の文字列は含まれない

  Scenario: 非 0 の exitcode.txt をそのまま終了コードにする
    Given blue の実装は終了コード 4 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then ジョブスケジューラが受け取る終了コードは 4 である
    And 標準エラーは blue の stderr.log とバイト単位で同一で、"relay-gate:" で始まる行は無い

  Scenario: 実装が relay-gate の値と同じ終了コードを返しても状態行を出さない
    Given blue の実装は stderr に "business error" を出し、1 回目は終了コード 6、2 回目は 3 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を 2 回続けて実行する
    Then 受け取る終了コードは 6 と 3 で、標準エラーはどちらも "business error" とバイト単位で同一である
    And 2 回目の実装も起動される(1 回目はもう動いていない)

  Scenario: 速報クロスチェックが失敗しても応答は変わらない(SPEC-005-05)
    Given BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background で blue は終了コード 0、green は終了コード 1 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then ジョブスケジューラが受け取る終了コードは 0 であり、標準出力・標準エラーは blue の stdout.log / stderr.log と同一である

  Scenario: background の完了を待たずに応答する
    Given BLUE_MODE=foreground GREEN_MODE=background で blue は 5 秒、green は 600 秒で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then facade は blue 終了後 10 秒以内に応答し、その時点で green は実行中である

  Scenario: 中継完了で parallel_run を COMPLETED にする(SPEC-011-01)
    Given RAPID_CROSSCHECK_MODE=background で parallel_runs の run_id が RUNNING である
    When facade が foreground の 3 ファイルを中継し終え、検証の受け持ちが foreground の終了を確かめる
    Then parallel_runs の該当行は status=COMPLETED で completed_at が設定されている
    And green(background)がまだ実行中でも COMPLETED である

  Scenario: RAPID_CROSSCHECK_MODE=off では中継後に管理 DB へ触れない
    Given RAPID_CROSSCHECK_MODE=off である
    When facade が foreground の 3 ファイルを中継し終える
    Then 管理 DB への接続は発生しない
```

### 異常系

```gherkin
  Scenario: runner が消えて結果を確かめられない場合は結果不明で終える
    Given blue runner が exitcode.txt を書く前に異常終了し、実装も動いておらず、終了コードの記録も無い
    When facade の wait が戻る
    Then facade は終了コード 6 で終了する
    And 標準エラーの最後の行が "relay-gate: status=result-unknown rerun=check run_id=<run_id>" で始まる
    And RAPID_CROSSCHECK_MODE=background の parallel_runs は COMPLETED になる(foreground の slot 実行は、中止まで RUNNING とみなす)

  Scenario: runner が消えても実装の結果を返す
    Given blue の実装が手元で実行中で、あと 5 秒で標準出力に "done" を書いて終了コード 0 で終わる
    When blue runner だけを強制終了する
    Then 標準出力が "done"、終了コードが 0 で、facade/<run_id>/blue/exitcode.txt に 0 がある
    And 標準エラーに "relay-gate:" で始まる行は無い
```

## ティア別仕様

- [facade / slot runner ティア](tier-facade.md)

### 統合契約

- [CLI コマンド契約](../../../_cross-cutting/api/cli-command-contract.yaml)(`facade.sh` の出力契約を defines)
- [AsyncAPI Spec](../../../_cross-cutting/api/asyncapi.yaml)(この UC は publish / subscribe しない)
- 運用者視点: [業務ジョブの実行結果を確認する](../業務ジョブの実行結果を確認する/spec.md)
