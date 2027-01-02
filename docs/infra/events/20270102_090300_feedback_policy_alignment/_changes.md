# 変更サマリ

- event_id: 20270102_090300_feedback_policy_alignment
- trigger_event: arch:20270102_090200_feedback_policy_alignment
- mode: 差分更新(MCL product-design の全量再実行なし)

## 変わったこと

- `docs/mcl/product/input/product-input.yaml`
- `docs/mcl/product/output/product-impl-onprem.yaml`
- `docs/mcl/product/output/product-observability.yaml`
- `docs/mcl/product/output/product-workload-model.yaml`
- `infra/product/onprem/ansible/roles/relay-gate-config/tasks/main.yml`
- `product-input.yaml`

どれも説明とコメントの文面だけ(終わり方の既定、HANG_SCAN_WINDOW_HOURS の既定 192、FINAL_POLL_LIMIT_SEC の既定 604800)。translation のフィールド、ホスト、ロール、経路は変わらない。
