---
schema_version: distillery.feedback-request/v1
feedback_id: 20261215_162640_impl_feedback_5ebe8db7
created_at: 2026-12-15T16:26:40+09:00
source: distillery-impl
uc_id: 5ebe8db7
---

# 実装からの変更要求

## CR-5ebe8db7-001: 「既存の節は上書きしない」のシナリオの前提に、Runner Result がまだ公開されていないことを書き足す

- severity: spec-gap
- related_ids: [SPEC-004-03, REQ-004]
- related_files: [docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/spec.md, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/tier-facade.md]

### 観測した事実

slot runner の「実行」の段(実装スクリプトを起動し、Runner Result の 3 ファイル `stdout.log` / `stderr.log` / `exitcode.txt` を公開する部分)を実装した。これで、runner は 1 回の起動で「実行先の解決 → `execution-spec.json` の保存 → 実装の実行 → Runner Result の公開」まで進むようになった。

機能「execution-spec.json を確定保存する」の完了条件にあるシナリオ「既存の節は上書きしない」を、文言のとおりに動かすと、期待した結果にならなかった。

| 1 回目の runner の終わり方 | 同じ run_id で runner を再度起動したときの動き | 保存の段の「上書きしない」に届くか |
|---|---|---|
| Runner Result を公開して終わった(`exitcode.txt` がある) | 二重起動の判定が先に働く。実行ログに `WARN runner result already published` を出し、既存の終了コードで終わる | 届かない(`execution-spec slot already exists` は出ない) |
| 保存の後、公開の前に止まった(`started-at.txt` だけがある) | 通常起動は実装を再実行する。その途中で保存の段を通る | 届く(`execution-spec slot already exists` が出る) |

- シナリオの前提「green の節が保存済みである」を、runner に 1 回保存させて作ると、表の 1 行目の状態になる
- シナリオが確かめたい「上書きしない」は、表の 2 行目の状態でしか起きない
- runner の動きは、二重起動の判定と「上書きしない」のどちらの仕様にも合っている。実装の食い違いではない
- テストは、1 回目の runner が公開した 3 ファイルを消してから再起動する形に読み替えて、合格させている(機能のシナリオと、受入基準の 2 件目のテストの両方)

### 現在の仕様と問題

仕様の記述は次のとおり。

| 場所 | 記述 |
|---|---|
| 機能「execution-spec.json を確定保存する」のシナリオ「既存の節は上書きしない」 | 前提: `execution-spec.json` に green の節が保存済みである。その後、ジョブマップを変更した。操作: 同じ run_id で green の runner を再度起動する。結果: green の節は変わらず、実行ログに `execution-spec slot already exists run_id=... role=green` が出る |
| 機能「実装スクリプトを実行して Runner Result を出力する」の冪等性 | 同じ run_id / role の `exitcode.txt` が既にあれば、実装を再実行せず、既存の値で終わる。`started-at.txt` だけがある場合、通常起動では上書きして再実行する |
| 同じ「確定保存する」機能のティア単位のシナリオ(照合モードが範囲外の再起動) | 前提に「green/ に exitcode.txt はまだ無い」と書いている |

問題は 1 点である。

- シナリオの前提に、再起動が保存の段まで進む状態(Runner Result がまだ公開されていない)であることが書かれていない。前提を文言どおりに作ると、もう一方の仕様(二重起動の判定)が先に働き、シナリオの結果と食い違う。テストは仕様に無い読み替えで補っており、シナリオを作り直すたびに同じ読み替えが要る

元の方針資料との照合の結果は次のとおり。

- 方針資料は「`execution-spec.json` は run 開始時に一度だけ確定する」「ジョブマップを変更しても、実行済みまたはリラン対象の設定を上書きしない」と書く。同じ run_id での再起動の場面は書いていない
- 下のどの案も、この 2 つの記述と食い違わない

### 変更してほしいこと

シナリオ「既存の節は上書きしない」の前提を、再起動が保存の段まで進む状態として書く。推奨は案 A。細部の文言は推奨のまま決めてよい。

| 案 | 内容 | 利点 | 欠点 |
|---|---|---|---|
| A(推奨) | 前提に「Runner Result はまだ公開されていない(前回の runner が保存の後、公開の前に停止した)」を書き足す。操作と結果は変えない | シナリオが確かめたい「上書きしない」をそのまま確かめられる。実装とテストの判定は変わらない。同じ機能のティア単位のシナリオの書き方(`exitcode.txt` はまだ無い)と揃う | 前提が 1 行増える |
| B | 前提は変えず、結果から実行ログの行を外す(節が変わらないことだけを確かめる) | 前提が短いまま | Runner Result を公開済みの再起動では保存の段を通らないため、「上書きしない」の動きを確かめないシナリオになる |

受入基準(一度だけ確定保存する仕様の 2 件目「run 開始後にジョブマップを変更した → 同じ run の execution-spec.json は変更前の内容のまま」)の文言は、変えないことを推奨する。この文言は再起動を求めておらず、方針資料の記述とも一致している。

### 完了条件

- シナリオ「既存の節は上書きしない」の前提から、再起動した runner が保存の段まで進む状態であることが読み取れる
- シナリオの前提・操作・結果が、Runner Result を公開済みの run の再起動の規則(実装を再実行せず既存の終了コードで終わる)と食い違わない
- 受入基準の 2 件目の文言を変えるか変えないかが、1 つに決まっている

## CR-5ebe8db7-002: SSH 接続失敗と速報クロスチェックのシナリオの前提を、ジョブマップと起動の約束で表せる形に直す

- severity: spec-gap
- related_ids: [SPEC-003-02, SPEC-005-04, REQ-003]
- related_files: [docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/tier-facade.md, docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/spec.md, docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml]

### 観測した事実

機能「実装スクリプトを実行して Runner Result を出力する」のシナリオのうち 3 か所で、前提を文言どおりに用意できず、テストが足りない値を補った。

| シナリオ | 前提の文言 | 用意できなかった理由 | テストが補った内容 |
|---|---|---|---|
| ティア単位「runner は SSH 接続失敗で exitcode.txt=6 と原因入り stderr.log を出す」 | host=127.0.0.1 port=9(接続拒否)を解決するジョブマップがある | ジョブマップに port の列が無い。標準の slot runner が ssh に付けるオプションは `-n` と `-o BatchMode=yes` だけで、ポートは runner のプロセスユーザーの SSH 設定に任せる約束になっている | ジョブマップは host=127.0.0.1 の行にし、接続の失敗(ssh が 255 で終わる)は ssh の差し替えで起こした |
| 機能のシナリオ「SSH 失敗でも 3 ファイルを揃える」 | green のジョブマップが host=host-unreachable を解決する | 結果は `error: ssh failed host=host-unreachable user=batch exit_code=6` を求めるが、前提に user が無い。ジョブマップは host と user の片方だけを受け付けない | 仕様のほかの例示と同じ user=batch を補った |
| ティア単位の、速報クロスチェックが off 以外の起動(管理 DB の更新を確かめる場面など) | 環境変数 `RAPID_CROSSCHECK_MODE=background` で runner を起動する | off 以外では、完了通知の送信先 `RAPID_CROSSCHECK_RUNNER` が実行できる実体でないと、runner は実装を起動せず終了コード 2 で終わる約束になっている。前提に送信先の記載が無い | 実行できる送信先の差し替えを渡した |

- 3 か所とも、runner の動きは仕様どおりで、シナリオは合格している
- 補った内容は、テストの側の判断として記録している

### 現在の仕様と問題

仕様の記述は次のとおり。

| 場所 | 記述 |
|---|---|
| ジョブマップの列 | 必須は job_id / work_dir / script / fixed_params / hang_detect_limit_minutes。任意は host / user(両方あるか両方無いか)、credential_ref、map_version。port は無い |
| 標準の slot runner の SSH の起動形 | `ssh -n -o BatchMode=yes {user}@{host} ...`。ポート・鍵・known_hosts などの接続の設定は、runner のプロセスユーザーの SSH 設定に任せる |
| slot runner が受け取る環境変数 | `RAPID_CROSSCHECK_MODE` が off 以外のとき、追加で `RAPID_CROSSCHECK_RUNNER` を受け取る。未設定・実行不可なら終了コード 2 |
| 速報クロスチェックが off のティア単位のシナリオ | 前提に「RAPID_CROSSCHECK_RUNNER は未設定」と明記している |

問題は 2 点ある。

- 「port=9 を解決するジョブマップ」は、ジョブマップの列と SSH の起動形の約束では作れない。シナリオを読んだ人が、ジョブマップでポートを指定できると読み違える
- 結果が求める値(user)や、実装が起動されるための条件(送信先の実体)が前提に無い。足りない値をテストが決めているため、シナリオを作り直すたびに同じ補いが要る

元の方針資料は、実行先(ホスト・実行ユーザー・スクリプトパス)をジョブマップで解決することと、起動方式の違いを runner に閉じ込めることを書く。ポートの指定は書いていない。下の推奨は方針と食い違わない。

### 変更してほしいこと

3 か所のシナリオの前提を、ジョブマップの列と起動の約束で表せる形に書き直す。どれもシナリオの操作と結果は変えない。細部の文言は推奨のまま決めてよい(選択を求めない)。

| 対象 | 推奨する書き方 |
|---|---|
| SSH 接続失敗(ティア単位) | 「host=127.0.0.1 user=<user> を解決するジョブマップがあり、その接続先への SSH 接続は失敗する(ssh が 255 で終わる)」。port の記載を外す |
| SSH 失敗でも 3 ファイルを揃える(機能のシナリオ) | 「green のジョブマップが host=host-unreachable user=batch を解決する」。user を前提に足す |
| 速報クロスチェックが off 以外の起動(ティア単位) | 前提に「`RAPID_CROSSCHECK_RUNNER` は実行できる実体を指す」を足す。off の場面の「未設定」の書き方と揃える |

ジョブマップに port の列を足すことは求めない。接続の設定を runner のプロセスユーザーの SSH 設定に任せる約束は、いまのままとする。

### 完了条件

- SSH 接続失敗のシナリオの前提が、ジョブマップの列(host / user)と SSH の起動形の約束だけで用意できる。port の記載が残っていない
- SSH 失敗のシナリオの結果が求める user の値が、前提から読み取れる
- 速報クロスチェックが off 以外の起動のシナリオで、実装が起動される条件(送信先が実行できる実体であること)が前提から読み取れる
- 3 か所とも、シナリオの操作と結果は変わっていない
