# 速報クロスチェックの使い方

ジョブを 1 回動かすたびに、現行実装(blue)と新実装(green)の結果を比べる機能です。比べるのは、利用側が用意する比較ツールです。relay-gate は、両方が成功したことを確かめて比較ツールを起動し、その出力と終了コードを管理 DB に残します。

比較の結果や、この機能の失敗は、本番のジョブの終了コードに影響しません。リリースの判断には、日次の[確報クロスチェック](final-crosscheck.md)を使います。

## しくみ

```mermaid
flowchart LR
  blue["blue の終了"] --> notice["rapid-crosscheck-runner.sh<br/>(完了通知を受ける)"]
  green["green の終了"] --> notice
  notice -->|両方が終了コード 0| request[("管理 DB<br/>比較の依頼")]
  request --> worker["rapid-crosscheck-worker.sh<br/>(比較ツールを起動する)"]
  worker -->|出力と終了コード| request
  request --> result["rapid-crosscheck-result.sh<br/>(結果を見る)"]
```

- どちらかが失敗した実行と、中止した実行は比べません
- worker は管理 DB だけを読みます。成果物のファイルは読まないので、別のサーバーで動かせます

## 管理 DB を用意する

PostgreSQL にデータベースを作り、表を作る SQL を 1 回流します。

```sh
psql -X -v ON_ERROR_STOP=1 -f ops/migrations/0001_create_tables.sql "service=<表を作る利用者の接続サービス名>"
```

続けて、relay-gate が使う利用者(ロール)に、要る権限だけを与えます。`DELETE` を持つのは、古い記録を消す `housekeep.sh` 専用の `housekeep_del` だけです。

```sql
CREATE ROLE app_rw LOGIN;
CREATE ROLE ops_ro LOGIN;
CREATE ROLE housekeep_del LOGIN;
GRANT SELECT, INSERT, UPDATE ON parallel_runs, slot_executions, rapid_runs, rapid_crosscheck_requests, final_crosscheck_requests, monitor_records TO app_rw;
GRANT SELECT ON parallel_runs, slot_executions, rapid_runs, rapid_crosscheck_requests, final_crosscheck_requests, monitor_records TO ops_ro;
GRANT SELECT, DELETE ON parallel_runs, slot_executions, rapid_runs, rapid_crosscheck_requests, final_crosscheck_requests, monitor_records TO housekeep_del;
```

| ロール | 使うところ | 接続の名前を書くキー |
|---|---|---|
| `app_rw` | 業務ジョブ、比較、見回り、中止、やり直し | `RAPID_DB_CONN_REF`、`FINAL_DB_CONN_REF`、`HANG_DB_CONN_REF` |
| `ops_ro` | 運用者の調査 | なし |
| `housekeep_del` | `housekeep.sh` | `HOUSEKEEP_DB_CONN_REF` |

## 設定

`feature-flag.env` で有効にします。`foreground` と `background` の動きは同じです。`off` にすると、管理 DB を使いません。

```sh
RAPID_CROSSCHECK_MODE=background
RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck/bin/rapid-crosscheck-runner.sh
RAPID_CROSSCHECK_WORKER=/opt/relay-gate/rapid-crosscheck/bin/rapid-crosscheck-worker.sh
```

`rapid-crosscheck.env` に、管理 DB と比較ツールを書きます。

```sh
RAPID_DB_CONN_REF=relaygate-db
RAPID_COMPARE_COMMAND=/opt/compare/compare.sh --job {job_id} --run {run_id} {params}
```

- `RAPID_DB_CONN_REF` は PostgreSQL の接続サービスの名前です。接続先は `pg_service.conf` に、パスワードは `.pgpass` に書きます。relay-gate の設定ファイルには書きません
- `RAPID_COMPARE_COMMAND` では `{job_id}` が必須です。`{run_id}`、`{params}`、`{blue_exit_code}`、`{green_exit_code}` も使えます
- `RAPID_COMPARE_COMMAND` は空白で区切るだけで、シェルとしては解釈しません。引用符や変数は使えません
- 書いたら `validate-config.sh --rapid-crosscheck` を通します

## 比較ツールの決まり

| 終了コード | 意味 | 依頼の状態 |
|---|---|---|
| 0 | 一致 | `SUCCEEDED` |
| 3 | 差分あり | `FAILED` |
| 6 | 比較できなかった | `FAILED` |

- ほかの 0 以外の値も `FAILED` とし、値をそのまま残します
- 差分の内容は、標準出力に出します。UTF-8 で出してください

## worker を動かす

ジョブスケジューラから定期的に起動する形と、常駐させる形のどちらかを選びます。複数を同時に動かしても、同じ依頼を 2 回処理することはありません。

```sh
rapid-crosscheck-worker.sh --once   # 依頼を 1 件処理して終わる(無ければ何もしない)
rapid-crosscheck-worker.sh          # 常駐する(既定は 30 秒おき)。止めるときは SIGTERM を送る
```

SIGTERM を受けた worker は、動いている比較ツールの終わりを待ち、結果を残してから終わります。

## 結果を見る

```sh
rapid-crosscheck-result.sh --run-id <run_id> --show-output
```

`predecessors_failed=` に run_id が出ていれば、前の検証側が失敗したまま動いた結果です。先にそちらを見ます([検証側の順番](background-order.md))。

## 失敗に気づく

`hang-detector.sh` が次の異常を知らせ、`list-anomalies.sh` の一覧に載せます。どれも検証側の異常なので、`hang-detector.sh` は終了コード 3(警告終了)で終わります。同じ異常を知らせるのは 1 回だけです。正常終了(0)にしたいときは、`hang-detector.env` に `BACKGROUND_ALERT_EXIT_CODE=0` を書きます。

| kind | 意味 | すること |
|---|---|---|
| `rapid-crosscheck-error` | 差分があった、または比較できなかった | `rapid-crosscheck-result.sh` で出力を見る。直したら[比較だけをやり直す](recovery.md#速報比較だけをやり直す) |
| `hang-suspected`(role が `rapid-crosscheck`) | 比較が長く終わらない(既定は 60 分) | worker と比較ツールの様子を見る |
| `compare-missing` | 両方が成功したのに、依頼が無い | 完了通知を手で送り直す(下記) |

完了通知は、同じ引数で何度送っても結果が変わりません。実行ログ `standard-runner.sh.log` と `facade.sh.log` で失敗した側を確かめ、送り直します。

```sh
rapid-crosscheck-runner.sh green-completed --run-id <run_id> --job-id <JOB_ID> --exit-code 0
```

worker が比較の途中で強制終了されると、その依頼は `RUNNING` のまま残ります。自動では再実行しません。`abort-rapid-crosscheck.sh` で中止してから、`background-rerun.sh --role rapid-crosscheck` でやり直します([異常の片付け方](recovery.md))。
