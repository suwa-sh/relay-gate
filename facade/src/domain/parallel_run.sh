#!/usr/bin/env bash
# domain: ParallelRun(並行稼働実行の RUNNING → COMPLETED の遷移可否)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/
#       spec.md「状態遷移一覧」(並行稼働実行)「分岐条件一覧」(速報クロスチェック有効判定)
# 依存: domain/feature_flag.sh

# shellcheck disable=SC2034  # 呼び出し元が実行ログの from= / to= に使う
PARALLEL_RUN_STATUS_RUNNING="RUNNING"
# shellcheck disable=SC2034
PARALLEL_RUN_STATUS_COMPLETED="COMPLETED"

# 中継完了で並行稼働実行を COMPLETED にするか(事前条件: RAPID_CROSSCHECK_MODE が off 以外。off では parallel_run が存在しない。
# status=RUNNING であることは条件付き UPDATE が確かめる)
# 引数: rapid_crosscheck_mode
parallel_run_completes_on_relay() {
  feature_flag_mode_is_active "$1"
}
