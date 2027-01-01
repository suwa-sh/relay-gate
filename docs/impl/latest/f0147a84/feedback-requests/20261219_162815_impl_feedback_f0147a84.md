---
schema_version: distillery.feedback-request/v1
feedback_id: 20261219_162815_impl_feedback_f0147a84
created_at: 2026-12-19T16:28:15+09:00
source: distillery-impl
uc_id: f0147a84
---

# 実装からの変更要求

## CR-f0147a84-001: 結果がそろわないときの標準エラーについて、CLI コマンド契約と出力規約の文面を、中継の機能の仕様にそろえる

- severity: spec-gap
- related_ids: [SPEC-002-02, REQ-002]
- related_files: [docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml, docs/specs/latest/_cross-cutting/ux-ui/ui-design.md, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/slot 実行モードを選択して runner を起動する/_api-summary.yaml, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/tier-facade.md]

### 観測した事実

`facade.sh` の「中継」の部分(foreground の runner が終わった後に、結果の 3 ファイル `stdout.log` / `stderr.log` / `exitcode.txt` をジョブスケジューラへそのまま返す部分)を実装した。

結果の 3 ファイルがそろわないときの標準エラーについて、仕様の 3 か所の文面が食い違っていた。

| 場所 | 文面 | 結果がそろわないときに標準エラーへ出すもの |
|---|---|---|
| 機能「foreground slot の結果をジョブスケジューラへ中継する」の仕様(出力契約の終了コード 6、処理フロー) | `error: foreground runner result incomplete run_id=... role=...` と、次の行に `artifact_dir: <path>` の 2 行。relay-gate 自身のエラーであり中継内容ではない | 2 行 |
| CLI コマンド契約の `facade.sh` の標準エラー | 中継に至る前の relay-gate 自身の検証・実行エラーのみ `error:` 1 行(+ `hint:` 1 行)。foreground 起動後は stderr を汚さない | 何も出さない、と読める |
| 出力規約のエラーの書式 | `error:` を 1 行、続けて `hint:` を 1 行(対処が明確な場合のみ)。例外は 3 つ(設定ファイルの入力違反、ハング検知、ハウスキープ) | `error:` 1 行だけ、と読める(`artifact_dir:` の行は書式にも例外にも無い) |

- 結果がそろっているかどうかは、foreground の runner が終わった後にしか分からない。このエラーは必ず「foreground 起動後」に出る
- 前の機能「slot 実行モードを選択して runner を起動する」の実装は、CLI コマンド契約の文面に従い、結果がそろわないとき標準エラーへ何も出していなかった(終了コード 6 と実行ログだけ)。前の機能のコマンド要約にも「foreground 起動後は stderr を汚さない」と書かれている
- 今回の実装は、中継の機能の仕様に合わせて 2 行を出す。前の機能の単体テスト 1 件を、2 行を期待する形へ直した
- 終了コード 6 になる条件も、場所によって範囲が違う

| 場所 | 終了コード 6 になる条件 |
|---|---|
| 中継の機能の仕様 | `exitcode.txt` が無い / 数値 1 行でない / `stdout.log`・`stderr.log` が読めない |
| CLI コマンド契約の `facade.sh` の終了コード 6 と、Runner Result がそろわない場合の共通規則 | foreground の `exitcode.txt` が無い・非数値(`stdout.log`・`stderr.log` が読めない場合の記載が無い) |

### 現在の仕様と問題

問題は、同じ場面について仕様同士が違うことを書いている点である。

- CLI コマンド契約だけを読むと、「foreground を起動した後は、relay-gate は標準エラーへ何も出さない」と読める。実際に前の機能はそのとおりに作られ、結果がそろわない原因がジョブスケジューラの画面から分からなかった
- 中継の機能の仕様は、同じ場面で 2 行を出すと定めている。実装は 1 つしか選べないため、どちらかの文面に必ず反する
- 出力規約のエラーの書式は `error:` と `hint:` だけを定めており、`artifact_dir:` の行を標準エラーへ出す形が書式にも例外にも無い

元の方針資料との照合結果は次のとおり。

- 方針資料は、「foreground のとき、`facade.sh` は 3 ファイルを標準出力、標準エラー、終了コードとしてジョブスケジューラへ中継する」「起動失敗などでも、可能な限り 3 ファイルを出力する」と定めている
- 3 ファイルがそろわないときに `facade.sh` が何を返すかは、方針資料に記載が無い。どちらの文面も方針資料とは矛盾しない
- 結果がそろわないときは中継する内容が無い。このとき relay-gate 自身のエラーを出しても、「foreground の結果をそのまま返す」という方針は損なわれない
- 「可能な限り 3 ファイルを出力する」という方針は、そろわない場合が起こり得ることを前提にしている。その場合に原因と調べる場所を運用者へ返す中継の機能の仕様のほうが、方針に沿う

### 変更してほしいこと

結果がそろわないときの振る舞いは、中継の機能の仕様(2 行を出して終了コード 6)を正とし、ほかの文面をそれにそろえてほしい。

- CLI コマンド契約の `facade.sh` の標準エラーの説明を、次の趣旨にする
  - 結果の 3 ファイルがそろっているときは、foreground の `stderr.log` の内容のほかに何も出さない
  - 結果がそろわないとき(終了コード 6)は例外で、`error: foreground runner result incomplete run_id=... role=...` と `artifact_dir: <path>` の 2 行を出す
  - 「foreground 起動後は stderr を汚さない」は、上の 2 点と両立する言い方に直す
- 前の機能のコマンド要約にある同じ文面も、同じ趣旨に直す
- 出力規約のエラーの書式に、この `artifact_dir:` の行の扱いを加える(`error:` の次の行に `artifact_dir:` を出す場合があること)
- CLI コマンド契約の終了コード 6 の条件と、Runner Result がそろわない場合の共通規則に、`stdout.log`・`stderr.log` が読めない場合を加える(中継の機能の仕様と同じ範囲にする)

中継の機能の仕様の文面と、実装の動きは変えない。

### 完了条件

- 結果がそろわないときに `facade.sh` が標準エラーへ出す内容(2 行)と終了コード 6 の条件が、CLI コマンド契約、出力規約、前の機能のコマンド要約、中継の機能の仕様のどれを読んでも同じである
- 「foreground を起動した後は標準エラーへ何も出さない」と読める文面が残っていない
- 結果がそろっているときに relay-gate 自身の出力を足さないことは、引き続きどの文面からも読み取れる

## CR-f0147a84-002: 前の機能のシナリオにある「facade の終了後に並行稼働実行の行は RUNNING」を、中継の完了で COMPLETED になる仕様と合う書き方に直す

- severity: spec-gap
- related_ids: [SPEC-011-01, REQ-011, SPEC-001-01, SPEC-005-04, SPEC-005-06]
- related_files: [docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/slot 実行モードを選択して runner を起動する/spec.md, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/slot 実行モードを選択して runner を起動する/tier-facade.md, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/spec.md]

### 観測した事実

`facade.sh` は、「起動」(前の機能「slot 実行モードを選択して runner を起動する」)と「中継」(今回の機能)を 1 つのプロセスで続けて行う。速報クロスチェックが有効なとき、管理 DB の並行稼働実行の行(`parallel_runs`)は次のとおり変わる。

| 時点 | 行の状態 | 担当する機能 |
|---|---|---|
| runner を起動する前 | STARTED | 前の機能 |
| すべての slot を起動した後、foreground を待ち始める前 | RUNNING | 前の機能 |
| foreground の 3 ファイルを中継し終えた後 | COMPLETED | 今回の機能 |

- `facade.sh` が正常に終わった時点の行は必ず COMPLETED である。終了後に RUNNING の行を見ることはできない
- 中継を実装すると、前の機能のシナリオのうち「`facade.sh JOB001` を実行した後、行が status=RUNNING である」と書いた 5 件が、文言どおりには成り立たなくなった

| 前の機能の仕様の場所 | シナリオ | 結果の文面 |
|---|---|---|
| 機能全体の完了条件 | 並行稼働モードで blue foreground と green background を起動する | parallel_runs に run_id の行が status=RUNNING job_id=JOB001 parameters=["20260830","full"] で存在する |
| 機能全体の完了条件 | RAPID_CROSSCHECK_MODE=foreground でも background と同じく parallel_run を作成する | parallel_runs に run_id の行が status=RUNNING で存在する |
| ティア単位の完了条件 | RAPID_CROSSCHECK_MODE=background で parallel_runs を STARTED から RUNNING へ更新する | parallel_runs に run_id job_id=JOB001 status=RUNNING parameters=[] の行が 1 件ある |
| ティア単位の完了条件 | RAPID_CROSSCHECK_MODE=foreground を background と同じに扱う | parallel_runs に run_id の行が status=RUNNING で 1 件あり… |
| ティア単位の完了条件 | 速報クロスチェック設定の RAPID_DB_CONN_REF を参照名としてだけ使い認証情報の値を出さない | parallel_runs に run_id の行が status=RUNNING で 1 件ある |

- テストは、シナリオの文言を変えずに、判定の中身だけを直して合格させている。確かめているのは「終了後の行が COMPLETED であること」と「実行ログに STARTED から RUNNING への遷移の行があること」である
- つまり、テストの文言は「RUNNING」、判定は「COMPLETED」という状態になっている
- 同じ前の機能のシナリオ「RAPID_CROSSCHECK_MODE=background では parallel_run を STARTED から RUNNING にする」は、「STARTED の行が INSERT された後に RUNNING へ更新される」と遷移で書かれており、中継を実装しても文言どおりに成り立つ

### 現在の仕様と問題

問題は、同じ `facade.sh` の 1 回の実行について、機能の仕様同士が違う終了後の状態を書いている点である。

- 今回の機能の仕様(状態遷移)と CLI コマンド契約(並行稼働実行の状態の一覧)は、中継の後に RUNNING から COMPLETED になると定めている
- 前の機能の 5 件のシナリオは、同じ実行の後に RUNNING であると書いている
- 前の機能の仕様だけを読むと、「`facade.sh` が終わっても行は RUNNING のまま残る」と読める。運用者向けの説明やテストをこの文面から作ると、誤った期待になる
- シナリオの文言とテストの判定が食い違っているため、文言を信じてテストを読む人も誤る

元の方針資料との照合結果は次のとおり。

- 方針資料は、並行稼働実行の情報として状態と完了日時を持つことまでを定めている。状態の値と、いつ変わるかは定めていない
- 方針資料の「すべての slot を起動してから、foreground の PID だけを待機し、3 ファイルをジョブスケジューラへ中継する」という順序は、起動 → 待機 → 中継が 1 回の実行であることを示している。終了後に「実行中」の状態が残る書き方は、この順序と合わない
- 中継の完了で COMPLETED にする今回の機能の仕様は、方針資料と矛盾しない

### 変更してほしいこと

前の機能の 5 件のシナリオの結果を、`facade.sh` の終了後に RUNNING であることを期待しない書き方に直してほしい。

- 状態の変化を確かめたいシナリオは、遷移で書く(例: 「parallel_runs の行は STARTED から RUNNING へ更新される」。同じ機能の別のシナリオが既にこの書き方である)
- 行が作られたこと、または行の内容(job_id、parameters)を確かめたいだけのシナリオは、状態を条件から外すか、遷移の書き方にそろえる
- 終了後の状態を書く場合は、今回の機能の仕様と同じ COMPLETED にする

今回の機能の仕様(中継の完了で COMPLETED)と、実装の動きは変えない。

### 完了条件

- 前の機能のシナリオに、`facade.sh` が正常に終わった後の並行稼働実行の行を RUNNING と期待する文面が残っていない
- 前の機能のシナリオと今回の機能の仕様を続けて読んだとき、1 回の実行の中で STARTED → RUNNING → COMPLETED と変わることが食い違いなく読み取れる
- 直したシナリオの文言を、判定の読み替え無しでそのままテストにできる
