# 変更サマリ

- event_id: 20261229_130139_feedback_production_first_policy
- trigger_event: arch:20261229_130137_feedback_production_first_policy(usdm / rdra: 20261229_130133_feedback_production_first_policy、nfr: 20261229_130135_feedback_production_first_policy)
- 生成日時: 2026-12-29T13:01:39Z
- feedback request: 20261228_production_first_policy(direct work unit: なし / causal work unit: CR-PF-001#1, CR-PF-002#1, CR-PF-003#1, CR-PF-004#1, CR-PF-005#1, CR-PF-006#1, CR-PF-007#1, CR-PF-008#1。packet: docs/pipeline/feedback-runs/20261228_production_first_policy/stage-packets/infrastructure.md)
- mode: 差分更新(infra-event-diff.yaml。MCL product-design の全量再実行なし: skipped_targeted_update)

## 変わったこと

- `docs/mcl/product/input/product-input.yaml`: 監視の説明とジョブスケジューラの説明を、失敗で知らせる範囲(本番に関わる異常だけ)、検証側の異常の既定(正常終了)、任意の通知コマンドに合わせた。product-input.yaml(イベント直下のコピー)も同一内容。translation のフィールドは不変
- `docs/mcl/product/output/product-impl-onprem.yaml`: ジョブスケジューラ側の設定例の終わり方を、正常終了 / 失敗(設定で選んだ場合は警告終了も)に直し、業務ジョブの置き換え先を入口の relay-gate.sh にした
- `docs/mcl/product/output/product-mapping-onprem.yaml`: 業務ジョブの置き換え先と配置の説明を、入口の relay-gate.sh に合わせた
- `docs/mcl/product/output/product-observability.yaml`: アラートの条件と宛先を、検証側の異常は異常の一覧と標準エラー、本番に関わる異常は見回りの失敗に直した
- `docs/mcl/product/output/product-workload-model.yaml`: 通知の経路を直し、必要なコマンドに flock と setsid を加え、標準はコンテナなしで、コンテナ(Podman、Docker など)は選べる構成と書き、置き換え先を入口の relay-gate.sh にした
- `infra/product/onprem/README.md`: 構築手順に、版を入れ替えたらスモークテストとして業務ジョブを 1 つ動かすことと、設定やジョブマップを変えるたびに validate-config.sh を通すことを足した

## 変えなかったこと

- `infra/product/onprem/ansible/`: 構築するホスト・ロール・設定ファイルの置き場は変わらない。イメージの作成は利用側の任意で、構築手順には足さない
- `docs/mcl/product/output/product-cost-hints.yaml`: コストの前提は変わらない
- `docs/cloud-context/`: 適合の判定・対象構成の図・選定の記録は、変わった記述に触れていない

## 変更要求ごとの判定

- CR-PF-001(本番側を先に起動し、検証側の不備で本番を止めない): 変更なし。起動順の変更は同じ実行ホストの中の処理の組み立てで、ホスト・経路・ミドルウェアは変わらない
- CR-PF-002(標準はコンテナなしのまま、コンテナでも使えるようにし、番人を置く): 標準はコンテナなしで、コンテナ(Podman、Docker など)を選べる構成とすることと、必要なコマンド(flock / setsid)を、ワークロードモデルの前提へ反映した
- CR-PF-003(起動スクリプトを入口にし、実行 ID を決める): 変更なし。起動先の切り替えは起動スクリプトの設定で行う。ジョブ定義の置き換え先を relay-gate.sh に直した
- CR-PF-004(同じジョブの重なりは、ジョブスケジューラに任せる): 変更なし。重なりを確かめないため、構築物・権限・経路は変わらない
- CR-PF-005(中断の要求を、本番の実際の処理まで届ける): 変更なし。停止の処理は既存の SSH の経路と実行ユーザーで行い、新しい経路や権限は増えない
- CR-PF-006(途中で切れたときは、結果不明として返し、後で確かめられるようにする): 変更なし。記録の読み取りは既存の SSH の経路で行う。実行先の記録の置き場は実行ユーザーのホーム直下で、構築物は増えない
- CR-PF-007(見回りの対象に、本番側の異常を加える): 見回りの検知の対象と終わり方の変更を、監視とアラートの記述(product-observability / product-input)へ反映した
- CR-PF-008(知らせ方を 3 つにし、失敗で知らせる範囲を絞る): 失敗で知らせる範囲、異常の一覧、任意の通知コマンド、設定で選ぶ警告終了を、アラートの宛先とジョブスケジューラ側の設定の記述へ反映した
