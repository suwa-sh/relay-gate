# source: docs/specs/latest/実行監視業務/background 実行監視フロー/監視記録を保存する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 監視記録を保存する - 実行監視・復旧ティア

  Scenario: 初回判定で行を INSERT する
    Given RAPID_CROSSCHECK_MODE=background で monitor_records が空である
    And facade/20260830T113000-JOB001-3f9a1c2e/ の green が MONITORING と判定される(elapsed_minutes=29 limit=60)
    When `hang-detector.sh` を実行する
    Then monitor_records に (run_id=20260830T113000-JOB001-3f9a1c2e, role=green) の行が 1 件あり monitor_status=MONITORING elapsed_minutes=29 hang_detect_limit_minutes=60 である

  Scenario: 2 回目の判定で同じ行を UPDATE する
    Given 前のシナリオの後、5 分経過して elapsed_minutes=34 になった
    When `hang-detector.sh` を再実行する
    Then monitor_records の行数は 1 のままで、該当行は elapsed_minutes=34 に更新され judged_at が進む

  Scenario: 通知後正常終了でも警告時経過時間を保持する
    Given 該当行が HANG_SUSPECTED_NOTIFIED hang_suspected_at=2026-08-30T12:45:00 elapsed_minutes_at_alert=74 で、green/exitcode.txt に 0 が書かれた
    When `hang-detector.sh` を実行する
    Then 該当行は monitor_status=COMPLETED で hang_suspected_at=2026-08-30T12:45:00 elapsed_minutes_at_alert=74 のままである

  Scenario: 中止済みの slot 実行は COMPLETED で終端する
    Given 該当行が HANG_SUSPECTED_NOTIFIED で、green/exitcode.txt が無く green/aborted.txt が書かれた
    When `hang-detector.sh` を実行する
    Then 該当行は monitor_status=COMPLETED になり、次回の `hang-detector.sh` はこの行を走査対象にしない

  Scenario: off では管理 DB に触れない
    Given RAPID_CROSSCHECK_MODE=off でハング検知定期ジョブ設定の HANG_DB_CONN_REF が未設定である
    When `hang-detector.sh` を実行する
    Then 終了コード 0 で、hang-detector.sh.log に "INFO monitor record run_id=20260830T113000-JOB001-3f9a1c2e role=green" で始まる行が残る
