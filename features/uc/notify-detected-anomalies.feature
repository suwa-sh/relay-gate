# source: docs/specs/latest/実行監視業務/background 実行監視フロー/ハング疑い・実行エラー・比較異常を通知する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: ハング疑い・実行エラー・比較異常を通知する

  Scenario: 新たな異常が無ければ終了コード 0 で alert 行を出さない(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=background で、20260830T113000-JOB001-3f9a1c2e の green に exitcode.txt が無く、RELAY_GATE_NOW=2026-08-30T12:00:00Z(上限以内)である
    And 20260830T114000-JOB002-5e6f7a8b の blue/exitcode.txt の中身が 0 である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr に "alert:" で始まる行は 1 行も出ず、終了コード 0 で終了する

  Scenario: ハング疑いだけなら対象ごとに warning の行を出し、既定では終了コード 3 で終わる(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=background で、monitor_records に 2 つの run の行が無い
    And 20260830T113000-JOB001-3f9a1c2e の green と 20260830T114000-JOB002-5e6f7a8b の blue に exitcode.txt も aborted.txt も無く、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr の "alert:" で始まる行は次の 2 行で、この順に出る
      | alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74 |
      | alert: level=warning kind=hang-suspected run_id=20260830T114000-JOB002-5e6f7a8b role=blue job_id=JOB002 elapsed_minutes=64 |
    And 終了コード 3 で終了し、list-anomalies.sh の出力に 2 件が載る
    And hang-detector.env に BACKGROUND_ALERT_EXIT_CODE=0 がある環境で同じことを行うと、終了コード 0 で終了する

  Scenario: 検証側の実行エラーや比較異常は warning の行を出し、既定では終了コード 3 で終わる(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=background で、monitor_records に対象の行が無い
    And 20260830T113000-JOB001-3f9a1c2e の green/exitcode.txt の中身が 1 である
    And rapid_crosscheck_requests に run_id=20260830T100000-JOB003-9c0d1e2f job_id=JOB003 status=FAILED exit_code=3 started_at=2026-08-30T10:05:00 の行がある
    And RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr の "alert:" で始まる行は次の 2 行で、この順に出る
      | alert: level=warning kind=rapid-crosscheck-error run_id=20260830T100000-JOB003-9c0d1e2f role=rapid-crosscheck job_id=JOB003 elapsed_minutes=160 |
      | alert: level=warning kind=background-exec-error run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74 |
    And 終了コード 3 で終了し、list-anomalies.sh の出力に 2 件が載る

  Scenario: 本番に関わる異常があれば失敗で終わり、通知コマンドが失敗しても判定は変わらない(SPEC-008-07)
    Given blue(foreground)の受け取り手が消えた実行が 1 件あり、hang-detector.env の NOTIFY_COMMAND は終了コード 1 を返す
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr に "alert: level=error kind=receiver-lost" で始まる行が 1 行出て、終了コード 6 で終了する
    And 通知コマンドは 1 回起動され、その標準入力に同じ alert 行が渡る

  Scenario: ハング疑いと実行エラーを同じ回に見つけても既定では終了コード 3 で終わる(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=background で、monitor_records に 2 つの run の行が無い
    And 20260830T113000-JOB001-3f9a1c2e の green に exitcode.txt が無く、20260830T114000-JOB002-5e6f7a8b の blue/exitcode.txt の中身が 1 で、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr の "alert:" で始まる行は次の 2 行で、この順に出る
      | alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74 |
      | alert: level=warning kind=background-exec-error run_id=20260830T114000-JOB002-5e6f7a8b role=blue job_id=JOB002 elapsed_minutes=64 |
    And 終了コード 3 で終了する

  Scenario: alert 行に対象・段階・経過時間が含まれる(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=background で、monitor_records に対象の行が無い
    And 20260830T113000-JOB001-3f9a1c2e の green に exitcode.txt が無い
    And rapid_crosscheck_requests に run_id=20260830T100000-JOB003-9c0d1e2f job_id=JOB003 status=RUNNING started_at=2026-08-30T10:05:00 の行があり、hang-detector.env の RAPID_HANG_DETECT_LIMIT_MINUTES=60 である
    And RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then 速報比較依頼の行は "alert: level=warning kind=hang-suspected run_id=20260830T100000-JOB003-9c0d1e2f role=rapid-crosscheck job_id=JOB003 elapsed_minutes=160" である
    And background slot の行は "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" である
    And どちらの行も対象(run_id と role。速報比較依頼は role=rapid-crosscheck)、段階(level)、経過時間(elapsed_minutes)を含み、終了コード 3 で終了する

  Scenario: 管理 DB を使う設定では通知済みの異常を 2 回目に知らせない(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=background で、monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green monitor_status=HANG_SUSPECTED_NOTIFIED alerted_at=2026-08-30T12:45:00 の行がある
    And green に exitcode.txt が無いままで、RELAY_GATE_NOW=2026-08-30T12:50:00Z(前回の見回りの 5 分後)である
    When 2 回目の見回りとしてジョブスケジューラが hang-detector.sh を起動する
    Then stderr に "alert:" で始まる行は出ず、終了コード 0 で終了する
    And monitor_records の該当行は monitor_status=HANG_SUSPECTED_NOTIFIED alerted_at=2026-08-30T12:45:00 のままである

  Scenario: off では通知済みの異常を 2 回目に知らせない(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=off で、/var/relay-gate/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green の中身が "HANG_SUSPECTED_NOTIFIED" + LF である
    And green に exitcode.txt が無いままで、RELAY_GATE_NOW=2026-08-30T12:50:00Z である
    When 2 回目の見回りとしてジョブスケジューラが hang-detector.sh を起動する
    Then stderr に "alert:" で始まる行は出ず、終了コード 0 で終了する
    And 印の中身は "HANG_SUSPECTED_NOTIFIED" + LF のままである

  Scenario: off では通知済みの印を残し Runner Result の契約ファイルを変えない(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=off で、/var/relay-gate/hang-detector-notified/ に 20260830T113000-JOB001-3f9a1c2e の印が無い
    And green に exitcode.txt も aborted.txt も無く、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    And /var/relay-gate/facade/20260830T113000-JOB001-3f9a1c2e/ 配下の全パスと各ファイルの内容を控えてある(実装プロセスは控えた後に何も書かない)
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr に "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" が出て、終了コード 3 で終了する
    And /var/relay-gate/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green があり、中身は "HANG_SUSPECTED_NOTIFIED" + LF の 1 行である
    And /var/relay-gate/hang-detector-notified/ に ".tmp" で終わるファイルは残っていない
    And facade/20260830T113000-JOB001-3f9a1c2e/ 配下のパスの集合と各ファイルの内容は控えと一致する(Runner Result の契約ファイル stdout.log / stderr.log / exitcode.txt / execution-spec.json / started-at.txt / aborted.txt は作られも変えられもしない)

  Scenario: off ではハング疑い通知後に正常終了した対象の印が COMPLETED になる(SPEC-008-03)
    Given RAPID_CROSSCHECK_MODE=off で、/var/relay-gate/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green の中身が "HANG_SUSPECTED_NOTIFIED" + LF である
    And その後 green/exitcode.txt の中身が 0 になり、RELAY_GATE_NOW=2026-08-30T12:55:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr に "alert:" で始まる行は出ず、終了コード 0 で終了する
    And 印の中身は "COMPLETED" + LF になり、/var/relay-gate/hang-detector-notified/ に ".tmp" で終わるファイルは残っていない
    When hang-detector.env の HANG_SCAN_WINDOW_HOURS が既定の 192 のまま、RELAY_GATE_NOW=2026-09-07T12:00:00Z(green の started-at.txt から 192 時間を過ぎた時刻)で `hang-detector.sh --verbose` を起動する
    Then stderr に "info: judged run_id=20260830T113000-JOB001-3f9a1c2e" で始まる行は出ない(印が COMPLETED の run は窓外では走査しない)

  Scenario: 速報比較依頼の FAILED を warning の行で知らせる(SPEC-008-02)
    Given RAPID_CROSSCHECK_MODE=background で、rapid_crosscheck_requests に run_id=20260830T100000-JOB003-9c0d1e2f job_id=JOB003 status=FAILED exit_code=3 started_at=2026-08-30T10:05:00 の行があり、monitor_records に role=rapid-crosscheck の行が無い
    And RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr に "alert: level=warning kind=rapid-crosscheck-error run_id=20260830T100000-JOB003-9c0d1e2f role=rapid-crosscheck job_id=JOB003 elapsed_minutes=160" が出て、終了コード 3 で終了する
    And monitor_records の該当行は monitor_status=COMPARE_ERROR_NOTIFIED alerted_at=2026-08-30T12:45:00 になり、rapid_crosscheck_requests の該当行は status=FAILED のままである

  Scenario: ハング疑い通知後の実行エラーは warning の行で追加して知らせる
    Given RAPID_CROSSCHECK_MODE=background で、monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green monitor_status=HANG_SUSPECTED_NOTIFIED の行がある
    And green/exitcode.txt の中身が 1 になり、RELAY_GATE_NOW=2026-08-30T12:55:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr に "alert: level=warning kind=background-exec-error run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=84" が出て、終了コード 3 で終了する
    And monitor_status は EXEC_ERROR_NOTIFIED になる

  Scenario: ハング疑い通知後に比較異常になった速報比較依頼を warning の行で知らせる(SPEC-008-03)
    Given RAPID_CROSSCHECK_MODE=background で、monitor_records に run_id=20260830T100000-JOB003-9c0d1e2f role=rapid-crosscheck monitor_status=HANG_SUSPECTED_NOTIFIED の行がある
    And rapid_crosscheck_requests の該当行が status=FAILED exit_code=3 になり、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then 監視状態は比較異常通知済み(COMPARE_ERROR_NOTIFIED)へ遷移する
    And stderr に "alert: level=warning kind=rapid-crosscheck-error run_id=20260830T100000-JOB003-9c0d1e2f role=rapid-crosscheck job_id=JOB003 elapsed_minutes=160" が出て、終了コード 3 で終了する
    And RELAY_GATE_NOW を 5 分進めて再実行すると、この依頼の alert 行は出ず、ほかに新たな異常が無ければ終了コード 0 で終了する

  Scenario: ハング検知定期ジョブ設定は通知の宛先を持たない(SPEC-008-06)
    Given 基盤適用設計者が所有するハング検知定期ジョブ設定 /etc/relay-gate/hang-detector.env の内容が "HANG_DB_CONN_REF=relaygate-db" / "RAPID_HANG_DETECT_LIMIT_MINUTES=60" / "HANG_SCAN_WINDOW_HOURS=72" の 3 行である
    When 設定項目を CLI 契約の config_files(hang-detector.env)と照らして確認する
    Then 定義されたキーは HANG_DB_CONN_REF / RAPID_HANG_DETECT_LIMIT_MINUTES / HANG_SCAN_WINDOW_HOURS と、任意の NOTIFY_COMMAND / BACKGROUND_ALERT_EXIT_CODE だけで、通知の宛先・件名に関するキーは無い
    And 管理 DB 接続は参照名 HANG_DB_CONN_REF だけで指定し、DB パスワード等の認証情報の値は含まれない
    And CLI 契約 config_files の hang-detector.env の owner は基盤適用設計者(設定所有区分: ハング検知定期ジョブ設定)である

  Scenario: 監視記録の保存に失敗しても異常は一度だけ知らせ、記録は次の見回りで保存する(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=background で、monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green monitor_status=MONITORING の行がある
    And green に exitcode.txt が無く、RELAY_GATE_NOW=2026-08-30T12:45:00Z で、monitor_records の UPSERT が管理 DB のエラーで失敗する
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr に "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" が出て、続けて "warn: monitor record save failed run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出て、終了コード 3 で終了する
    And monitor_records の該当行は monitor_status=MONITORING で alerted_at は NULL のままである
    When 管理 DB が回復し、RELAY_GATE_NOW=2026-08-30T12:50:00Z で次の見回りの hang-detector.sh を起動する
    Then stderr に "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=79" は出ず、終了コード 0 で終了する
    And monitor_records の該当行は monitor_status=HANG_SUSPECTED_NOTIFIED alerted_at=2026-08-30T12:45:00 になる

  Scenario: 通知済みの印の保存に失敗した異常は次の見回りで再び知らせる(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=off で、/var/relay-gate/hang-detector-notified/ に 20260830T113000-JOB001-3f9a1c2e の印が無く、置き場に書き込めない
    And green に exitcode.txt が無く、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr に "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" が出て、続けて "error: notified mark save failed run_id=20260830T113000-JOB001-3f9a1c2e role=green path: /var/relay-gate/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green" が出て、終了コード 6 で終了する
    When 置き場に書き込めるようになり、RELAY_GATE_NOW=2026-08-30T12:50:00Z で次の見回りの hang-detector.sh を起動する
    Then stderr に "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=79" が再び出て、終了コード 3 で終了する
    And /var/relay-gate/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green の中身は "HANG_SUSPECTED_NOTIFIED" + LF である

  Scenario: 管理 DB に接続できない回は通知済みの異常を再び知らせない(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=background で、hang-detector.env の HANG_DB_CONN_REF=relaygate-db である
    And monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green monitor_status=HANG_SUSPECTED_NOTIFIED alerted_at=2026-08-30T12:45:00 の行があり、green に exitcode.txt が無いままである
    And RELAY_GATE_NOW=2026-08-30T12:50:00Z で、管理 DB に接続できない
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr の "alert:" で始まる行は kind=management-db-unavailable の 1 行だけで、終了コード 3 で終了する
    When 管理 DB が回復し、RELAY_GATE_NOW=2026-08-30T12:55:00Z で次の見回りの hang-detector.sh を起動する
    Then stderr に "alert:" で始まる行は出ず、終了コード 0 で終了する
    And monitor_records の該当行は monitor_status=HANG_SUSPECTED_NOTIFIED alerted_at=2026-08-30T12:45:00 のままである

  Scenario: off で通知済みの印が不正・読めない対象は error 行を出して監視中として判定し印を書き直す(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=off で、/var/relay-gate/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green の中身が "MONITORING" + LF(規定の値でない)で、green に exitcode.txt も aborted.txt も無い
    And 20260830T114000-JOB002-5e6f7a8b の blue は background で started-at.txt が 2026-08-30T11:40:05Z、blue/exitcode.txt の中身が 0 である
    And /var/relay-gate/hang-detector-notified/20260830T114000-JOB002-5e6f7a8b.blue は hang-detector.sh のプロセスユーザーが読めない(置き場のディレクトリには書き込める)
    And RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr は次の 3 行で、この順に出る
      | error: notified mark invalid run_id=20260830T113000-JOB001-3f9a1c2e role=green path: /var/relay-gate/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green |
      | alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74 |
      | error: notified mark invalid run_id=20260830T114000-JOB002-5e6f7a8b role=blue path: /var/relay-gate/hang-detector-notified/20260830T114000-JOB002-5e6f7a8b.blue |
    And 終了コード 6 で終了する
    And 20260830T113000-JOB001-3f9a1c2e.green の中身は "HANG_SUSPECTED_NOTIFIED" + LF に、20260830T114000-JOB002-5e6f7a8b.blue の中身は "COMPLETED" + LF に書き直され、".tmp" で終わるファイルは残っていない
    When RELAY_GATE_NOW=2026-08-30T12:50:00Z で次の見回りの hang-detector.sh を起動する
    Then stderr に "error:" / "alert:" で始まる行は出ず、終了コード 0 で終了する

  Scenario: off で印の不正と保存失敗が同じ対象に重なったときは 1 対象の中で決まった順に出す(SPEC-008-07)
    Given RAPID_CROSSCHECK_MODE=off で、/var/relay-gate/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green の中身が "HANG_SUSPECTED_NOTIFIED"(末尾の LF が無い)で、置き場に書き込めない
    And green に exitcode.txt も aborted.txt も無く、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr は次の 3 行で、この順に出る
      | error: notified mark invalid run_id=20260830T113000-JOB001-3f9a1c2e role=green path: /var/relay-gate/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green |
      | alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74 |
      | error: notified mark save failed run_id=20260830T113000-JOB001-3f9a1c2e role=green path: /var/relay-gate/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green |
    And 終了コード 6 で終了し、印の中身は "HANG_SUSPECTED_NOTIFIED"(LF なし)のまま変わらない

  Scenario: 通知後も状態は RUNNING のままである(SPEC-008-04)
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests の run_id=20260830T100000-JOB003-9c0d1e2f が status=RUNNING started_at=2026-08-30T10:05:00、hang-detector.env の RAPID_HANG_DETECT_LIMIT_MINUTES=60、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then role=rapid-crosscheck の warning の alert 行が 1 行出て、終了コード 3 で終了する
    And rapid_crosscheck_requests の該当行は status=RUNNING のままで、新しい依頼は作成されず、worker プロセスは停止されていない
