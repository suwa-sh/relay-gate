# RelayGate

既存実装(blue)と新実装(green)を、ジョブスケジューラの同じジョブ定義から並行稼働させ、クロスチェックで検証しながら段階的に切り替えるためのストラングラーファサード型実行基盤。

[![ci](https://github.com/suwa-sh/relay-gate/actions/workflows/ci.yml/badge.svg)](https://github.com/suwa-sh/relay-gate/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

[English README](README.md)

> **ステータス**: 仕様策定フェーズ完了・実装進行中(仕様駆動・テスト先行のため、各ユースケースの実装が終わるまで CI のテストゲートは赤になります)。本番の経路(入口 `relay-gate.sh`、facade、標準 runner、停止の要求、SSH が切れたときの記録)、設定の検査、異常を見つけて知らせる見回り(`hang-detector.sh`)、異常の一覧(`list-anomalies.sh`)、古い記録の削除(`housekeep.sh`)、任意のコンテナでの実行、速報と確報のクロスチェック、中止とやり直しのコマンドは実装済みです。

## 概要

![RelayGate — strangler facade 型並行稼働ゲートウェイ](docs/assets/ogp.png)

バッチシステムの新実装への移行は、「新実装が現行と同じ振る舞いをする」ことを証明できないままでは切り替えられません。RelayGate は、ジョブスケジューラには従来どおり 1 つのジョブ定義を呼ばせたまま、feature flag 付きファサードが現行(blue)と新(green)の両実装を並行起動します。本番(foreground)側を先に起動し、検証(background)側を待ちません。スケジューラへは foreground 側の結果だけを返し、ジョブ単位の速報クロスチェックと日次全量の確報クロスチェックが両系の出力を比較することで、運用者は根拠を持って切り替えを判断できます。

エアーギャップ環境のオンプレミス Linux を対象とし、シェルスクリプト・SSH・RDB(ジョブキュー兼管理DB)だけで構成します。インターネット接続やクラウドサービスは不要です。

## 特徴

- **設定だけで切り替え** — 並行稼働と単独本番を feature flag(`BLUE_MODE` / `GREEN_MODE`)の変更だけで切り替えられ、ジョブ定義は変更不要
- **本番を優先** — foreground slot を最初に起動する。検証側の設定の不備や管理 DB の停止では、本番を止めない
- **スケジューラ契約の維持** — foreground slot の stdout・stderr・終了コードを、原則そのままジョブスケジューラへ中継。RelayGate 自身が返す終了コードは 0・2・3・6 だけ。RelayGate の都合で終わるとき(SSH の切断、停止の要求、結果不明)は 6 で終わり、何が起きたかと再実行してよいかを、標準エラーの最後の 1 行で知らせる。例外は CLI コマンド契約に記載
- **入口は 1 つ** — スケジューラも運用者も `relay-gate.sh` だけを呼ぶ。ジョブ定義は、コンテナのあるなしによらず同じ
- **要求に応じた停止** — 停止のシグナルや中止コマンドで、本番側を含めて業務処理を実際に止め、止まったことを確かめてから記録する
- **二段階の検証** — 原因調査用のジョブ単位速報クロスチェックと、リリース判断の正本となる日次全量確報クロスチェック
- **副作用のない見回り** — 定期検知が background 実行の異常と、本番側の異常(受け取り手の消失、実行の消失、結果不明、停止未確認)を通知するだけで、自動中止・自動リランは一切しない
- **異常の一覧** — `list-anomalies.sh` で、片付いていない異常、業務処理がまだ動いているか、本当の終了コードを確認できる。管理 DB が止まっていても使える
- **古い記録の削除** — 1 日 1 回の定期ジョブ(`housekeep.sh`)が、保持日数(既定 90 日)を過ぎた終了済みの実行の成果物と管理 DB の行を消す。終わっていない実行は消さない
- **追跡可能なリラン** — リランは元の `execution-spec.json` を正本として再現し、`run_id` → `parent_run_id` の連鎖で実行系譜を追跡できる
- **コンテナは任意** — 標準はホストで直接動かす。コンテナ(Podman、Docker など)での実行は設定で選べ、小さな最初のプロセス(`entrypoint.sh`)とイメージ作成ガイドが付く

## アーキテクチャ

```mermaid
flowchart LR
  Scheduler[ジョブスケジューラ] --> Entry[relay-gate.sh]
  Entry --> Facade[RelayGate facade]
  Facade --> Blue[Blue slot: 現行実装]
  Facade --> Green[Green slot: 新実装]
  Blue --> Rapid[速報クロスチェック]
  Green --> Rapid
  Scheduler --> Final[確報クロスチェック]
  Scheduler --> Hang[ハング検知]
  Rapid --> Operator[運用者]
  Final --> Operator
  Hang --> Operator
```

入口は `relay-gate.sh` の 1 つだけです。本番用に facade を起動し、検証を別に起動して、本番の結果を返します。facade は feature flag で slot を選択し、foreground の結果だけを中継します。クロスチェック worker は RDB のジョブキューを lease / claim の排他制御で poll します。全体モデル(C1〜C4・データモデル・状態遷移)は `docs/README.md` を参照してください。

## Getting Started

ランタイムは一部だけ実装済みです。本番の経路(`relay-gate.sh`、facade、標準 runner)、設定の検査、異常を見つける見回り、異常の一覧、古い記録の削除はあり、クロスチェック、ほかの運用コマンドはまだありません。現時点では、仕様一式を確認できます:

```bash
git clone https://github.com/suwa-sh/relay-gate.git
cd relay-gate
less docs/README.md
```

仕様は [`docs/README.md`](docs/README.md) から読み始めてください。

動かすサーバーには `bash`・`flock`・`setsid` と一般的な基本コマンドが必要です(SSH 先を使うときは `ssh`、管理 DB を使うときは `psql`)。一覧と、確かめるための 1 行は[利用者向けガイド](docs/guide/container-images.md)にあります。

## ドキュメント

| ドキュメント | 要約 |
|---|---|
| [`docs/README.md`](docs/README.md) | 全仕様成果物(USDM / RDRA / NFR / アーキテクチャ / インフラ / デザイン / 仕様)の自動生成ナビゲーション |
| [`docs/guide/job-selection.md`](docs/guide/job-selection.md) | 利用者マニュアル: relay-gate 経由にするジョブの選び方と、本番が入力を片づけるときの扱い |
| [`docs/guide/rapid-crosscheck.md`](docs/guide/rapid-crosscheck.md) | 利用者マニュアル: 速報クロスチェックの設定、比較ツールの決まり、worker の動かし方、結果の見方 |
| [`docs/guide/final-crosscheck.md`](docs/guide/final-crosscheck.md) | 利用者マニュアル: リリースの判断に使う日次の確報クロスチェックの設定、動かし方、結果の読み方 |
| [`docs/guide/background-order.md`](docs/guide/background-order.md) | 利用者マニュアル: 検証側の順番。本番の実績に合わせるしくみと、前の検証側が失敗したときの扱い |
| [`docs/guide/recovery.md`](docs/guide/recovery.md) | 利用者マニュアル: 異常の片付け方。中止、検証側と比較のやり直し、履歴の見方、ハング検知の上限の見直し |
| [`docs/guide/container-images.md`](docs/guide/container-images.md) | 利用者マニュアル: 必要なコマンドの確認、コンテナで動かすときのイメージの作り方、導入と更新のたびに確かめること |
| [`docs/specs/latest/`](docs/specs/latest/) | 実装の正本: ユースケース仕様、CLI コマンド契約、RDB スキーマ |
| [`docs/development/README.md`](docs/development/README.md) | 開発者マニュアル: 開発環境セットアップ・テスト 4 段・仕様駆動ワークフロー |
| [`docs/todo.md`](docs/todo.md) | 保留判断の記録(保守的な既定値で確定済み。実運用値の判明時に見直し) |
| [Issues](https://github.com/suwa-sh/relay-gate/issues) | ヘルプ・問い合わせ |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | コントリビュート方法 |
