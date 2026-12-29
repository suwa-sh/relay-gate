# source: docs/specs/latest/実行監視業務/background 実行監視フロー/監視記録を保存する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 監視記録を保存する

  Scenario: 監視中の対象を初回記録する
    Given RAPID_CROSSCHECK_MODE=background で monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green の行が無い
    And 判定が MONITORING(job_id=JOB001 started_at=2026-08-30T11:30:05 elapsed_minutes=29 hang_detect_limit_minutes=60)で RELAY_GATE_NOW=2026-08-30T12:00:00Z である
    When hang-detector.sh が記録処理を実行する
    Then monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 target_type=background_slot monitor_status=MONITORING started_at=2026-08-30T11:30:05 elapsed_minutes=29 hang_detect_limit_minutes=60 hang_suspected_at=NULL alerted_at=NULL elapsed_minutes_at_alert=NULL judged_at=2026-08-30T12:00:00 の行が 1 件できる

  Scenario: ハング疑いの alert 行を出したことを記録する
    Given 同じ行が MONITORING で、判定が HANG_SUSPECTED(elapsed_minutes=74)、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When hang-detector.sh が stderr に "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" を出したあと記録処理を実行する
    Then 該当行は monitor_status=HANG_SUSPECTED_NOTIFIED hang_suspected_at=2026-08-30T12:45:00 alerted_at=2026-08-30T12:45:00 elapsed_minutes_at_alert=74 elapsed_minutes=74 になる

  Scenario: 通知後に正常終了した実行の警告時経過時間を残す(SPEC-008-03)
    Given 該当行が monitor_status=HANG_SUSPECTED_NOTIFIED elapsed_minutes_at_alert=74 で、green/exitcode.txt が 0 になり判定が COMPLETED(正常終了)、RELAY_GATE_NOW=2026-08-30T12:55:00Z である
    When hang-detector.sh が記録処理を実行する
    Then 該当行は monitor_status=COMPLETED elapsed_minutes=84 judged_at=2026-08-30T12:55:00 になり、hang_suspected_at=2026-08-30T12:45:00 と elapsed_minutes_at_alert=74 は保持される

  Scenario: 通知後に中止された slot 実行を中止済みで終端する(SPEC-008-03)
    Given 該当行が monitor_status=HANG_SUSPECTED_NOTIFIED elapsed_minutes_at_alert=74 で、abort-green.sh により green/aborted.txt が書かれ(green/exitcode.txt は無い)、判定が COMPLETED(中止済み)である
    When hang-detector.sh が記録処理を実行する
    Then 該当行は monitor_status=COMPLETED になり hang_suspected_at と elapsed_minutes_at_alert=74 は保持され、以後の定期実行でこの run_id / role は再判定されない

  Scenario: off では判定結果を実行ログに残し通知済み状態を印で持つ(SPEC-008-03)
    Given RAPID_CROSSCHECK_MODE=off で管理 DB が存在しない
    And run_id=20260830T113000-JOB001-3f9a1c2e(job_id=JOB001)の green/started-at.txt が 2026-08-30T11:30:05Z で RELAY_GATE_NOW=2026-08-30T11:59:30Z であり、判定が MONITORING(elapsed_minutes=29 hang_detect_limit_minutes=60)である
    When hang-detector.sh が記録処理を実行する
    Then 管理 DB への接続は行われず、hang-detector.sh.log に "INFO monitor record run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 target_type=background_slot monitor_status=MONITORING started_at=2026-08-30T11:30:05 elapsed_minutes=29 limit_minutes=60 hang_suspected_at=- alerted_at=- elapsed_minutes_at_alert=- judged_at=2026-08-30T11:59:30" が残る
    And alert 行を出していないため、$RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green は作られない
    When RELAY_GATE_NOW=2026-08-30T12:45:00Z で判定が HANG_SUSPECTED になり、hang-detector.sh が alert 行を出す
    Then hang-detector.sh.log に "monitor_status=HANG_SUSPECTED_NOTIFIED" と "elapsed_minutes_at_alert=74" を含む "INFO monitor record run_id=20260830T113000-JOB001-3f9a1c2e role=green" で始まる行が残り、通知済みの印の中身は "HANG_SUSPECTED_NOTIFIED" + LF になる

  Scenario: 監視記録の保存で他テーブルは変更されない(SPEC-008-04)
    Given RAPID_CROSSCHECK_MODE=background で slot_executions / rapid_crosscheck_requests / parallel_runs の該当行が status=RUNNING である
    When hang-detector.sh が HANG_SUSPECTED の判定を記録する
    Then monitor_records だけが更新され、slot_executions / rapid_crosscheck_requests / parallel_runs の該当行は status=RUNNING のままである

  Scenario: UPSERT に失敗しても他の対象の記録は継続する
    Given RAPID_CROSSCHECK_MODE=background で監視対象が 2 件あり、1 件目の UPSERT 中に管理 DB がエラーを返す
    When hang-detector.sh が記録処理を実行する
    Then 2 件目の記録は行われ、hang-detector.sh の終了コードは保存の失敗では変わらず、stderr に "warn: monitor record save failed run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出る
    And 1 件目の行の monitor_status は変わらないが、通知済みの印は書かれているため、次の見回りで同じ異常を再び知らせない。監視記録は次に接続できた回に保存する
