# 適用構成定義フロー

## 概要

基盤適用設計者が、feature flag 設定(元の方針資料の 9 キー: slot ごとの実行モード・実装版・runner 割当、RAPID_CROSSCHECK_MODE(foreground / background / off)と速報クロスチェックの runner / worker 実体。加えて slot ジョブマップの場所を書く任意の 2 キー)、slot runner の実体スクリプト(relay-gate が提供する標準の slot runner、または特殊な接続のために自作した runner)、slot ごとのジョブマップ(CSV)、速報・確報の比較ツール起動コマンド(速報クロスチェック設定 / 確報クロスチェック worker 設定の env に 1 行)を設定所有区分に従って定義し、`validate-config.sh` で検証する。運用者はジョブスケジューラのジョブ定義を変更せずに、並行稼働・新実装の単独本番・次世代実装との並行稼働の各運用モードで業務ジョブを実行し、その応答と通知を受け取る。案件固有事項(外部 IF 方針・ネットワーク制約・ホスト配置)は適用構成文書に置き、relay-gate のスクリプトは変更しない。

## 所属 UC 一覧

| UC名 | アクター | 主な操作 | 関連情報 |
|------|---------|---------|---------|
| [feature flag を設定する](feature%20flag%20を設定する/spec.md) | 基盤適用設計者(提供者) | 元資料の 9 キー(BLUE_MODE / GREEN_MODE / RAPID_CROSSCHECK_MODE(いずれも foreground / background / off)、BLUE_IMPL / GREEN_IMPL、BLUE_RUNNER / GREEN_RUNNER、RAPID_CROSSCHECK_RUNNER / RAPID_CROSSCHECK_WORKER)と、slot ジョブマップの場所を書く任意の 2 キー(BLUE_JOB_MAP_CSV / GREEN_JOB_MAP_CSV。無い・空なら固定の名前)を env 形式で定義し `validate-config.sh --feature-flag` で検証する。設定版は持たない。両 slot foreground は拒否 | feature flag 設定、slot runner 割当 |
| [slot runner の実体スクリプトを割り当てる](slot%20runner%20の実体スクリプトを割り当てる/spec.md) | 基盤適用設計者(提供者)/ 現行実装・新実装(外部) | 起動方式・ホスト・OS・プロトコルを閉じ込めた runner 実体を BLUE_RUNNER / GREEN_RUNNER に割り当てる。ローカル実行と SSH 実行で足りる slot には relay-gate が提供する標準の slot runner(`runners/standard-runner.sh`。1 つの実体を両 slot に割り当てる)をそのまま割り当て、特殊な接続の slot だけ自作の runner を割り当てる。runner IF と Runner Result Contract への適合を検証する | slot runner 割当、feature flag 設定、適用構成文書 |
| [slot ごとのジョブマップを定義する](slot%20ごとのジョブマップを定義する/spec.md) | 基盤適用設計者(提供者)/ リモート実行ホスト(外部) | slot ごとに JOB_ID → host・user(ローカル実行では省略可)・work_dir・script・fixed_params(JSON 配列を格納する CSV セル)・hang_detect_limit_minutes(+ 末尾の任意列 credential_ref / map_version)を CSV(1 行目ヘッダー、1 行 1 job_id)で定義し `validate-config.sh --job-map` で検証する。実装版の列は持たない | ジョブマップ、ハング検知上限設定、適用構成文書 |
| [クロスチェックのジョブマップと比較定義を定義する](クロスチェックのジョブマップと比較定義を定義する/spec.md) | 基盤適用設計者(提供者)/ 比較ツール(外部) | 速報クロスチェック設定(rapid-crosscheck.env)に速報の比較ツール起動コマンドを 1 行で定義し `validate-config.sh --rapid-crosscheck` で検証する。確報クロスチェック worker 設定(final-crosscheck.env)の比較ツール起動コマンドは `--final-crosscheck` で検証する。検証は起動コマンドのコマンド部分が絶対パスで実行可能であること(速報は `{job_id}` を含むこと)を確認する | 速報クロスチェック設定、確報クロスチェック worker 設定、適用構成文書 |
| [切り替えた運用モードで業務ジョブを実行する](切り替えた運用モードで業務ジョブを実行する/spec.md) | 運用者(受益者)/ ジョブスケジューラ(外部) | 定義済みの設定に基づき、ジョブ定義を変更せずに各運用モードで業務ジョブを実行し、ジョブスケジューラ応答とハング検知ジョブの異常終了の知らせと異常の一覧で異常を確かめる。入口は起動スクリプト(relay-gate.sh)の 1 つで、コンテナを使うかどうかは、その設定 1 か所で人が選ぶ。読む UC で状態を変更しない | feature flag 設定、ジョブ起動要求、ジョブスケジューラ応答、監視記録 |

feature flag / runner 割当 / slot ジョブマップ / 速報・確報の比較ツール起動コマンド / 運用はいずれも tier-facade が検証する。

## UC 横断データフロー

BUC 内の UC 間で情報がどう流れるかを示す。情報がどの UC で作成(C)・参照(R)・更新(U)されるかを明記する。この BUC は設定ファイルの定義・検証が中心で、RDB には触れない。

### データフロー図

```mermaid
graph LR
  DOC["適用構成文書(適用側が所有)"]
  UC1["feature flag を設定する"]
  UC2["slot runner の実体スクリプトを割り当てる"]
  UC3["slot ごとのジョブマップを定義する"]
  UC4["クロスチェックのジョブマップと比較定義を定義する"]
  UC5["切り替えた運用モードで業務ジョブを実行する"]
  EXEC["実装切替ジョブ実行フロー(別 BUC)"]
  RAPID["速報クロスチェックフロー(別 BUC)"]
  FINAL["確報クロスチェックフロー(別 BUC)"]
  MON["background 実行監視フロー(別 BUC)"]

  DOC -->|"runner 実体の所在 / ホスト配置"| UC2
  DOC -->|"ホスト配置 / 実行ユーザー方針"| UC3
  DOC -->|"外部 IF 方針 / ネットワーク制約"| UC4
  UC2 -->|"slot runner 割当(BLUE_RUNNER / GREEN_RUNNER)"| UC1
  UC1 -->|"feature flag 設定(運用モード)"| UC5
  UC1 -->|"feature flag 設定(実装版 BLUE_IMPL / GREEN_IMPL、速報 runner / worker 実体を含む)/ slot runner 割当"| EXEC
  UC3 -->|"ジョブマップ / ハング検知上限設定"| EXEC
  UC3 -->|"hang_detect_limit_minutes"| MON
  UC4 -->|"速報の比較ツール起動コマンド"| RAPID
  UC4 -->|"確報の比較ツール起動コマンド"| FINAL
  UC5 -->|"ジョブ起動要求(不変のジョブ定義)"| EXEC
  EXEC -->|"ジョブスケジューラ応答"| UC5
  MON -->|"ハング検知ジョブの終了コード / alert 行"| UC5
```

### 情報 CRUD マトリクス

列の UC は feature flag → runner 割当 → slot ジョブマップ → クロスチェック定義 → 運用の順。`R(間接)` は relay-gate が読まず、定義の根拠としてだけ参照することを示す。

| 情報名 | feature flag を設定する | slot runner の実体スクリプトを割り当てる | slot ごとのジョブマップを定義する | クロスチェックのジョブマップと比較定義を定義する | 切り替えた運用モードで業務ジョブを実行する |
|--------|:---:|:---:|:---:|:---:|:---:|
| feature flag 設定 | C / U | U(BLUE_RUNNER / GREEN_RUNNER) | - | - | R |
| slot runner 割当 | R | C / U | - | - | - |
| ジョブマップ | - | - | C / U | - | - |
| ハング検知上限設定 | - | - | C / U | - | - |
| 速報クロスチェック設定 | - | - | - | C / U | - |
| 確報クロスチェック worker 設定 | - | - | - | C / U | - |
| 適用構成文書 | - | R(間接) | R(間接) | R(間接) | - |
| ジョブ起動要求 | - | - | - | - | R |
| ジョブスケジューラ応答 | - | - | - | - | R |
| 監視記録 | - | - | - | - | R(間接。ハング検知ジョブの alert 行として受け取る) |

## 状態遷移全体図

この BUC の UC は状態を遷移させない(状態.tsv にこの BUC の UC を遷移 UC とする行は無い)。設定を読む遷移は各 BUC の buc-spec を参照する。

- [実装切替ジョブ実行フロー](../../実装切替業務/実装切替ジョブ実行フロー/buc-spec.md): feature flag 設定・slot runner 割当・ジョブマップを読む(並行稼働実行 / slot 実行 / 速報実行の完了状況)
- [速報クロスチェックフロー](../../クロスチェック業務/速報クロスチェックフロー/buc-spec.md): 速報の比較ツール起動コマンドを読む(クロスチェック依頼・速報)
- [確報クロスチェックフロー](../../クロスチェック業務/確報クロスチェックフロー/buc-spec.md): 確報の比較ツール起動コマンドを読む(クロスチェック依頼・確報)
- [background 実行監視フロー](../../実行監視業務/background%20実行監視フロー/buc-spec.md): hang_detect_limit_minutes を読む(監視状態)

### 運用モード切替の参考図(RDRA 状態モデルではない)

feature flag の組合せで表現する運用モードの切り替え順序を示す。

```mermaid
stateDiagram-v2
  [*] --> 並行稼働: feature flag を設定する(blue foreground / green background / 速報 background)
  並行稼働 --> 新実装の単独本番: feature flag を設定する(blue off / green foreground / 速報 off)
  新実装の単独本番 --> 次世代実装との並行稼働: slot runner の実体スクリプトを割り当てる + feature flag を設定する(blue background / green foreground / 速報 background)
  次世代実装との並行稼働 --> 新実装の単独本番: feature flag を設定する(runner を次世代に入れ替えて単独本番へ)
  並行稼働 --> 並行稼働: 切り替えた運用モードで業務ジョブを実行する
  新実装の単独本番 --> 新実装の単独本番: 切り替えた運用モードで業務ジョブを実行する
  次世代実装との並行稼働 --> 次世代実装との並行稼働: 切り替えた運用モードで業務ジョブを実行する
```

## BUC 内共有条件一覧

BUC 内の複数 UC で共有される条件の一覧。分母は BUC.tsv でこの BUC に紐づく条件。

| 条件名 | 条件の説明 | 適用 UC |
|--------|----------|--------|
| 設定所有区分 | 実装スロットと runner の割当・実装版は feature flag が、実行先とハング検知上限は該当 slot のジョブマップが、速報・確報の比較ツール起動コマンドは速報クロスチェック設定 / 確報クロスチェック worker 設定が、ハング検知定期ジョブの管理 DB 接続参照名はハング検知定期ジョブ設定が、ハウスキープの保持日数と管理 DB 接続参照名はハウスキープ設定が、外部 IF 方針・ネットワーク制約・ホスト配置・hang_detect_limit_minutes の調整記録は適用文書が所有する | feature flag を設定する, slot runner の実体スクリプトを割り当てる, slot ごとのジョブマップを定義する, クロスチェックのジョブマップと比較定義を定義する, 切り替えた運用モードで業務ジョブを実行する |
| foreground slot 排他 | blue と green の両方が foreground の構成は許可しない。foreground × foreground の組合せのみ拒否する | feature flag を設定する, 切り替えた運用モードで業務ジョブを実行する |
| facade の責務限定 | ジョブスケジューラは facade に JOB_ID [PARAM...] だけを渡す。facade は比較対象や実装固有の起動方式を判断せず、slot と mode の選択と foreground 結果の応答だけを行う | slot runner の実体スクリプトを割り当てる, 切り替えた運用モードで業務ジョブを実行する |

## BUC 内共有バリエーション一覧

BUC 内の複数 UC で共有されるバリエーションの一覧(UC spec のバリエーション一覧を集約)。

| バリエーション名 | 値 | 適用 UC |
|----------------|---|--------|
| 設定所有区分 | feature flag、slot ジョブマップ、速報クロスチェック設定、確報クロスチェック worker 設定、ハング検知定期ジョブ設定、適用文書 | feature flag を設定する, slot runner の実体スクリプトを割り当てる, slot ごとのジョブマップを定義する, クロスチェックのジョブマップと比較定義を定義する, 切り替えた運用モードで業務ジョブを実行する |
| 実装スロット | blue、green | feature flag を設定する, slot runner の実体スクリプトを割り当てる, slot ごとのジョブマップを定義する, 切り替えた運用モードで業務ジョブを実行する |
| 運用モード | 並行稼働、新実装の単独本番、次世代実装との並行稼働 | feature flag を設定する, slot runner の実体スクリプトを割り当てる, 切り替えた運用モードで業務ジョブを実行する |
| slot 実行モード | foreground、background、off | feature flag を設定する, 切り替えた運用モードで業務ジョブを実行する |
| 速報クロスチェックモード | foreground、background、off | feature flag を設定する, 切り替えた運用モードで業務ジョブを実行する |
