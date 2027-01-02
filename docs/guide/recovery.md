# 異常の片付け方(中止・やり直し・履歴)

見回りが知らせた異常を、運用者が片付けるためのコマンドの使い方です。コマンドは `ops/bin/` にあり、relay-gate を動かしているサーバーで実行します。`RELAY_GATE_CONFIG_DIR`・`RELAY_GATE_ARTIFACT_ROOT`・`RELAY_GATE_LOG_DIR` は、`relay-gate.sh` と同じ値にします。

## どのコマンドを使うか

まず一覧を見ます。`next` の列に、次に使うコマンドか、確かめる場所が出ます。

```sh
list-anomalies.sh
```

| したいこと | コマンド |
|---|---|
| 本番(foreground)をやり直す | ジョブスケジューラから、いつものジョブをもう一度動かす |
| 確報クロスチェックをやり直す | ジョブスケジューラから、確報のジョブをもう一度動かす |
| 動いている処理を止める | `abort-blue.sh` / `abort-green.sh` |
| 比較の依頼を中止する | `abort-rapid-crosscheck.sh` / `abort-final-crosscheck.sh` |
| 検証側(background)だけをやり直す | `background-rerun.sh --role blue` / `--role green` |
| 速報比較だけをやり直す | `background-rerun.sh --role rapid-crosscheck` |
| やり直しの履歴を見る | `run-lineage.sh` |
| ハング検知の上限を見直す | `hang-detect-trend.sh` |

本番は `background-rerun.sh` ではやり直せません。ジョブスケジューラの側で、後続のジョブの順番を守るためです。

## 中止する

```sh
abort-green.sh --run-id <run_id>
```

今の状態が出たあと、`対象ジョブを停止しますか？ [yes/no]:` と聞かれます。`yes` と入力したときだけ止めます。端末の無い場所(ジョブスケジューラなど)から動かすときは `--yes` を付けます。

- 処理に TERM を送り、`STOP_TIMEOUT_SEC` 待っても残っていれば KILL を送ります。止まったことを確かめてから、中止済みと記録します
- **本番の側を中止すると、同じ実行の検証側も止まります。** `relay-gate.sh` は終了コード 6 で終わります。検証側だけを中止しても、本番は止まりません
- 管理 DB が止まっていても、処理は止められます
- `STOP_TIMEOUT_SEC`(既定は 60 秒)は、中止を指示したあとの待ち時間です。ジョブの実行時間の上限ではありません。relay-gate は、実行時間を理由に処理を止めません

| 終了コード | 意味 | すること |
|---|---|---|
| 0 | 中止した | なし |
| 2 | 引数か設定の誤り、または端末が無いのに `--yes` が無い | 標準エラーを見て直す |
| 3 | `yes` 以外を答えた、または中止できる状態でない(もう終わっているなど) | 表示された状態を見る |
| 6 | 止まったことを確かめられない(`error: stop not confirmed`)、または記録を書けない | 下記 |

停止を確かめられなかったとき(SSH 先につながらないなど)は、中止済みにはなりません。実行先で処理を止めてから、同じコマンドをもう一度実行します。`対象ジョブのプロセスは強制終了してありますか？` に `yes` と答えると、中止済みと記録します。ほかの 6 は、原因を直して同じコマンドをもう一度実行します。

### 業務スクリプトの中で ssh しているとき

中止が届くのは、relay-gate が起動した処理までです。

| 実行先の書き方 | 中止したとき |
|---|---|
| ジョブマップの `host` / `user` に書く | 実行先の処理まで止めて、止まったことを確かめる |
| 業務スクリプトの中で `ssh` する | 手元の `ssh` は止まるが、**実行先の処理は動き続けることがある** |

スクリプトの中で `ssh` していると、実行先で処理が動いていても、手元の処理がなくなった時点で中止済み(`ABORTED`)と記録します。実行先はジョブマップに書いてください。スクリプトの中の `ssh` を残すときは、スクリプトで TERM を `trap` し、実行先の処理を止めて、終わるのを待ってから終わるようにします。`STOP_TIMEOUT_SEC` を過ぎると KILL になるので、その時間内に終わらせます。それができないときは、中止のあとに実行先で処理を確かめます。

### NFS で成果物の置き場を共有しているとき

別のサーバーで動いている実行も、中止できます。ただし NFS の既定の設定では、各サーバーが「ファイルが無い」という結果を 30〜60 秒覚えているため、中止の依頼が届くのが遅れます(確かめたときは、25 秒かかる処理が、止まる前に終わりました)。置き場は `lookupcache=positive` を付けてマウントします。

```sh
mount -t nfs4 -o lookupcache=positive <NFS サーバー>:/srv/relay-gate/var /srv/relay-gate/var
```

AlmaLinux 9 の 2 台を NFS 4.2 でつなぎ、検証側の順番待ち、見回り、中止、片方のサーバーが止まったときの動きを確かめています。

## 検証側をやり直す

```sh
background-rerun.sh --source-run-id <run_id> --role green
```

- **元の実行のときの設定で動かします。** ジョブマップをあとから変えても、元の実行と同じスクリプト・引数・実行先を使います。新しい設定で動かしたいときは、次の回の業務ジョブを待ちます
- 新しい run_id が発行され、標準出力の最後の 2 行に `run_id=` と `parent_run_id=`(元の run_id)が出ます。検証側の終わりは待ちません。結果は新しい run_id の成果物に残ります
- 元の実行で本番側が成功していれば、やり直した検証側が成功したときに、新しい run_id で速報比較も行います
- 成功すると、元の異常は `list-anomalies.sh` の一覧から外れます
- 動いている実行はやり直せません(3)。先に中止します

**同じデータをもう一度処理しても困らないかは、業務処理の側で決まります。** relay-gate は確かめません。

### コンテナで動かしているとき

`background-rerun.sh` はホストで動かします。`relay-gate.sh` が使う `relay-gate.env` を、`background-rerun.sh` と同じディレクトリに置く(またはリンクする)と、検証側だけを `relay-gate-<run_id>-verification` という名前の新しいコンテナで動かします。

## 速報比較だけをやり直す

比較ツールや比較の設定を直したあと、業務処理を動かさずに比較だけをやり直します。

```sh
background-rerun.sh --source-run-id <run_id> --role rapid-crosscheck
```

元の依頼と同じ内容の依頼が、新しい run_id で作られ、worker が処理します。待っているか比較中の依頼(`REQUESTED` / `CLAIMED` / `RUNNING`)はやり直せません。worker の強制終了で `RUNNING` のまま残った依頼は、`abort-rapid-crosscheck.sh` で中止してからやり直します。比較の依頼の中止は、比較ツールのプロセスを止めません。先に worker のサーバーで比較ツールを止めてから中止してください(コマンドも、強制終了してあるかを聞きます)。

比較のやり直しが成功しても、元の `rapid-crosscheck-error` の行は一覧に残ります。一覧は管理 DB に接続しないためです。`rapid-crosscheck-result.sh` で新しい run_id の結果を確かめてください。

## 履歴を見る

管理 DB を使う構成(`RAPID_CROSSCHECK_MODE` が `off` 以外)で使えます。

```sh
run-lineage.sh --run-id <run_id>
```

やり直しのつながりを、新しい順に出します。つながりの中のどの run_id を渡しても、同じ結果になります。`depth` が 0 の行が、最初の実行です。

## ハング検知の上限を見直す

ハング疑いを知らせたのに、待っていたら正常に終わった、ということが続くジョブを探します。こちらも、管理 DB を使う構成で使えます。

```sh
hang-detect-trend.sh                 # ハング疑いを知らせたことのあるジョブ(直近 3 か月)
hang-detect-trend.sh --job-id JOB001 --all
```

| 列 | 意味 |
|---|---|
| `run_count` | 見回った実行の数 |
| `hang_suspected_count` | ハング疑いを知らせた数 |
| `completed_after_alert_count` | 知らせたあとで正常に終わった数 |
| `max_elapsed_minutes_at_alert` / `last_elapsed_minutes_at_alert` | 知らせたときの経過時間(分)の最大 / 最後 |
| `current_limit_minutes` | いちばん新しい実行の上限(分) |

上限は、ジョブマップの `hang_detect_limit_minutes` で変えます。`validate-config.sh --job-map <パス>` で確かめてください。次の回の実行から効きます。いつ、なぜ変えたかは、ジョブマップではなく、設置の記録に残します。

## まだ確かめていないこと

コンテナでのやり直しは、root と rootless の Podman、SELinux を有効にしたサーバー([ラベルを付けた場合](container-images.md#selinux-が有効なサーバー))で確かめました。Docker では確かめていません。導入のときに、一度動かして確かめてください。
