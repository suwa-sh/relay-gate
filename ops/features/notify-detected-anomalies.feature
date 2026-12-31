# source: docs/specs/latest/実行監視業務/background 実行監視フロー/ハング疑い・実行エラー・比較異常を通知する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: ハング疑い・実行エラー・比較異常を通知する - 実行監視・復旧ティア

  Scenario: alert 行を出した直後に監視記録を保存する
    Given RAPID_CROSSCHECK_MODE=background で monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green の行が無く、判定が HANG_SUSPECTED(elapsed_minutes=74)、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When `hang-detector.sh` を実行する
    Then stderr の 1 行目は "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" である
    And monitor_records の該当行は monitor_status=HANG_SUSPECTED_NOTIFIED alerted_at=2026-08-30T12:45:00 で、終了コード 0 で終了する

  Scenario: 通知コマンドは新たな異常があった回に 1 回だけ起動する
    Given hang-detector.env に NOTIFY_COMMAND=<標準入力を記録するスタブ> があり、新たに知らせる異常が 2 件ある
    When `hang-detector.sh` を 2 回実行する
    Then スタブは 1 回だけ起動され、標準入力に "alert:" で始まる 2 行がある

  Scenario: 通知コマンドが失敗しても終了コードを変えない
    Given hang-detector.env に NOTIFY_COMMAND=<終了コード 1 のスタブ> があり、新たに知らせる異常がハング疑い 1 件である
    When `hang-detector.sh` を実行する
    Then stderr に "warn: notify command failed exit_code=1" が出て、終了コード 0 で終了する

  Scenario: --verbose では通知済みで知らせなかった対象を info 行で示す
    Given 前のシナリオの後、判定が引き続き HANG_SUSPECTED である
    When `hang-detector.sh --verbose` を再実行する
    Then stderr に "info: alert skipped already notified run_id=20260830T113000-JOB001-3f9a1c2e role=green status=HANG_SUSPECTED_NOTIFIED" が出て、"alert:" で始まる行は出ず、終了コード 0 で終了する

  Scenario: off で印を一時ファイルから確定名へ置き換える
    Given RAPID_CROSSCHECK_MODE=off で $RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/ が無く、20260830T113000-JOB001-3f9a1c2e の green の判定が HANG_SUSPECTED である
    When `hang-detector.sh` を実行する
    Then $RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/ が作られ、20260830T113000-JOB001-3f9a1c2e.green の中身は "HANG_SUSPECTED_NOTIFIED" + LF で、20260830T113000-JOB001-3f9a1c2e.green.tmp は残っていない
    And 終了コード 0 で終了する

  Scenario: off でハング疑い通知後の実行エラーは印を書き換える
    Given RAPID_CROSSCHECK_MODE=off で hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green の中身が "HANG_SUSPECTED_NOTIFIED" + LF で、green/exitcode.txt の中身が 1 になった
    When `hang-detector.sh` を実行する
    Then stderr に "alert: level=warning kind=background-exec-error run_id=20260830T113000-JOB001-3f9a1c2e role=green" で始まる行が 1 行出て、終了コード 0 で終了する
    And 印の中身は "EXEC_ERROR_NOTIFIED" + LF になる

  Scenario: 印の置き場の .tmp ファイルは通知済み状態として読まない
    Given RAPID_CROSSCHECK_MODE=off で hang-detector-notified/ に 20260830T113000-JOB001-3f9a1c2e.green.tmp(中身 "HANG_SUSPECTED_NOTIFIED")だけがあり、green の判定が HANG_SUSPECTED である
    When `hang-detector.sh` を実行する
    Then 印が無いものとして扱い、stderr に "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green" で始まる行が出て、終了コード 0 で終了する

  Scenario Outline: 規定の値でない印は不正として扱う
    Given RAPID_CROSSCHECK_MODE=off で hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green の内容が <content> で、green の判定が MONITORING(上限以内)である
    When `hang-detector.sh` を実行する
    Then stderr は "error: notified mark invalid run_id=20260830T113000-JOB001-3f9a1c2e role=green path: $RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green" の 1 行だけで、終了コード 6 で終了する
    And 印の内容は変わらない(判定が MONITORING のため書き直さない)

    Examples:
      | content                                        |
      | 0 バイト(空のファイル)                        |
      | "HANG_SUSPECTED_NOTIFIED"(末尾の LF なし)     |
      | "HANG_SUSPECTED_NOTIFIED" + CR + LF            |
      | " COMPLETED" + LF(先頭に空白)                 |
      | "COMPLETED" + LF + "COMPLETED" + LF(2 行)     |
      | "COMPARE_ERROR_NOTIFIED" + LF                  |

  Scenario: 印の場所がディレクトリなら読めない印として扱う
    Given RAPID_CROSSCHECK_MODE=off で hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green がディレクトリで、green の判定が MONITORING である
    When `hang-detector.sh` を実行する
    Then stderr は "error: notified mark invalid run_id=20260830T113000-JOB001-3f9a1c2e role=green path: $RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green" の 1 行だけで、終了コード 6 で終了する

  Scenario: 印の場所がディレクトリで知らせる異常があれば、中へ移さずに保存失敗として扱う
    Given RAPID_CROSSCHECK_MODE=off で hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green がディレクトリで、green の判定が HANG_SUSPECTED(elapsed_minutes=74)である
    When `hang-detector.sh` を実行する
    Then stderr は "error: notified mark invalid run_id=20260830T113000-JOB001-3f9a1c2e role=green path: $RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green" / "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" / "error: notified mark save failed run_id=20260830T113000-JOB001-3f9a1c2e role=green path: $RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green" の 3 行がこの順に出て、終了コード 6 で終了する
    And 20260830T113000-JOB001-3f9a1c2e.green はディレクトリのままで中に新しいファイルは作られず、hang-detector-notified/ に ".tmp" で終わるファイルは残っていない

  Scenario: 規定の値の印は不正として扱わない
    Given RAPID_CROSSCHECK_MODE=off で hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green の内容が "EXEC_ERROR_NOTIFIED" + LF で、green/exitcode.txt の中身が 1 である
    When `hang-detector.sh` を実行する
    Then stderr に "error:" / "alert:" で始まる行は出ず、終了コード 0 で終了する

  Scenario: 印の不正は対象ごとに 1 行ずつ対象の順に出す
    Given RAPID_CROSSCHECK_MODE=off で、20260830T113000-JOB001-3f9a1c2e の blue と green(どちらも background、上限 60 分、started-at.txt が 2026-08-30T11:30:05Z)がともに exitcode.txt も aborted.txt も無く、RELAY_GATE_NOW=2026-08-30T12:00:00Z(上限以内)である
    And hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.blue と hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green の内容がどちらも空である
    When `hang-detector.sh` を実行する
    Then stderr は "error: notified mark invalid run_id=20260830T113000-JOB001-3f9a1c2e role=blue path: ..." と "error: notified mark invalid run_id=20260830T113000-JOB001-3f9a1c2e role=green path: ..." の 2 行がこの順に出て、終了コード 6 で終了する

  Scenario: foreground の異常の印は NOTIFIED の 1 行で、次の回に再び知らせない
    Given blue(foreground)が途中で消えており、印が無い
    When `hang-detector.sh` を 2 回実行する
    Then 1 回目だけ kind=run-vanished の行が出て、hang-detector-notified/<run_id>.foreground.run-vanished の内容は "NOTIFIED" + LF である

  Scenario: 管理 DB が回復したら印を消し、次に止まったときにまた知らせる
    Given 印 management-db がある
    When 管理 DB につながる回の `hang-detector.sh` を実行し、次に管理 DB を止めてもう一度実行する
    Then 1 回目に印 management-db は消え、2 回目に kind=management-db-unavailable の行が 1 行出る
