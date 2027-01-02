# foreground slot の結果をジョブスケジューラへ中継する - facade / slot runner ティア仕様

## 変更概要

`facade.sh` の中継フェーズ: presentation(無加工中継)、usecase(完備確認 → 中継)、repository(Runner Result 参照)を新規実装する。UC「slot 実行モードを選択して runner を起動する」の `wait` 完了後に続けて実行される。

## コマンド契約

### facade.sh(中継フェーズ)

- **書式**: `facade.sh JOB_ID [PARAM...]`(前 UC と同一プロセス)
- **アクセス権**: 入口の relay-gate.sh、またはコンテナの番人(ジョブスケジューラの業務ジョブ定義は relay-gate.sh を起動する)

#### 引数・オプション

前 UC と同じ。中継フェーズ固有の引数は無い。

- **stdin**: なし

## 出力契約

ui-design.md「適用範囲と適用外」のとおり、この経路は **出力規約の適用外(無加工)**。

- **stdout**: `facade/<run_id>/<fg_role>/stdout.log` の全バイト。先頭・末尾に何も付けない。改行の有無もファイルどおり
- **stderr**: `facade/<run_id>/<fg_role>/stderr.log` の全バイト。relay-gate 自身の行は、中継の前の `warn:`(成果物の置き場に書けないときの 1 行)と、relay-gate の都合で終わるときの最後の状態行。完備違反時の標準エラー 2 行は下表のとおり。
- **終了コード**:

| コード | 意味 | 条件 |
|-------|------|------|
| exitcode.txt の値(0〜255) | foreground の結果をそのまま | 3 ファイル完備 |
| 6(状態行あり) | 結果不明 / 停止未確認 / 中断(どれかは標準エラーの最後の状態行の status で区別) | runner がこの値で終わった。stderr の最後に状態の 1 行(契約 `shared_rules.operator_status_line`)を出す。シグナルで消えた runner の終了コードを実装の記録から確かめられないときも結果不明とする。状態行を出すかは outcome.txt と aborted.txt で決め、終了コードの値では決めない |
| 6 | 実行エラー(relay-gate 自身) | 結果の確定処理後に exitcode.txt が無いか数値 1 行でない / stdout.log・stderr.log が通常ファイルでないか読めない。中継を行わず、stderr に `error: foreground runner result incomplete run_id=... role=...` と、次行に `artifact_dir: <path>` の 2 行。この stderr 出力は relay-gate 自身のエラーであり中継内容ではない |

- **管理 DB の更新**: 中継フェーズでは行わない。parallel_runs の COMPLETED への更新は、検証の受け持ちが `relayed.txt` で中継の成功を確かめてから行う。更新に失敗しても facade の終了コードに反映しない

## UC ロジック

- **バリデーション**: `exitcode.txt` に `^[0-9]+$` かつ 0〜255 の数値 1 行だけがあり(末尾改行は省略可)、`stdout.log` と `stderr.log` は通常ファイルで読み取れることを確かめる。終了コードを残さず runner がシグナルで消えたか、実装の記録があるときは契約 `shared_rules.result_settlement`(終了コードの記録があれば公開してその値、分からなければ結果不明の 6)。置き場に書けずに公開できなかったときは、保存できた分の `.tmp` を中継し、終了コードは impl-exitcode.txt、それも無ければ runner の終了コードとする(契約 `shared_rules.unwritable_artifact_root.during_run`)。記録なしの実行では中継せず、runner の終了コードをそのまま返す
- **確認プロンプト**: なし
- **冪等性**: 中継は 1 回。終えたら received.txt を残す(relay-gate.sh から呼ばれたときは relay-gate.sh が残す)。番人は、facade の代わりに中継しない
- **エラーハンドリング**: 中継前の relay-gate エラー(完備違反)は ui-design.md の 4 分類に従い終了コード 6。中継開始後(stdout を流し始めた後)の read エラーは実行ログに ERROR を残し、終了コードは exitcode.txt の値を維持する(部分的に流れた出力を取り消せないため。仮採用)。標準出力・標準エラーの受け取り手が閉じていて中継の書き込みに失敗したときも、終了コードは exitcode.txt の値を返し、出力は成果物の stdout.log / stderr.log に残す(2026-12-29 利用者決定)
- **中継の実装方針**: `cat stdout.log >&1`、`cat stderr.log >&2` の順に流し、検証済みの終了コードを返す。バッファリングの変換・文字コード変換・改行変換をしない。大きなファイルもメモリに読み込まず流す
- **クラッシュ耐性**:
  - 中継中に facade が落ちた場合: 入口の relay-gate.sh(コンテナでは番人も)が本番の終わりを待ち、本番の終了コードを返す。出力は出し直さず、成果物の場所を標準エラーに 1 行出す。relay-gate.sh 自身が消えたときは received.txt が無いため、見回りが「受け取り手が消えた」として知らせる
- **実行ログ**: `relay started run_id=... role=blue exit_code=0 stdout_bytes=... stderr_bytes=...` / `relay finished run_id=... duration_ms=...`。検証の受け持ちが同じファイルに残す行: `INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=...`(off 以外)/ `ERROR management db update failed table=parallel_runs run_id=...`(COMPLETED UPDATE 失敗。終了コードは変えない)
- **実行ログの行形式**: `_cross-cutting/ux-ui/ui-design.md` のログ行形式 `{script} {run_id} {ローカル出力日時} {LEVEL} {message}` に従う。情報「実行ログ」の属性「出力日時」はこの ローカル時刻列に対応する

## 設定契約

追加の設定は無い。

## データモデル変更

### parallel_runs(RAPID_CROSSCHECK_MODE が off 以外のみ。ジョブキュー兼管理 DB は relay-gate 内部のデータストア)

| カラム | 型 | 説明 | 変更種別 |
|--------|---|------|---------|
| status | string | RUNNING → COMPLETED(検証の受け持ちが更新) | 追加 |
| completed_at | datetime | 検証の受け持ちが中継の成功を確かめた日時(ローカル時刻) | 追加 |

### ファイル(読み込み)

| ファイル | 説明 |
|---|---|
| `facade/<run_id>/<fg_role>/stdout.log` | 標準出力へ |
| `facade/<run_id>/<fg_role>/stderr.log` | 標準エラーへ |
| `facade/<run_id>/<fg_role>/exitcode.txt` | 終了コードへ |
| `facade/<run_id>/<fg_role>/outcome.txt` / `aborted.txt` | 状態行を出すかどうか |
| `facade/<run_id>/<fg_role>/impl-process.txt` / `impl-exitcode.txt` | runner が消えたときの結果の確認 |

## ビジネスルール

- ジョブスケジューラへ返す標準出力・標準エラー・終了コードは foreground の 3 ファイルをそのまま中継したもの。background と速報の結果は反映しない。並行稼働実行の COMPLETED への更新は検証の受け持ちが行う(条件: ジョブスケジューラ応答の決定)
- 速報の exitcode や失敗を業務ジョブの結果として返さない(条件: 速報結果の位置付け)
- 応答は CLI の 3 チャネルだけ(条件: CLI による提示)
- 中継フェーズは管理 DB に触れない。parallel_runs の更新は検証の受け持ちが、RAPID_CROSSCHECK_MODE が foreground / background のときだけ行う(条件: 速報クロスチェック有効判定)

## ティア完了条件(BDD)

```gherkin
Feature: foreground slot の結果をジョブスケジューラへ中継する - facade / slot runner ティア

  Scenario: facade_sh は stdout.log / stderr.log / exitcode.txt をバイト単位で無加工中継する
    Given スタブ runner が blue/stdout.log に "line1\nline2"(末尾改行なし)、stderr.log に "e1\n"、exitcode.txt に "3\n" を書いて終了コード 3 で終了する
    And feature-flag.env に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off がある
    When `facade.sh JOB001` を実行し stdout と stderr をそれぞれファイルに保存する
    Then 終了コード 3 で終了する
    And 保存した stdout は blue/stdout.log と cmp で一致する
    And 保存した stderr は blue/stderr.log と cmp で一致する

  Scenario: facade_sh はバイナリを含む stdout.log を変換しない
    Given スタブ runner が blue/stdout.log に 0x00 と 0xFF を含む 1 MB のデータを書く
    When `facade.sh JOB001` を実行する
    Then 保存した stdout の sha256 は blue/stdout.log と一致する

  Scenario: facade_sh は exitcode.txt が無いと終了コード 6 で終了する
    Given スタブ runner が blue/started-at.txt だけを書いて終了コード 1 で終了する
    When `facade.sh JOB001` を実行する
    Then 終了コード 6 で stderr に "error: foreground runner result incomplete run_id=<run_id> role=blue" が出る

  Scenario: facade_sh は exitcode.txt が無く結果を確かめられないと結果不明の 6 で終了する
    Given スタブ runner が blue/started-at.txt だけを書いてシグナルで消える
    When `facade.sh JOB001` を実行する
    Then 終了コード 6 で、stderr の最後の行が "relay-gate: status=result-unknown rerun=check run_id=<run_id>" で始まる

  Scenario: 検証の受け持ちは foreground の終了後に parallel_runs を COMPLETED にする
    Given 管理 DB が起動しており feature-flag.env に RAPID_CROSSCHECK_MODE=background がある
    When `facade.sh JOB001` を実行し、検証の受け持ちの終了を待つ
    Then parallel_runs の run_id の行は status=COMPLETED で completed_at が設定されている
    And 実行ログに "parallel_run status changed from=RUNNING to=COMPLETED" が出る

  Scenario: facade_sh は parallel_runs の更新に失敗しても exitcode.txt の値で終了する
    Given RAPID_CROSSCHECK_MODE=background で、中継後に管理 DB が停止している
    And スタブ runner は exitcode.txt に 0 を書く
    When `facade.sh JOB001` を実行する
    Then 終了コード 0 で終了し、実行ログに "ERROR management db update failed table=parallel_runs run_id=<run_id>" が出る

  Scenario: facade_sh は実装が 6 を返しただけなら(outcome.txt が無ければ)状態行を出さない
    Given スタブ runner が blue/stderr.log に "e1\n"、exitcode.txt に 6 を書き、outcome.txt は書かない
    When `facade.sh JOB001` を実行する
    Then 終了コード 6 で終了し、保存した stderr は blue/stderr.log と cmp で一致する

  Scenario: facade_sh は結果を公開できなかったとき、保存できた分と実装の終了コードを返す
    Given 成果物の置き場は、スタブ runner が blue/stdout.log.tmp に "part" を書いたあとで書き込みできなくなり、スタブ runner は exitcode.txt を公開できずに終了コード 4 で終わる
    When `facade.sh JOB001` を実行する
    Then 終了コード 4 で、stdout は "part"、stderr は "warn: runner result is not saved; output may be incomplete path:" で始まる 1 行である

  Scenario Outline: facade_sh は relay-gate の都合のどの終わり方でも終了コード 6 と状態行で知らせる
    Given foreground のスタブ runner が outcome.txt に <状態>、exitcode.txt に 6 を書いて終わる
    When `facade.sh JOB001` を実行する
    Then 終了コード 6 で終了し、stderr の最後の行が "relay-gate: status=<状態> rerun=<再実行>" で始まる
    Examples:
      | 状態 | 再実行 |
      | result-unknown | check |
      | stop-unconfirmed | check |

  Scenario: facade_sh は実装の終了コードを変換せずに返す
    Given スタブ runner が exitcode.txt に 10 を書き、outcome.txt は書かない
    When `facade.sh JOB001` を実行する
    Then 終了コード 10 で終了し、状態行は出ない
```
