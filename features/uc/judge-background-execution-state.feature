# source: docs/specs/latest/実行監視業務/background 実行監視フロー/background 実行の経過時間と終了状態を判定する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: background 実行の経過時間と終了状態を判定する

  Scenario: 上限超過をハング疑いと判定する(SPEC-008-01)
    Given RAPID_CROSSCHECK_MODE=background で monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green の行が無い
    And 成果物 facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に job_id=JOB001 slots.green.mode=background slots.green.hang_detect_limit_minutes=60 がある
    And facade/20260830T113000-JOB001-3f9a1c2e/green/started-at.txt の中身が 2026-08-30T11:30:05Z で exitcode.txt が無い(exitcode.txt.tmp は存在する)
    And RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then run_id=20260830T113000-JOB001-3f9a1c2e role=green の判定は HANG_SUSPECTED、elapsed_minutes=74、hang_detect_limit_minutes=60 である
    And 実行ログに "INFO judged run_id=20260830T113000-JOB001-3f9a1c2e role=green judgement=HANG_SUSPECTED elapsed_minutes=74 limit_minutes=60" が残る
    And stderr に "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" が 1 行出て、終了コード 0 で終了する

  Scenario: 上限内は継続監視と判定する(SPEC-008-01)
    Given 同じ run の green/exitcode.txt が無く、monitor_records に該当行が無く、RELAY_GATE_NOW=2026-08-30T12:00:00Z である
    When hang-detector.sh を起動する
    Then 判定は MONITORING、elapsed_minutes=29、hang_detect_limit_minutes=60 で、stderr に "alert:" で始まる行は出ず、終了コード 0 で終了する

  Scenario: 非 0 終了を実行エラーと判定する(SPEC-008-01)
    Given 同じ run の green/exitcode.txt の中身が 1 で、monitor_records に該当行が無く、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When hang-detector.sh を起動する
    Then 判定は EXEC_ERROR である
    And stderr に "alert: level=warning kind=background-exec-error run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" が 1 行出て、終了コード 0 で終了する

  Scenario: 0 終了は通知対象外(SPEC-008-01)
    Given 同じ run の green/exitcode.txt の中身が 0 で、monitor_records に該当行が無い
    When hang-detector.sh を起動する
    Then 判定は COMPLETED で、stderr に "alert:" で始まる行は出ず、監視状態は COMPLETED になり、終了コード 0 で終了する

  Scenario: foreground と limit 0 は監視対象外
    Given execution-spec.json に slots.blue.mode=foreground slots.blue.hang_detect_limit_minutes=0 と slots.green.mode=background slots.green.hang_detect_limit_minutes=0 がある
    And blue/started-at.txt と green/started-at.txt があり exitcode.txt が無い
    When hang-detector.sh を起動する
    Then blue と green の判定はともに NOT_TARGET(監視対象外)で、経過時間にかかわらず alert 行は出ず、監視状態は NOT_MONITORED になり、終了コード 0 で終了する

  Scenario: 受け取り手が消えた foreground の実行を見つける(SPEC-008-01)
    Given blue が foreground で実行中(running.lock は保持されている)で、起動スクリプトが強制終了され receiver.lock が外れ、received.txt が無い
    When hang-detector.sh を起動する
    Then stderr に "alert: level=error kind=receiver-lost" で始まる行が 1 行出て、終了コード 6 で終了する
    And blue の実装は動き続けている

  Scenario: 途中で消えた foreground の実行を見つける(SPEC-008-01)
    Given blue が foreground で started-at.txt だけがあり、facade と runner が強制終了されて running.lock と receiver.lock が外れ、receiver-lost は通知済みである
    When hang-detector.sh を起動する
    Then stderr に "alert: level=error kind=run-vanished" で始まる行が 1 行出て、終了コード 6 で終了する

  Scenario: background が先に終わっていても、途中で消えた foreground に気づく(SPEC-008-01)
    Given RAPID_CROSSCHECK_MODE=background で、green の監視記録は COMPLETED で終端している
    And その後 foreground の blue が途中で消え、running.lock が外れ、exitcode.txt も aborted.txt も無い
    When hang-detector.sh を起動する
    Then stderr に "alert: level=error kind=run-vanished" で始まる行が 1 行出て、終了コード 6 で終了する

  Scenario: 終わって判定も済んだ比較を、比較の抜けとしない(SPEC-008-02)
    Given blue と green の exitcode.txt が 0 で、比較依頼は SUCCEEDED、その監視記録は COMPLETED で終端している
    When 待つ時間を過ぎてから hang-detector.sh を起動する
    Then kind=compare-missing の行は出ない
    When 比較依頼の行が 1 件も無い別の run があり、blue と green の監視記録が 1 回目の見回りで COMPLETED になったあと、待つ時間を過ぎてもう一度起動する
    Then その run の kind=compare-missing の行が 1 行出る

  Scenario: 何も起動せずに設定の誤りで終わった回を、途中で消えたとしない(SPEC-008-01)
    Given 起動スクリプトが作った run ディレクトリに received.txt があり、どの role にも started-at.txt が無く、running.lock は外れている
    When hang-detector.sh を起動する
    Then kind=run-vanished の行は出ない

  Scenario: 中止した結果不明を追いかけない(SPEC-008-01)
    Given 実行 A が結果不明で通知済みであり、運用者が abort-blue.sh で A の中止を記録した
    When hang-detector.sh を起動する
    Then run_id が A の alert 行は出ず、A の実行先への接続も行われない

  Scenario: 結果不明の結果が分かったら続報を 1 回だけ出す(SPEC-008-01)
    Given blue(foreground)が結果不明で通知済みであり、その後 SSH 先につながって記録の終了コードが 0 だと分かる
    When hang-detector.sh を 2 回起動する
    Then 1 回目だけ "alert: level=error kind=result-unknown" で始まり "settled_exit_code=0" で終わる行が 1 行出る
    And exitcode.txt は 6 のままで、印は "SETTLED exit_code=0" になる。一覧にはそのあと 7 日残り、exit_code は 0 と出る

  Scenario: aborted.txt がある slot 実行は中止済みとして終端する(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=background で monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green monitor_status=MONITORING の行がある
    And green/exitcode.txt は無く、abort-green.sh が書いた green/aborted.txt(中身 2026-08-30T12:40:00Z)があり、RELAY_GATE_NOW=2026-08-30T12:45:00Z(上限超過相当)である
    When hang-detector.sh を起動する
    Then slot 実行の状態は ABORTED と導出され、判定は COMPLETED(中止済み)で、stderr に "alert:" で始まる行は出ず、監視状態は COMPLETED になり、終了コード 0 で終了する
    And 以後の定期実行で同じ run_id / role の alert 行は出ない

  Scenario: off でも aborted.txt がある slot 実行は中止済みとして終端する(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=off で管理 DB が存在しない
    And green/exitcode.txt は無く green/aborted.txt があり、RELAY_GATE_NOW=2026-08-30T12:45:00Z(上限超過相当)である
    When hang-detector.sh を起動する
    Then 管理 DB に接続せず、green の判定は成果物ファイルだけから COMPLETED(中止済み)になり、alert 行は出ず、hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green は作られず、終了コード 0 で終了する

  Scenario: ハング疑い通知後に中止された slot 実行を終端する(SPEC-008-03)
    Given RAPID_CROSSCHECK_MODE=background で monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green monitor_status=HANG_SUSPECTED_NOTIFIED の行がある
    And その後 abort-green.sh により green/aborted.txt が書かれ、green/exitcode.txt は無い
    When hang-detector.sh を起動する
    Then 判定は COMPLETED(中止済み)で監視記録は monitor_status=COMPLETED で終端し、alert 行は出ず終了コード 0 で終了し、以後の定期実行で再判定されない

  Scenario: aborted.txt と exitcode.txt が両方あるときは exitcode.txt を優先する
    Given RAPID_CROSSCHECK_MODE=off で hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green が無い
    And green/started-at.txt の中身が 2026-08-30T11:30:05Z、green/aborted.txt があり、その後に実装が終了して green/exitcode.txt の中身が 1 になった
    And RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When hang-detector.sh を起動する
    Then slot 実行の状態は FAILED と導出され、判定は EXEC_ERROR である
    And stderr に "alert: level=warning kind=background-exec-error run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" が出て、終了コード 0 で終了する

  Scenario: execution-spec.json が無い run は判定対象外にする
    Given facade/20260830T113000-JOB002-9a8b7c6d/green/started-at.txt があり execution-spec.json が無い
    When hang-detector.sh を起動する
    Then stderr に "warn: execution-spec missing run_id=20260830T113000-JOB002-9a8b7c6d path: $RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB002-9a8b7c6d/execution-spec.json" が出て、この run の判定・alert 行・監視記録は無い
    And 他の run の判定は継続し、ほかに新たな異常が無ければ終了コード 0 で終了する

  Scenario: FAILED の速報比較依頼を比較異常と判定する(SPEC-008-02)
    Given RAPID_CROSSCHECK_MODE=background で、monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck の行が無い
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e job_id=JOB001 status=FAILED exit_code=3 started_at=2026-08-30T11:40:00 の行がある(ローカル時刻。TZ=UTC 前提)
    And RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When hang-detector.sh を起動する
    Then run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck の判定は COMPARE_ERROR である
    And stderr に "alert: level=warning kind=rapid-crosscheck-error run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck job_id=JOB001 elapsed_minutes=65" が出て、終了コード 0 で終了する

  Scenario: ハング疑い通知後の速報比較依頼も再判定する(SPEC-008-02)
    Given RAPID_CROSSCHECK_MODE=background で monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck monitor_status=HANG_SUSPECTED_NOTIFIED の行がある
    And rapid_crosscheck_requests の該当行が status=FAILED exit_code=3 になっている
    When hang-detector.sh を起動する
    Then 該当依頼は走査対象に含まれ、role=rapid-crosscheck の判定は COMPARE_ERROR である
    And 監視状態は比較異常通知済み(COMPARE_ERROR_NOTIFIED)へ遷移し、stderr に "alert: level=warning kind=rapid-crosscheck-error run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck" で始まる行が 1 行出て、終了コード 0 で終了する

  Scenario: ハング疑い通知後に中止された速報比較依頼を終端する
    Given RAPID_CROSSCHECK_MODE=background で monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck monitor_status=HANG_SUSPECTED_NOTIFIED の行がある
    And rapid_crosscheck_requests の該当行が abort-rapid-crosscheck.sh により status=ABORTED になっている
    When hang-detector.sh を起動する
    Then 該当依頼は走査対象に含まれ(status=ABORTED かつ未終端の監視記録がある)、role=rapid-crosscheck の判定は COMPLETED(中止済み)で監視状態は COMPLETED になる
    And alert 行は出ず、終了コード 0 で終了する

  Scenario: off では管理 DB なしで成果物だけを走査する(SPEC-008-03)
    Given RAPID_CROSSCHECK_MODE=off で管理 DB が存在しない
    And facade/20260830T113000-JOB001-3f9a1c2e/green/started-at.txt が 2026-08-30T11:30:05Z で exitcode.txt も aborted.txt も無く、execution-spec.json に job_id=JOB001 slots.green.mode=background slots.green.hang_detect_limit_minutes=60 がある
    And RELAY_GATE_NOW=2026-08-30T12:00:00Z である
    When hang-detector.sh を起動する
    Then 管理 DB への接続は行われず、green の判定は成果物ファイルだけから MONITORING elapsed_minutes=29 になる
    And 実行ログに "INFO scanning artifacts only mode=off" が残り、alert 行は出ず終了コード 0 で終了する

  Scenario: off では印がハング疑い通知済みの run を窓外でも走査する
    Given RAPID_CROSSCHECK_MODE=off で hang-detector.env に HANG_SCAN_WINDOW_HOURS=72 がある
    And facade/20260825T020000-JOB001-1a2b3c4d/green/started-at.txt が 2026-08-25T02:00:00Z で exitcode.txt も aborted.txt も無く、execution-spec.json に job_id=JOB001 slots.green.mode=background slots.green.hang_detect_limit_minutes=60 がある
    And hang-detector-notified/20260825T020000-JOB001-1a2b3c4d.green の中身が "HANG_SUSPECTED_NOTIFIED" + LF である
    And RELAY_GATE_NOW=2026-08-30T12:45:00Z(started-at.txt から 72 時間を過ぎている)である
    When `hang-detector.sh --verbose` を起動する
    Then stderr に "info: judged run_id=20260825T020000-JOB001-1a2b3c4d role=green judgement=HANG_SUSPECTED" で始まる行が出る(窓外でも走査する)
    And 通知済みのため alert 行は出ず、終了コード 0 で終了する

  Scenario: RAPID_CROSSCHECK_MODE=background で管理 DB に接続できない回もファイルで分かる異常を知らせる
    Given RAPID_CROSSCHECK_MODE=background でハング検知定期ジョブ設定(hang-detector.env)の HANG_DB_CONN_REF=relaygate-db が解決できない接続先を指す
    And facade/20260830T113000-JOB001-3f9a1c2e/ の green は started-at.txt が 2026-08-30T11:30:05Z で exitcode.txt も aborted.txt も無く(上限 60 分)、facade/20260830T113000-JOB002-9a8b7c6d/ には green/started-at.txt があり execution-spec.json が無い
    And RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When `hang-detector.sh --verbose` を起動する
    Then stderr の "alert:" で始まる行は、kind=management-db-unavailable と、JOB001 の green の kind=hang-suspected の 2 行で、どちらも level=warning である
    And BACKGROUND_ALERT_EXIT_CODE が無いので終了コード 0 で終了する
    And 5 分後にもう一度起動すると、管理 DB が停止したままでも "alert:" で始まる行は出ない

  Scenario: 管理 DB に接続できない間に見つけた異常も一度だけ知らせる
    Given RAPID_CROSSCHECK_MODE=background で、monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green monitor_status=HANG_SUSPECTED_NOTIFIED alerted_at=2026-08-30T12:40:00 の行があり、run_id=20260830T114000-JOB002-5e6f7a8b role=blue の行は無い
    And 20260830T113000-JOB001-3f9a1c2e の green と、20260830T114000-JOB002-5e6f7a8b の blue(started-at.txt が 2026-08-30T11:40:05Z、execution-spec.json に job_id=JOB002 slots.blue.mode=background slots.blue.hang_detect_limit_minutes=60)に exitcode.txt も aborted.txt も無い
    And RELAY_GATE_NOW=2026-08-30T12:45:00Z で、管理 DB に接続できない
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr の "alert:" で始まる行は kind=management-db-unavailable と、JOB002 の blue の kind=hang-suspected の 2 行で(通知済みの green は知らせない)、終了コード 0 で終了する
    When 管理 DB が回復し、RELAY_GATE_NOW=2026-08-30T12:50:00Z で次の見回りの hang-detector.sh を起動する
    Then stderr に "alert:" で始まる行は出ず、終了コード 0 で終了する
    And monitor_records に JOB002 の blue の monitor_status=HANG_SUSPECTED_NOTIFIED の行が保存される

  Scenario: 監視記録を読む SELECT に失敗した回も管理 DB の停止として知らせる
    Given RAPID_CROSSCHECK_MODE=background で管理 DB には接続できるが、monitor_records の SELECT が管理 DB のエラーで失敗する
    When ジョブスケジューラが hang-detector.sh を起動する
    Then stderr に kind=management-db-unavailable の "alert:" 行が 1 行出て、ファイルで分かる異常の判定は続き、終了コード 0 で終了する

  Scenario: started-at.txt の形式が不正
    Given green/started-at.txt の中身が "yesterday" である
    When hang-detector.sh を起動する
    Then この role は判定せず stderr に "warn: started-at is invalid run_id=20260830T113000-JOB001-3f9a1c2e role=green value=yesterday" を出し、実行ログに "WARN started-at is invalid run_id=20260830T113000-JOB001-3f9a1c2e role=green value=yesterday" を残し、他の対象の判定は継続する

  Scenario: exitcode.txt が整数でない
    Given RAPID_CROSSCHECK_MODE=off で hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green が無い
    And green/started-at.txt の中身が 2026-08-30T11:30:05Z、green/exitcode.txt の中身が "abc" で、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When hang-detector.sh を起動する
    Then 判定は EXEC_ERROR で、実行ログに "WARN invalid exitcode run_id=20260830T113000-JOB001-3f9a1c2e role=green value=abc" が残る
    And stderr に "alert: level=warning kind=background-exec-error run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" が出て、終了コード 0 で終了する

  Scenario: 前の実行を待っている検証側は知らせない(SPEC-018-03)
    Given 次のジョブの検証側が、前の検証側の終わりを待っている
    When 見回りを動かす
    Then 待っている検証側は異常として知らせない
