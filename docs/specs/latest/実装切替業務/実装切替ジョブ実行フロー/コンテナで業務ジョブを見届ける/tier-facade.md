# コンテナで業務ジョブを見届ける - facade / slot runner ティア仕様

## 変更概要

`entrypoint.sh`(番人)を新規に作る。コンテナの最初のプロセスとして、facade.sh を起動する、待つ、停止を伝える、終了コードを返す、の 4 つだけを行う。
番人は業務ジョブの内容、slot の選び方、比較を判断しない。コンテナの操作コマンド(podman / docker)を呼ばない。

## コマンド契約

### entrypoint.sh

- **書式**: `entrypoint.sh [facade.sh と同じ引数]`
- **アクセス権**: コンテナの最初のプロセス(起動スクリプトの `--entrypoint`)。成果物の置き場への読み書き権限
- **引数・オプション**: そのまま facade.sh に渡す。`--run-id` と `--only` だけは番人も読む。`--run-id` が無ければ番人が発行して渡す。`--only` が無いときは `--only foreground` を付け、環境変数 `RELAY_GATE_VERIFICATION=single-container` とともに渡し、検証を動かさない
- **stdin**: なし

## 出力契約

- **stdout / stderr**: facade.sh の出力をそのまま流す。番人は出力を中継しない
- **stderr の 1 行**: facade が先に消えたときは `error: relay interrupted; output is kept run_id=<run_id> path: <foreground の成果物の置き場>`。relay-gate の都合で終わるときは、最後に状態行(契約 `shared_rules.operator_status_line`)
- **終了コード**:

| コード | 意味 | 条件 |
|-------|------|------|
| facade.sh の終了コード | 業務結果、または起動前の検証・実行エラー | facade が自分で終わった |
| foreground の終了コード | 業務結果 | facade が先に消え、exitcode.txt か impl-exitcode.txt に終了コードがある |
| 6 | 結果不明(status=result-unknown) | facade が先に消え、終了コードの記録も無い |
| 6 | 停止未確認(status=stop-unconfirmed) | 停止処理の後に、止まったことを確かめられない |
| 6 | 中断(status=aborted) | TERM / INT を受け、停止を確かめた |

## UC ロジック

- **待つ**: facade.sh を起動し、終わるのを待つ。facade が自分で終われば、その終了コードで終わる。facade がシグナルで消えたら、run ディレクトリの `running.lock` が外れるのを待つ(runner と、手元の実装を包むシェルが持っているので、本番が終わるまで外れない。契約 `shared_rules.running_lock`)。外れたら、exitcode.txt、impl-exitcode.txt の順に終了コードを読む。どちらも無ければ 6。成果物は公開しない
- **run の場所**: `--run-id` の値(無ければ番人が発行した値)で決まる。run ディレクトリが無いまま facade が消えたときは待てないので 6
- **出力**: facade が消えても、番人は代わりに中継しない。実装の出力は成果物の置き場に残り、場所を標準エラーに 1 行出す
- **待ち合わせ**: `--only foreground`(と `--only` なし)では、foreground の終了コードが決まったらすぐに終わり、検証側を待たない。`--only background` では、検証の受け持ちと background の runner が終わるまで待つ
- **`--only` なしのときの検証**: 検証の受け持ちを起動しない。1 つのコンテナで検証を動かすと、検証が終わるまで本番の結果を返せないか、本番が終わったときに検証が途中で消えるため。mode が background の slot があれば、facade が `RELAY_GATE_VERIFICATION=single-container` を見て `<bg_role>/skipped.txt` に `reason=single-container` を残す(番人は書かない)
- **受け取りの印**: 番人は `received.txt` を書かない。起動スクリプト(relay-gate.sh)も消えたときは、見回りが receiver-lost として知らせ、出力が届いていないことに気づける
- **実行中の印**: `running.lock` は持たない(facade が作り、runner へ引き継ぐ)。`--only background` の番人は、`running.lock`・`receiver.lock`・`received.txt` のどれにも触れない
- **停止の要求**: TERM / INT を facade へ渡す。facade がいなければ、foreground と background の stop-requested.txt を書いて待つ。止めるのは runner で、runner もいなければ、手元の実装のプロセスグループへ TERM を送り、`STOP_TIMEOUT_SEC` を過ぎたら KILL を送る(契約 `shared_rules.stop_processing`)。HUP は無視して実行を続ける
- **本番の起動前の停止**: facade が本番を起動する前に TERM で終わったとき(終了コード 143 で、running.lock が無い)は、中断(status=aborted)として 6 で終わる
- **runner の有無**: 待っているあいだに停止を求められたら、その run の runner のプロセスが残っているかを調べ、いなければすぐに実装を直接止める。いれば `STOP_TIMEOUT_SEC` + 30 秒まで任せる。直接止めたときは aborted.txt も outcome.txt も書かず、状態行だけで知らせる
- **PATH の復元**: コマンドを同梱した構成(`/opt/relay-gate/tools/bin` がある)だけ、PATH の先頭に同梱先を足し、元の値を `RELAY_GATE_JOB_PATH` に残す。ローカル実行の runner は、実装を起動する直前に元へ戻す
- **確認プロンプト**: なし
- **冪等性**: 起動のたびに新しい run になる。同じジョブの重なりは確かめない(契約 `shared_rules.overlap`)
- **クラッシュ耐性**: 番人が消えるとコンテナも終わり、中の実装も止まる。実装の結果は成果物の置き場(マウント)に残ったところまでが残り、見回りが知らせる
- **実行ログ**: `RELAY_GATE_LOG_DIR/entrypoint.sh.log` に、facade の起動・終了、running.lock の待ち、停止の要求と結果、終了コードを残す

## 設定契約

job-runtime.env の `STOP_TIMEOUT_SEC`(停止を待つ秒数)を読む。番人だけの設定は無い。

## データモデル変更

RDB テーブルは触らない(`tables: []`)。

| ファイル | 操作 | 説明 |
|---|---|---|
| `facade/<run_id>/running.lock` | 参照 | facade が先に消えたとき、本番の終わりを待つ |
| `facade/<run_id>/<fg_role>/exitcode.txt` / `outcome.txt` / `aborted.txt` | 参照 | facade が先に消えたときの終了コードと状態行 |
| `facade/<run_id>/<fg_role>/impl-process.txt` / `impl-exitcode.txt` | 参照 | exitcode.txt が無いときの終了コードと、停止の相手 |
| `facade/<run_id>/<role>/stop-requested.txt` | 作成 | TERM / INT を受け、facade がいないとき(foreground と background) |
| `facade/<run_id>/<bg_role>/skipped.txt` | (facade が作成) | `--only` なしで起動したとき。番人は書かない |

## ビジネスルール

- foreground の結果だけを返し、background と速報の結果は返さない(条件: ジョブスケジューラ応答の決定)
- 検証の受け持ちの失敗で、番人の終了コードを変えない(条件: slot 起動順序)
- その run が起動したプロセスグループだけを止める(条件: slot 中止可否判定)

## ティア完了条件(BDD)

```gherkin
Feature: コンテナで業務ジョブを見届ける - facade / slot runner ティア

  Scenario: entrypoint_sh は facade.sh の出力と終了コードをそのまま返す
    Given スタブの facade.sh が stdout に "ok" を書いて終了コード 3 で終わる
    When `entrypoint.sh JOB001` を実行する
    Then stdout は "ok" で、終了コード 3 で終わる

  Scenario: entrypoint_sh は facade が消えても foreground の結果を待って返す
    Given foreground のスタブ runner が 2 秒後に stdout.log へ "done"、exitcode.txt へ 5 を書く
    When `entrypoint.sh JOB001` を実行し、1 秒後に facade.sh へ KILL を送る
    Then stderr に "error: relay interrupted; output is kept run_id=" で始まる行が 1 行出て、stdout.log の内容は出さず、終了コード 5 で終わる

  Scenario: entrypoint_sh は TERM で実装を止めて 6 で終わる
    Given foreground の実装が実行中である
    When entrypoint.sh へ TERM を送る
    Then 実装のプロセスグループが消え、foreground の aborted.txt があり、終了コード 6 で終わり、stderr の最後の行が "relay-gate: status=aborted" で始まる

  Scenario: entrypoint_sh は設定エラーのとき facade.sh の終了コードを返す
    Given feature-flag.env が無い
    When `entrypoint.sh JOB001` を実行する
    Then 終了コード 2 で終わり、runner は起動されない

  Scenario: entrypoint_sh は --only が無ければ検証を起動しない
    Given GREEN_MODE=background で、green のスタブ runner は終わらない
    When `entrypoint.sh JOB001` を実行する
    Then foreground の終了コードで 10 秒以内に終わり、green の runner は起動されず、green の skipped.txt の内容は "reason=single-container" である

  Scenario: entrypoint_sh は facade と runner が消えても実装の終了を待って終了コードを返す
    Given 手元の foreground の実装が 3 秒後に標準出力へ "done" を書いて 4 で終わる
    When `entrypoint.sh JOB001` を実行し、1 秒後に facade.sh と foreground の runner へ KILL を送る
    Then 番人は実装が終わるまで待って終了コード 4 で終わり、impl-exitcode.txt は 4 で、確定名の exitcode.txt は無い

  Scenario: entrypoint_sh のもとで runner だけが消えても facade が結果を返す
    Given 手元の foreground の実装が 3 秒後に標準出力へ "done" を書いて 4 で終わる
    When `entrypoint.sh JOB001` を実行し、1 秒後に foreground の runner だけへ KILL を送る
    Then facade は running.lock が外れるのを待って exitcode.txt に 4 を公開し、stdout は "done" で、終了コード 4 で終わる

  Scenario: --only background の entrypoint_sh は本番の印に触れない
    Given run ディレクトリに foreground の started-at.txt があり、running.lock と receiver.lock はどの処理も持っていない
    When `entrypoint.sh --run-id 20260830T113000-JOB001-3f9a1c2e --only background JOB001` を実行する
    Then 実行のあいだ running.lock と receiver.lock は外れたままで、received.txt は作られない
```
