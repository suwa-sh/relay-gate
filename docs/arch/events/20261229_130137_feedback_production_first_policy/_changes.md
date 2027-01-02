# 変更サマリ

- event_id: 20261229_130137_feedback_production_first_policy
- trigger_event: usdm:20261229_130133_feedback_production_first_policy, rdra:20261229_130133_feedback_production_first_policy, nfr:20261229_130135_feedback_production_first_policy
- 生成日時: 2026-12-29T13:01:37Z
- feedback request: 20261228_production_first_policy(direct work unit: なし / causal work unit: CR-PF-001#1, CR-PF-002#1, CR-PF-003#1, CR-PF-004#1, CR-PF-005#1, CR-PF-006#1, CR-PF-007#1, CR-PF-008#1。packet: docs/pipeline/feedback-runs/20261228_production_first_policy/stage-packets/architecture.md)
- mode: 差分更新(arch-design-diff.yaml)

マージ規則: 各一覧は `id` / `tier_id` / `entity_id` で照合し、diff の要素で置き換えた(diff の要素は latest の当該要素と同一の内容)。meta を本イベントの値へ更新した。

## 変更した要素

- domain_architecture.bounded_contexts: BC-004
- domain_architecture.context_map: CM-012
- domain_architecture.aggregate_hypotheses: AG-001, AG-004
- system_architecture.tiers: tier-facade, tier-ops
- system_architecture.cross_tier_policies: CTP-001, CTP-008, CTP-009
- system_architecture.cross_tier_rules: CTR-001, CTR-002
- system_architecture.diagram_mermaid
- app_architecture.tier_layers: tier-facade, tier-ops
- data_architecture.entities: E-014
- data_architecture.storage_mapping: E-014, E-021
- technology_context.constraints: 任意の通知コマンドを 1 つ起動できることを足した(diff の形式がこの節を扱わないため、ここに記録する)
- decisions/arch-decision-028.yaml: 新規

## 変更要求ごとの判定

- CR-PF-001(本番側を先に起動し、検証側の不備で本番を止めない): foreground を先に起動し、検証の受け持ちを切り離すことを、条件・方針・層の規則と判断記録 arch-decision-028 へ反映した
- CR-PF-002(標準はコンテナなしのまま、コンテナでも使えるようにし、番人を置く): コンテナでの実行を任意の構成として扱い、イメージの作成とコマンドの同梱を利用側の任意とすることを、facade ティアの説明(番人)と判断記録 arch-decision-028 へ反映した。ティアは増やしていない
- CR-PF-003(起動スクリプトを入口にし、実行 ID を決める): 業務ジョブの入口を起動スクリプトの 1 つにすることを、facade の責務の方針と判断記録 arch-decision-028 へ反映した
- CR-PF-004(同じジョブの重なりは、ジョブスケジューラに任せる): 同じジョブの重なりを確かめず、ジョブスケジューラの多重起動の制御に任せることと、結果不明・停止未確認の後の再実行は運用者が決めることを、起動順序の方針、判断記録 arch-decision-028 へ反映した
- CR-PF-005(中断の要求を、本番の実際の処理まで届ける): 中止コマンドが処理を止めて停止を確かめてから中止を記録し、foreground も中止できることを、用語「明示中止」と中止の可否・更新条件の方針へ反映した
- CR-PF-006(途中で切れたときは、結果不明として返し、後で確かめられるようにする): SSH が切れたらつなぎ直さずに結果不明とし、本当の終了コードは記録に残すことを、Runner Result の規則、終了コードの規約、判断記録 arch-decision-028 へ反映した
- CR-PF-007(見回りの対象に、本番側の異常を加える): 見回りが foreground の異常も見つけ、管理 DB が無くても続けることを、監視の用語・方針・層の規則へ反映した
- CR-PF-008(知らせ方を 3 つにし、失敗で知らせる範囲を絞る): 本番に関わる異常だけをジョブの失敗とし、検証側の異常は既定で一覧に残すことと、任意の通知コマンドを、監視の用語・提示の方針・層の規則へ反映した

元の方針資料(tmp/ 配下)はリポジトリに含まれないため、原文との照合はしていない。仕様に引用されている元の方針と食い違う 2 点は、2026-12-28 に利用者が承認した大方針を優先した。
