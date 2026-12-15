# 機能をまたぐシナリオの一覧と、読み替えが要る前提(実装スクリプトを実行して Runner Result を出力する)

- uc_id: 5ebe8db7 / 段階: S2(4 段テストの足場)/ 作成: 2026-12-15T15:00:00+09:00
- 種別: 機能をまたぐシナリオの記録(test-strategy.md「実体テストの環境前提」の最後の項)
- blocker: いいえ(足場の生成と red baseline は完了。「6. 決めること」は S4 の着手前に確定させる)

## 1. 何が起きているか

この機能が作るのは、runner の「実行」の段(実装の起動、Runner Result の公開、管理 DB の終端の更新、復元起動)である。
シナリオの前提や結果には、まだ無い機能の動きが含まれる。

| 段・動き | 担当する機能 | いまの状態 |
|---|---|---|
| 引数の検査、ジョブマップの解決、二重起動・中止済み slot の判定 | 7c41c7cd(ジョブマップで JOB_ID から実行先を解決する) | ある |
| execution-spec.json の保存 | 43850d68(execution-spec.json を確定保存する) | ある |
| facade が runner を起動する、slot_executions の行を作る | 09730858(slot 実行モードを選択して runner を起動する) | ある |
| 実装の起動(ローカル / SSH)、Runner Result の公開、slot_executions の終端の更新、リラン由来 run の parallel_runs の COMPLETED、復元起動の検証 | この機能(5ebe8db7) | 無い(これから作る) |
| 完了通知の送信(`lib/runner-notify.sh`) | 71e88789(速報クロスチェック runner へ完了通知を送信する) | 無い |
| 速報比較依頼の作成 | fe00211d(両系成功時に速報比較依頼を作成する) | 無い |
| `background-rerun.sh`(新しい run_id の発行、execution-spec.json のコピー、行の作成) | 9aedf7cc(元の execution-spec.json から復元して新しい run_id で起動する) | 無い |
| `abort-green.sh`(aborted.txt の公開、slot_executions の ABORTED) | d0977c60(実行を ABORTED へ遷移させる) | 無い |

## 2. 機能をまたぐシナリオ(UC BDD。spec.md「E2E 完了条件」15 件)

| # | シナリオ | この機能だけでは作れない・判定できない部分 | 担当 | S6 での扱い(推奨) |
|---|---|---|---|---|
| 10 | RAPID_CROSSCHECK_MODE=foreground でも background と同じく slot_executions を更新し完了通知を送る(SPEC-005-04) | Then の後半「rapid-crosscheck-runner.sh に green-completed が送られる」 | 71e88789 | 「6. 決めること」の問い 1 |
| 11 | background slot をリランした run は slot の終端時に parallel_run を COMPLETED にする(SPEC-011-06) | Given「background-rerun.sh --role green が … parallel_run を … 作成し RUNNING にした」 | 9aedf7cc | テストが parallel_runs / slot_executions の行と、書き換え済みの execution-spec.json を用意する(暫定注入)。Then はこの機能で判定できる |
| 14 | 中止後に実装が終了した場合は exitcode.txt を優先して状態を導出する(SPEC-010-01) | Given「abort-green.sh が facade/<run_id>/green/aborted.txt を書いた」 | d0977c60 | テストが aborted.txt を書き、slot_executions の行を ABORTED にする(暫定注入)。Then はこの機能で判定できる |

残りの 12 件は、この機能の成果物・実行ログ・終了コード・管理 DB の行だけで判定できる(前提は実装済みの機能で作れる)。補足は次のとおり。

- #8(標準の slot runner を両 slot に割り当てる)は facade・解決・保存・実行を通しで使う。前の 3 機能は実装済みで、注入は要らない
- #15(中止済み slot で runner が再起動されても実装を再実行しない)の動きは、7c41c7cd の二重起動の判定が既に持っている。この機能の実装を足さなくても通る見込みで、S6 では回帰の見張りになる。aborted.txt はテストが置く

## 3. 機能をまたぐシナリオ(tier BDD。tier-facade.md「ティア完了条件」16 件)

他の機能の動きを結果に含むシナリオは無い。次の 3 件は前提を他の機能が作るため、テストが用意する(暫定注入)。

| シナリオ | テストが用意するもの | 本来の作り手 |
|---|---|---|
| runner は RAPID_CROSSCHECK_MODE=background で slot_executions を RUNNING から SUCCEEDED に更新する | slot_executions の RUNNING の行 | 09730858(facade。実装済みだが、tier BDD は runner を直接起動する) |
| runner はリラン由来 run の background slot 終端で parallel_runs を COMPLETED にする | parallel_runs / slot_executions の行、parent_run_id が非 null の execution-spec.json | 9aedf7cc |
| runner は通常起動(parent_run_id=null)では parallel_runs を更新しない | parallel_runs の RUNNING の行 | 09730858 |

RAPID_CROSSCHECK_MODE が off 以外のシナリオ(5 件)では、仕様上 `RAPID_CROSSCHECK_RUNNER` が実行できる実体でないと実装を起動しない。シナリオの文言には無いが、テストは実行できるスタブを渡す(問い 1 の結果によらず要る)。

## 4. 機能をまたぐシナリオ(ATDD。この機能に割り当てた 12 件)

| シナリオ | いまの状態 | またぐ相手と扱い |
|---|---|---|
| SPEC-003-01-1 / -2 / -3、SPEC-003-03-1、SPEC-003-04-1、SPEC-005-04-1 | 未実装(足場) | またがない。この機能で判定できる |
| SPEC-011-06-3 | 未実装(足場) | Given「--role green でリランした parallel_run」は 9aedf7cc。テストが行と execution-spec.json を用意する。Then はこの機能で判定できる |
| SPEC-005-02-9 | 未実装(足場) | Given(中止 = d0977c60、リラン = 9aedf7cc)、When の完了通知(71e88789)、Then「新しい run_id で速報比較依頼が作成される」(fe00211d)のすべてが他の機能。「6. 決めること」の問い 2 |
| SPEC-003-02-1、SPEC-004-04-3 | 合格済み(7c41c7cd が step を実装) | step を再定義しない。回帰の見張りとして残す |
| SPEC-005-06-4 | 合格済み(09730858 が step を実装) | 同上 |
| SPEC-004-02-1 | 保留(7c41c7cd の step が、実装がまだ実行されない間だけ skipped を返す) | この機能が実装を実行すると、同じ step が「実装が実際に受け取った引数」で判定する。S7 で保留が外れて通ることを確かめる |

## 5. 読み替えが要る前提

| シナリオの文言 | そのままでは作れない理由 | 読み替え(推奨) |
|---|---|---|
| SSH 実行(`host-green-01` / `batch` / `host-unreachable`) | テストから実ホストへ接続しない | PATH の先頭に ssh のスタブを置き、起動引数を記録する。成功の回はスタブが実装の代わりに出力と終了コードを返し、接続失敗の回はスタブが 255 で終わる(ssh 自身の接続失敗と同じ終了コード)。tier-facade.md の最初のシナリオが挙げる 2 つの方法(ローカルの sshd / ssh をスタブする PATH)のうち、後者を選ぶ |
| tier BDD「host=127.0.0.1 port=9(接続拒否)を解決するジョブマップがある」 | ジョブマップに port の列は無く、標準の slot runner が ssh に付けるオプションは `-n` と `-o BatchMode=yes` だけ。port は runner のプロセスユーザーの SSH 設定でしか決められず、テストから利用者の SSH 設定は書き換えない | ジョブマップは host=127.0.0.1 の行にし、ssh のスタブが接続拒否(255)を返す。Then の文言(`error: ssh failed host=127.0.0.1 user=<user> exit_code=6`)はそのまま判定できる |
| UC BDD「job001.sh は 120 秒かかる」「5 秒後に確認する」 | 時間を測るテストは書かない | 実装スクリプトを、テストが合図するまで終わらない形にする(合図のファイルを待つ)。起動後・終了前の時点で started-at.txt と exitcode.txt を確かめ、合図して終わらせる |
| UC BDD「job001.sh が stdout へ 10 MB を出力し続けている」 | MB 級の入力を作るテストは書かない | 実装スクリプトが少量を出力してから、テストの合図まで終わらない形にする。実行中に確定名(stdout.log / exitcode.txt)が無いことを確かめ、終了後に `.tmp` が残らないことを確かめる。量は判定に関係しない |
| `/var/app/work`、`/opt/app/bin/job001.sh`、`/opt/relay-gate/runners/standard-runner.sh` | テストから実在の `/var` `/opt` に書けない | 既存の UC BDD と同じく、一時ディレクトリの下の同じ相対位置に置く。実行ログの照合では置き場の接頭辞を外して比べる |
| SSH 失敗のシナリオの `user=batch` | Given に user が無い | 仕様のほかの例示の値(batch)で補う |

## 6. 決めること(S4 の着手前)

**問い 1**: 完了通知の送信(71e88789 の担当)を、この機能ではどこまで作るか。

| 案 | 内容 | 良い点 | 気になる点 |
|---|---|---|---|
| A(推奨) | この機能は送信しない。作るのは仕様に書かれた起動前の検査(`RAPID_CROSSCHECK_RUNNER` が未設定・実行不可なら終了コード 2)まで。UC BDD #10 は、Then の前半(slot_executions が SUCCEEDED)を判定してから、後半だけ cucumber の skipped を返す(71e88789 で外す) | tier-facade.md の「完了通知の送信は別の機能で定義する」のとおり。これまでの保留と同じ型で、外す条件がはっきりしている | UC BDD が 1 件、次の機能まで合格にならない |
| B | この機能で送信まで作る | UC BDD #10 がこの機能で合格する | 71e88789 の仕様(失敗時の扱い・引数)を先に読んで作ることになり、担当の境界を越える |

**問い 2**: ATDD の SPEC-005-02-9(中止した run をリランし、新しい run の両系が成功すると、新しい run_id で速報比較依頼が作成される)を S7 でどう扱うか。

| 案 | 内容 | 良い点 | 気になる点 |
|---|---|---|---|
| A(推奨) | この機能の担当部分だけを判定する: 元の run の slot_executions が ABORTED のまま残り、新しい run_id の slot_executions は runner の終端の更新で SUCCEEDED になる(依頼を作るかどうかの判定材料)。前提の行はテストが用意する。そのうえで「速報比較依頼が作成される」は skipped を返す(fe00211d で外す) | 判定できる部分を偶然の合格にしない | ATDD が 1 件、fe00211d まで合格にならない |
| B | テストが完了通知と依頼の作成まで代行する | 12 件すべてが合格する | 他の機能の動きをテストが作ることになり、合格が何も保証しない |

## 7. 前の機能から引き継ぐこと(S4 / S6 / S7 で見直す)

この機能が実行の段を作ると、次の保留が外れる見込みである(外す作業は実装段で行う)。

| 保留 | 場所 | 外れる条件 |
|---|---|---|
| 「実装スクリプトの起動より前に確定保存されている」(保存の段は実行の段より前) | `features/uc/steps/persist-execution-spec.steps.js`(UC BDD「run 開始時に自 slot の節を保存する」) | 実行の段が stdout.log / exitcode.txt を書くと、同じ step が execution-spec.json の確定と実装の出力の前後を判定する |
| 「p1, "p2 p3", a, b の順で 4 引数として渡される」(SPEC-004-02-1) | `features/atdd/steps/resolve-execution-target-from-job-map.steps.js` | 実装が実行されると、同じ step が実装の受け取った引数で判定する |

標準の slot runner が「保存に成功した後は成果物を書かずに仮の終了コード 6 で終わる」ことを前提にしたテストは、この機能の実装で前提が変わる。S4 で洗い出して、仕様どおりの結果に直す。

- 単体テスト: `facade/test/presentation/standard_runner_resolve.bats`(解決と保存に成功した場合 … 仮の終了コード 6)、`facade/test/presentation/standard_runner.bats`(`--execution-spec` を付けた正しい引数の場合 … 何も書かずに仮の終了コード)。ほかにも、解決に成功する起動で終了コード 6 を見ているテストがありうる
- tier BDD の step: `facade/features/steps/persist-execution-spec.steps.js` と `resolve-execution-target-from-job-map.steps.js` の、runner を 1 プロセスで起動して仮の 6 を見込む箇所。仕様の例示のパス(`/opt/app/bin/job001.sh`、`host-green-01`)をそのまま使うジョブマップは、実行の段ができると実在しないスクリプトの起動や実ホストへの ssh になる。ssh のスタブか、実在するスクリプトへの差し替えが要る
- UC BDD / ATDD の補助: `features/uc/steps/support/facade-harness.js` と `features/uc/steps/assign-slot-runner-scripts.steps.js` の「成功した実行の成果物はテスト用 runner が代わりに書く」「標準の slot runner は仮の終了コードで終わる」の前提
