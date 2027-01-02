# 確報クロスチェックの使い方

全テーブル・全ファイルを日次で比べ、新実装へ切り替えてよいかを判断するための機能です。ジョブスケジューラに、本番のジョブとは別のジョブとして登録します。比べるのは、利用側が用意する比較ツールです。

## しくみ

```mermaid
flowchart LR
  scheduler["ジョブスケジューラ"] -->|起動| runner["final-crosscheck-runner.sh<br/>(依頼を登録して待つ)"]
  runner --> request[("管理 DB<br/>比較の依頼")]
  request --> worker["final-crosscheck-worker.sh<br/>(比較ツールを起動する)"]
  worker -->|出力と終了コード| request
  request -->|出力と終了コード| runner
  runner -->|そのまま返す| scheduler
```

- runner は、比較ツールの標準出力・標準エラー・終了コードをそのまま返します。結果は、ジョブスケジューラの実行履歴で読みます
- runner と worker は管理 DB だけでつながります。別のサーバーで動かせます
- 速報クロスチェックとは独立しています。`feature-flag.env` は読まないので、`RAPID_CROSSCHECK_MODE=off` でも使えます

管理 DB の用意と、比較ツールの終了コードの決まり(0 が一致、3 が差分あり、6 が比較できなかった)は、[速報クロスチェック](rapid-crosscheck.md)と同じです。

## 設定

`final-crosscheck.env` を、runner を動かすサーバーと worker を動かすサーバーのそれぞれに置きます。

runner を動かすサーバー:

```sh
FINAL_DB_CONN_REF=relaygate-db
FINAL_POLL_INTERVAL_SEC=60
FINAL_POLL_LIMIT_SEC=604800
```

worker を動かすサーバー:

```sh
FINAL_DB_CONN_REF=relaygate-db
FINAL_COMPARE_COMMAND=/opt/compare/final.sh --full
```

- `FINAL_POLL_INTERVAL_SEC` は終わったかを確かめる間隔、`FINAL_POLL_LIMIT_SEC` は待つ上限です。書かなければ上の値(60 秒、7 日)になります
- 比較がすぐに終わっても、応答は 1 間隔ぶん後になります
- 上限は、比較にかかる時間より長くします
- `FINAL_COMPARE_COMMAND` は空白で区切るだけで、シェルとしては解釈しません。`{job_id}` などの置き換えもしません。比べる対象や日付は、比較ツールの側で決めます
- `FINAL_WAIT_BACKGROUND_LIMIT_SEC` は、比較の前に検証側を待つ上限です(下記)
- 書いたら、worker を動かすサーバーで `validate-config.sh --final-crosscheck <path>` を通します

## 動かす

worker は、ジョブスケジューラから定期的に起動するか、常駐させます。

```sh
final-crosscheck-worker.sh --once   # 依頼を 1 件処理して終わる(無ければ何もしない)
final-crosscheck-worker.sh          # 常駐する(既定は 30 秒おき)。止めるときは SIGTERM を送る
```

確報のジョブには、引数なしで runner を登録します。

```sh
final-crosscheck-runner.sh
```

## 検証側が終わるのを待つ

runner は、起動したときに動いている検証側(background)が終わるのを待ってから、比較を依頼します。上限は `FINAL_WAIT_BACKGROUND_LIMIT_SEC`(既定は 604800 秒 = 7 日)で、`0` にすると待たず、検証側の失敗も調べません。この上限と、比較の終わりを待つ `FINAL_POLL_LIMIT_SEC` は別々に数えます(既定では合わせて最大 14 日)。サーバーの再起動などで結果を残さずに消えた検証側も、動いているものとして待ちます。起動したあとに消えたものは、[中止すると待ちが解けます](background-order.md#検証側が結果を残さずに消えたとき)。

失敗した検証側や、上限までに終わらなかった検証側があっても、比較は行います。比較が終わって結果を返すときに、標準エラーに次の行が出るので、差分の原因を調べるときに先に見ます。対象は過去 7 日以内に始まった実行です。失敗した検証側の行は、やり直して成功するか 7 日が過ぎるまで、毎回出ます。終了コードは比較ツールのままです。

```text
warn: background is not succeeded run_id=<run_id> role=green result=failed
```

待つには、runner から成果物の置き場(`RELAY_GATE_ARTIFACT_ROOT`)が見えている必要があります。見えなければ待たずに比較し、`warn: background is not checked; ...` を出します。

## 結果を読む

| 終了コード | 意味 | すること |
|---|---|---|
| 0 | 一致 | リリースの判断に使う |
| 3 | 差分あり | 標準出力の内容から原因を調べる |
| 2 | 設定か引数の誤り | 標準エラーの `error:` の行を見て直す |
| 6 | 比較できなかった | 下の表で原因を見分ける |

ほかの値は、比較ツールが返した値です。6 のときは、標準エラーで見分けます。

| 標準エラー | 原因 | すること |
|---|---|---|
| `error: management db ...` | 管理 DB につながらない、または読み書きできない | 管理 DB を直して、ジョブを再実行する |
| `error: polling limit exceeded ...` | 上限までに終わらなかった | worker が動いているかを見る。依頼は残っている |
| 何も出ない | 比較ツールを起動できなかった、または比較が中止された | worker 側の実行ログ `final-crosscheck-worker.sh.log` を見る |
| 比較ツールの出力 | 比較ツールが 6 で終わった | 比較ツールの原因を直して、ジョブを再実行する |

やり直すときは、ジョブスケジューラから確報のジョブをもう一度動かします。新しい依頼が作られます。

ジョブを止めても、登録済みの依頼は残り、worker が処理します。worker が比較の途中で強制終了されると、その依頼は `RUNNING` のまま残ります。残った依頼は、`abort-final-crosscheck.sh --run-id <final_crosscheck_id>` で中止します([異常の片付け方](recovery.md))。
