# source: docs/specs/latest/実行復旧業務/background 側リランフロー/リラン結果を parent_run_id で追跡する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: リラン結果を parent_run_id で追跡する - 実行監視・復旧ティア

  Scenario: 元の実行を指定しても子孫を含めて出す
    Given parallel_runs に run_id=20260830T113000-JOB001-3f9a1c2e(parent_run_id NULL)と、それを親に持つ run_id=20260830T124500-JOB001-7b2d9e01 がある
    When `run-lineage.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コード 0 で stdout のデータ行は 2 行、1 行目の depth が 1、2 行目の depth が 0 である

  Scenario: 同じ元から role 違いで 2 回リランした場合は同 depth に 2 行出る
    Given parallel_runs に元の実行 R0 と、R0 を親に持つ R1(requested_at=2026-08-30T12:45:00, slot_executions green)と R2(requested_at=2026-08-30T13:00:00, rapid_crosscheck_requests のみ)がある
    When `run-lineage.sh --run-id R0 の run_id` を実行する
    Then depth 1 の行が requested_at 昇順で R1(role=green)、R2(role=rapid-crosscheck)の順に出る

  Scenario: --limit を超えると打ち切り警告を出す
    Given 系譜に 5 run がある
    When `run-lineage.sh --run-id {最新の run_id} --limit 3` を実行する
    Then 終了コード 0 で stdout のデータ行は 3 行、stderr に `warn: output truncated limit=3` が出る

  Scenario: --run-id 形式不正は終了コード 2
    When `run-lineage.sh --run-id abc` を実行する
    Then 終了コード 2 で stderr に `error: invalid value option=--run-id value=abc` が出る
