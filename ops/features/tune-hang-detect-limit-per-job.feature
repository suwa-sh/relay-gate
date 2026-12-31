# source: docs/specs/latest/実行監視業務/background 実行監視フロー/hang_detect_limit_minutes をジョブごとに調整する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: hang_detect_limit_minutes をジョブごとに調整する - 実行監視・復旧ティア

  Scenario: job_id で絞り込んで警告傾向を TSV で出す
    Given RAPID_CROSSCHECK_MODE=background で monitor_records に JOB001 × green の COMPLETED 行が 3 件(うち alerted_at 非 NULL が 2 件、elapsed_minutes_at_alert=75, 82)ある
    When `hang-detect-trend.sh --job-id JOB001` を実行する
    Then 終了コード 0 で stdout の 2 行目が `JOB001	green	3	2	2	82	82	60` である

  Scenario: 既定では警告のない行を出さない
    Given monitor_records に JOB002 × green の行が 5 件あり hang_suspected_at がすべて NULL である
    When `hang-detect-trend.sh --job-id JOB002` を実行する
    Then 終了コード 0 で stdout はヘッダー行のみである
    And `hang-detect-trend.sh --job-id JOB002 --all` では `JOB002	green	5	0	0	-	-	60` が出る

  Scenario: 管理 DB 未設定は終了コード 3
    Given RAPID_CROSSCHECK_MODE=off である
    When `hang-detect-trend.sh` を実行する
    Then 終了コード 3 で stderr に `error: management db is not configured (RAPID_CROSSCHECK_MODE=off)` が出る

  Scenario: 不正な --limit は終了コード 2
    When `hang-detect-trend.sh --limit 0` を実行する
    Then 終了コード 2 で stderr に `error: invalid value option=--limit value=0` が出る

  Scenario: --since はローカル日時(指示子なし)で受け取る
    Given RAPID_CROSSCHECK_MODE=background で monitor_records に JOB001 × green の行が judged_at=2026-08-01T03:30:00 / 2026-08-15T03:40:00 / 2026-08-29T02:50:00(ローカル時刻。TZ=UTC 前提)の 3 件ある
    When `hang-detect-trend.sh --job-id JOB001 --since 2026-08-10T00:00:00 --all` を実行する
    Then 終了コード 0 で、データ行の run_count は 2 である(judged_at >= since を変換なしで比較する)
    And `hang-detect-trend.sh --since 2026-08-10T00:00:00Z` は終了コード 2 で stderr に `error: invalid value option=--since value=2026-08-10T00:00:00Z` が出る
