# source: docs/specs/latest/実行監視業務/background 実行監視フロー/hang_detect_limit_minutes をジョブごとに調整する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: hang_detect_limit_minutes をジョブごとに調整する

  Scenario: 警告傾向を参照して上限を調整する(SPEC-008-03)
    Given RAPID_CROSSCHECK_MODE=background で管理 DB に monitor_records が 3 件ある
      | run_id | role | monitor_status | hang_detect_limit_minutes | hang_suspected_at | elapsed_minutes_at_alert | alerted_at | judged_at |
      | 20260801T020000-JOB001-1a2b3c4d | green | COMPLETED | 60 | 2026-08-01T03:15:00 | 75 | 2026-08-01T03:15:00 | 2026-08-01T03:30:00 |
      | 20260815T020000-JOB001-5e6f7a8b | green | COMPLETED | 60 | 2026-08-15T03:22:00 | 82 | 2026-08-15T03:22:00 | 2026-08-15T03:40:00 |
      | 20260829T020000-JOB001-9c0d1e2f | green | COMPLETED | 60 | - | - | - | 2026-08-29T02:50:00 |
    And 各行の monitor_records.job_id が JOB001 であり、judged_at(ローカル時刻。TZ=UTC 前提)はすべて既定の集計期間(実行時刻の 3 ヶ月前以降)に含まれる
    When 運用者が `hang-detect-trend.sh --job-id JOB001` を実行する
    Then 終了コード 0 で stdout に次の TSV が出る
      | job_id | role | run_count | hang_suspected_count | completed_after_alert_count | max_elapsed_minutes_at_alert | last_elapsed_minutes_at_alert | current_limit_minutes |
      | JOB001 | green | 3 | 2 | 2 | 82 | 82 | 60 |
    And 運用者は green slot ジョブマップ(CSV)の JOB001 行の hang_detect_limit_minutes を 82 を基準に 90 へ編集する
    And `validate-config.sh --job-map /etc/relay-gate/green-job-map.csv` が終了コード 0 で stdout に `map_path: /etc/relay-gate/green-job-map.csv` / `rows=` / `map_version=`(任意列が無ければ `map_version=-`)の 3 行を出す

  Scenario: 調整の記録はジョブマップの列に持たない(SPEC-008-05)
    Given 運用者が green slot ジョブマップ /etc/relay-gate/green-job-map.csv の JOB001 行の hang_detect_limit_minutes を 60 から 90 へ調整した(調整日時と調整根拠 last_elapsed_minutes_at_alert=82 は適用構成文書またはそのコミット履歴に運用者が残す。relay-gate は保持しない)
    And ジョブマップのヘッダーは job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,map_version である
    When `validate-config.sh --job-map /etc/relay-gate/green-job-map.csv` を実行する
    Then 終了コード 0 で stdout に `map_path: /etc/relay-gate/green-job-map.csv` / `rows=` / `map_version=` の 3 行が出て、stderr に `warn: unknown column` は出ない
    And ジョブマップの必須列・任意列に調整日時・調整根拠の列は無く、ジョブマップに `adjusted_at` 列を追加して同コマンドを再実行すると stderr に `warn: unknown column column=adjusted_at path: /etc/relay-gate/green-job-map.csv` が出る(終了コード 0。列は無視される)

  Scenario: 調整は実行済み run に影響しない(SPEC-008-05)
    Given run_id=20260829T020000-JOB001-9c0d1e2f の execution-spec.json に green の hang_detect_limit_minutes=60 が記録されている
    And green slot ジョブマップの JOB001 行の hang_detect_limit_minutes を 90 に変更した
    And RELAY_GATE_NOW=2026-08-30T02:00:00Z(TZ=UTC 前提)である
    When 次回の業務ジョブとして `relay-gate.sh JOB001` を実行する
    Then 発行された run_id({新 run_id})は `^20260830T020000-JOB001-[0-9a-f]{8}$` に一致し、facade/{新 run_id}/execution-spec.json の green の hang_detect_limit_minutes は 90 である
    And facade/20260829T020000-JOB001-9c0d1e2f/execution-spec.json の green の hang_detect_limit_minutes は 60 のままである

  Scenario: foreground role は傾向に現れない
    Given blue が foreground(hang_detect_limit_minutes=0)で monitor_records に run_id=20260829T020000-JOB001-9c0d1e2f role=blue monitor_status=NOT_MONITORED がある
    When 運用者が `hang-detect-trend.sh --job-id JOB001 --role blue --all` を実行する
    Then 終了コード 0 で stdout はヘッダー行のみ(データ行 0 行)である

  Scenario: --since をローカル日時で指定して集計期間を絞る
    Given 「警告傾向を参照して上限を調整する」と同じ monitor_records 3 件がある(judged_at はローカル時刻。TZ=UTC 前提)
    When 運用者が `hang-detect-trend.sh --job-id JOB001 --since 2026-08-10T00:00:00` を実行する
    Then 終了コード 0 で、judged_at >= 2026-08-10T00:00:00 の 2 件だけが集計され、データ行は `JOB001	green	2	1	1	82	82	60` である(`--since` は表示・監視記録と同じローカル時刻軸。変換しない)

  Scenario: 管理 DB が無い構成では傾向を出せない
    Given RAPID_CROSSCHECK_MODE=off で管理 DB の接続設定が無い
    When 運用者が `hang-detect-trend.sh` を実行する
    Then 終了コード 3 で stderr に `error: management db is not configured (RAPID_CROSSCHECK_MODE=off)` が出る

  Scenario: 未知の role を指定する
    When 運用者が `hang-detect-trend.sh --role final-crosscheck` を実行する
    Then 終了コード 2 で stderr に `error: invalid value option=--role value=final-crosscheck` が出る

  Scenario: --since にタイムゾーン指示子付きの日時を指定する
    When 運用者が `hang-detect-trend.sh --since 2026-06-01T00:00:00Z` を実行する
    Then 終了コード 2 で stderr に `error: invalid value option=--since value=2026-06-01T00:00:00Z` が出る(`--since` はローカル ISO 8601 秒精度・指示子なし。表示・監視記録と同じ時刻軸)
