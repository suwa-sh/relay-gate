# 必要なコマンドの確認と、コンテナで動かすときのイメージの作り方

relay-gate の標準は、コンテナを使わずにサーバーで直接動かす形です。この文書の「1. 必要なコマンド」と「7. 導入と更新のたびに確かめること」は、コンテナを使わないときも読んでください。残りは、業務ジョブをコンテナ(Podman、Docker)で動かすときのものです。

relay-gate は完成したイメージを配布しません。イメージの作成、名前とタグ、保管は、利用側で行います。

## 1. 必要なコマンド

| 使うとき | コマンド |
|---|---|
| 必ず | `bash awk basename cat chmod cp cut date dirname env find flock grep head id ln ls mkdir mkfifo mktemp mv od ps readlink realpath rm rmdir sed setsid sleep sort stat tail tee timeout touch tr uniq wc xargs` |
| SSH 先の実装を使う | `ssh` |
| 管理 DB を使う | `psql` |

bash は 5.0 以上が必要です。ほかは GNU coreutils、grep、sed、findutils、procps、util-linux を前提にしています。BusyBox の同名のコマンドでは、オプションが足りずに動かないことがあります。

次の行で、足りないコマンドを調べられます。コンテナを使わないサーバーでも、イメージの中でも、同じ行を使います。足りなければ、名前を全部 `missing: ...` の 1 行で標準エラーに出し、終了コード 1 で終わります。何も出なければ、そろっています。

```sh
sh -c 'm=; for c in bash awk basename cat chmod cp cut date dirname env find flock grep head id ln ls mkdir mkfifo mktemp mv od ps readlink realpath rm rmdir sed setsid sleep sort stat tail tee timeout touch tr uniq wc xargs "$@"; do command -v "$c" >/dev/null 2>&1 || m="$m $c"; done; [ -z "$m" ] || { echo "missing:$m" >&2; exit 1; }; bash -c "((BASH_VERSINFO[0] >= 5))" || { echo "missing: bash>=5.0" >&2; exit 1; }' check
```

SSH 先や管理 DB も使うときは、行の最後に `ssh psql` を足します。確かめるのは、名前と bash の版だけです。

## 2. コンテナで動かすときの形

業務処理のイメージに、relay-gate のイメージを `/opt/relay-gate` へ読み取り専用で重ねて起動します。2 つを別のイメージにしておくと、片方だけを入れ替えられます。

```mermaid
flowchart LR
  scheduler[ジョブスケジューラ] --> launcher["relay-gate.sh(サーバー)"]
  launcher --> prod["本番のコンテナ<br/>entrypoint.sh と業務処理"]
  launcher -. 終わりを待たない .-> verify["検証のコンテナ<br/>新実装の業務処理"]
  prod --> records[("設定・成果物・実行ログ<br/>(サーバーのディレクトリ)")]
  verify --> records
```

- ジョブ定義は、コンテナを使わないときと同じ `relay-gate.sh JOB_ID [PARAM...]` のままです
- コンテナはジョブごとに作り、終わったら消します。本番と検証は別のコンテナです
- 本番のコンテナの最初のプロセス(`entrypoint.sh`)は、中の `facade.sh` が落ちても業務処理の終わりを待ち、本当の終了コードを返します
- 業務処理が終わるとコンテナも終わるので、業務処理が後に残した常駐プロセスは一緒に止まります

重ねて起動するには、Docker なら 28.0 以降と containerd image store が必要です。Podman 4.9.3 と Docker 29.10.2 で動作を確かめています。SELinux が有効なサーバー(AlmaLinux 9。rootless の Podman 5.8 と、`selinux-enabled` を有効にした Docker 29.10.2)でも確かめています。このときは、[マウントする場所にラベルを付けます](#selinux-が有効なサーバー)。

## 3. イメージを作る

ひな形は [`container/Containerfile`](../../container/Containerfile) です。リポジトリのルートで作ります。`podman` は `docker` に読み替えられます。

```sh
podman build -f container/Containerfile --target relay-gate \
  --build-arg JOB_IMAGE=<業務処理のイメージ>:<タグ> \
  -t <relay-gate のイメージ>:<タグ> .
```

作成の途中で、業務処理のイメージに「1. 必要なコマンド」がそろっているかを確かめます。足りなければ、名前を出して作成が失敗します。SSH 先や管理 DB を使うときは `--build-arg EXTRA_COMMANDS="ssh psql"` を足します。新旧の業務処理が別のイメージにあるときは、それぞれを `JOB_IMAGE` にして 1 回ずつ作り、両方を確かめてください。

### 起動時に重ねられないとき

Docker 27 以前などでは、業務処理のイメージに relay-gate を合成したイメージを作ります。`--target combined` に変えて作り、`relay-gate.env` では `RELAY_GATE_IMAGE=none` とし、`JOB_IMAGE` に合成したイメージを書きます。

### 業務処理のイメージにコマンドを足せないとき

relay-gate のイメージに、使うコマンドをライブラリごと同梱できます(任意)。`--target relay-gate-tools` に変え、取り出し元のイメージを `--build-arg TOOLS_IMAGE=<イメージ>:<タグ>` で渡します。

- 取り出し元には、glibc 2.33 以上で、上の一覧のコマンドが全部入っているイメージを選びます
- 業務処理のイメージには `/bin/sh` と `/usr/bin/env` が必要です
- 同梱したコマンドは relay-gate だけが使います。業務処理から見える `PATH` は、元のイメージの値のままです
- `psql` は、ディストリビューションによっては別のプログラムを呼ぶスクリプトです。その場合、`EXTRA_COMMANDS=psql` での作成は失敗します
- bash の静的リンク版は、イメージによって異常終了したため勧めません

## 4. 起動の設定

サーバーの同じディレクトリに、`facade/bin/relay-gate.sh` と `relay-gate.env` を置きます。

```sh
# relay-gate.env
LAUNCH_WITH=podman
RELAY_GATE_IMAGE=<relay-gate のイメージ>:<タグ>
JOB_IMAGE=<業務処理のイメージ>:<タグ>
RELAY_GATE_CONFIG_DIR=/srv/relay-gate/config
RELAY_GATE_ARTIFACT_ROOT=/srv/relay-gate/var
RELAY_GATE_LOG_DIR=/srv/relay-gate/log
CONTAINER_ARGS_FILE=/srv/relay-gate/container-args
```

- 新旧の業務処理が別のイメージにあるときは、`JOB_IMAGE_BLUE` と `JOB_IMAGE_GREEN` で slot ごとに指定できます
- `LAUNCH_WITH=host` に戻すと、コンテナを使わない動かし方に戻ります
- `feature-flag.env` の runner は、コンテナの中のパスで書きます(例: `BLUE_RUNNER=/opt/relay-gate/facade/runners/standard-runner.sh`、`RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck/bin/rapid-crosscheck-runner.sh`)

## 5. マウントするもの

| もの | 指定のしかた |
|---|---|
| 設定とジョブマップ、成果物、実行ログ | `relay-gate.env` の 3 つの場所。`relay-gate.sh` が、サーバーと同じパスでコンテナに見せる(設定は読み取り専用) |
| SSH の鍵と known_hosts、業務データなど | `CONTAINER_ARGS_FILE` に書く |

`CONTAINER_ARGS_FILE` は、コンテナを作るコマンドに足す引数を 1 行に 1 つ書くファイルです。空行と `#` で始まる行は飛ばします。シェルとしては解釈しないので、引用符や変数は使えません。本番と検証の両方のコンテナに付きます。

```text
# SSH の鍵と known_hosts
--volume=/srv/relay-gate/ssh:/root/.ssh:ro
# 業務データ
--volume=/srv/data:/srv/data
# タイムゾーンと、ジョブスケジューラから渡される環境変数
--env=TZ=Asia/Tokyo
--env=BUSINESS_DATE
```

- 成果物と実行ログの場所は、必ずサーバーのディレクトリにします。コンテナの中だけに書くと、終わったときに消えます
- コンテナの中の利用者が、成果物と実行ログの場所に書けるようにします。サーバー側の `relay-gate.sh` と見回りも同じファイルを読むので、同じ利用者で動かすのが確実です。Docker では `--user=<uid>:<gid>` を足します
- サーバーの環境変数は、書いたものだけがコンテナに渡ります

### SELinux が有効なサーバー

SELinux が有効(Enforcing)なサーバーでは、マウントした場所にコンテナ用のラベルが無いと、コンテナの中から読み書きできません。**本番も `error: config file not found` で起動せず、終了コード 2 で終わります。** 設定、成果物、実行ログの 3 つの場所と、`CONTAINER_ARGS_FILE` でマウントする場所に、ラベルを付けます。

```sh
chcon -R -t container_file_t /srv/relay-gate/config /srv/relay-gate/var /srv/relay-gate/log
```

- 中に後から作られるファイルは、同じラベルを引き継ぎます
- ディレクトリを作り直すとラベルは消えます。残したいときは `semanage fcontext` で決まりを登録し、`restorecon -R` で付け直します
- 付けたら、スモークテストで 1 ジョブ動かして確かめます
- Docker は、デーモンの設定 `selinux-enabled` が無効(既定)なら、コンテナが SELinux の制限を受けないので、ラベルが無くても動きます。有効にしているときは、Podman と同じくラベルが要ります

## 6. 運用の決まり

- タグに `latest` を使わない。どの版で動いたかが分からなくなるためです
- 一つ前のイメージを、サーバーに残しておく。異常があったときは、`relay-gate.env` のタグを戻します
- ジョブの実行中に、イメージやコンテナを掃除しない。起動時にイメージを取りに行くこともしません(`--pull=never`)
- コンテナを手で止めるときは、停止の待ち時間を短くしない。`relay-gate.sh` は、`job-runtime.env` の `STOP_TIMEOUT_SEC` に 60 秒を足した値を付けて起動します(Podman と Docker の既定は 10 秒です)。`-t` を付けずに `podman stop` を使えば、この値で待ちます

## 7. 導入と更新のたびに確かめること

コンテナを使うかどうかにかかわらず、次の 2 つを行います。

1. **relay-gate の版を入れ替えたら**(コンテナではイメージを替えたら)、本番に使う前に、スモークテストとして業務ジョブを 1 つ `relay-gate.sh` から動かし、終了コードと成果物を確かめます
2. **設定ファイルやジョブマップを変えるたびに**、`validate-config.sh` を通します

どちらかで異常が見つかったら、その版や変更を使い続けず、一つ前の版や変更前の内容に戻します。OS の更新、ディスクの満杯、マウントの外れ、SSH の鍵の期限のように、後から起きる変化は、この確認では防げません。

コンテナで動かすときは、`validate-config.sh` も同じイメージの中で動かします。runner のパスを、コンテナの中で確かめるためです。

```sh
podman run --rm --pull=never \
  --mount=type=image,source=<relay-gate のイメージ>:<タグ>,destination=/opt/relay-gate \
  --mount=type=bind,source=/srv/relay-gate/config,destination=/srv/relay-gate/config,readonly \
  --env=RELAY_GATE_CONFIG_DIR=/srv/relay-gate/config \
  --entrypoint=/opt/relay-gate/facade/bin/validate-config.sh \
  <業務処理のイメージ>:<タグ> --feature-flag /srv/relay-gate/config/feature-flag.env
```
