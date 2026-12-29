# source: docs/specs/latest/実行監視業務/background 実行監視フロー/background 実行の経過時間と終了状態を判定する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: background 実行の経過時間と終了状態を判定する - 実行監視・復旧ティア

  Scenario: 成果物だけでハング疑いを判定する(off)
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green が無い
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に job_id=JOB001 slots.green.mode=background slots.green.hang_detect_limit_minutes=60 がある
    And green/started-at.txt が 2026-08-30T11:30:05Z、exitcode.txt が無く、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When `hang-detector.sh --verbose` を実行する
    Then 終了コード 0 で stdout は 0 行、stderr に "info: judged run_id=20260830T113000-JOB001-3f9a1c2e role=green judgement=HANG_SUSPECTED elapsed_minutes=74 limit_minutes=60" と "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" が出る

  Scenario: 継続監視は通知しない
    Given 同じ run で RELAY_GATE_NOW=2026-08-30T12:00:00Z である
    When `hang-detector.sh --verbose` を実行する
    Then 終了コード 0 で stderr に "judgement=MONITORING elapsed_minutes=29 limit_minutes=60" を含む行が出て、"alert:" で始まる行は出ない

  Scenario: 正常終了は COMPLETED と判定する
    Given 同じ run の green/exitcode.txt の中身が 0 である
    When `hang-detector.sh --verbose` を実行する
    Then 終了コード 0 で stderr に "judgement=COMPLETED" を含む行が出る

  Scenario: aborted.txt がある slot 実行は COMPLETED と判定する(SPEC-010-01)
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=background があり、monitor_records に run_id=20260830T113000-JOB001-3f9a1c2e role=green monitor_status=MONITORING の行がある
    And green/exitcode.txt が無く green/aborted.txt(中身 2026-08-30T12:40:00Z)があり、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When `hang-detector.sh --verbose` を実行する
    Then 終了コード 0 で stderr に "info: judged run_id=20260830T113000-JOB001-3f9a1c2e role=green judgement=COMPLETED" で始まる行が出て、"alert:" で始まる行は出ない
    And slot_executions は SELECT されない(状態は成果物ファイルから導出する)

  Scenario: off でも aborted.txt がある slot 実行は COMPLETED と判定する(SPEC-010-01)
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、green/exitcode.txt が無く green/aborted.txt がある
    When `hang-detector.sh --verbose` を実行する
    Then 終了コード 0 で stderr に "judgement=COMPLETED" を含む行が出て、管理 DB には接続しない

  Scenario: aborted.txt.tmp は無視する
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、hang-detector-notified/20260830T113000-JOB001-3f9a1c2e.green が無い
    And green/exitcode.txt が無く green/aborted.txt.tmp だけがあり、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When `hang-detector.sh --verbose` を実行する
    Then 判定は HANG_SUSPECTED で(確定名の aborted.txt が無いため RUNNING と導出する)、終了コード 0 で終了する

  Scenario: facade/ 直下の run_id 形式のディレクトリだけを run として列挙する
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off がある
    And $RELAY_GATE_ARTIFACT_ROOT/facade/ 直下に 20260830T113000-JOB001-3f9a1c2e(green/started-at.txt と execution-spec.json あり)、20260830T113000-JOB001-3f9a1c2e.tmp、work と名付けたディレクトリがある
    And $RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/ と $RELAY_GATE_ARTIFACT_ROOT/housekeep-pending/20260801T020000-JOB001-1a2b3c4d/green/started-at.txt がある
    When `hang-detector.sh --verbose` を実行する
    Then stderr の "info: judged" で始まる行は run_id=20260830T113000-JOB001-3f9a1c2e の行だけである
    And 20260830T113000-JOB001-3f9a1c2e.tmp・work・hang-detector-notified・housekeep-pending・20260801T020000-JOB001-1a2b3c4d について warn 行も info 行も出ない

  Scenario: execution-spec.json が無い run は判定対象外にする
    Given facade/20260830T113000-JOB002-9a8b7c6d/execution-spec.json が無く green/started-at.txt がある
    When `hang-detector.sh --verbose` を実行する
    Then 終了コード 0 で stderr に "warn: execution-spec missing run_id=20260830T113000-JOB002-9a8b7c6d path: $RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB002-9a8b7c6d/execution-spec.json" が出る
    And stderr に "info: judged run_id=20260830T113000-JOB002-9a8b7c6d" で始まる行は出ず、monitor_records に該当 run_id の行は作られない

  Scenario: hang-detector.env に HANG_DB_CONN_REF が無い
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=background があり、RELAY_GATE_CONFIG_DIR=/etc/relay-gate の hang-detector.env に HANG_DB_CONN_REF が無い
    When `hang-detector.sh` を実行する
    Then 終了コード 2 で stderr に "error: option required option=HANG_DB_CONN_REF path: /etc/relay-gate/hang-detector.env" が出て、走査は行われない

  Scenario: 未知のオプション
    When `hang-detector.sh --all` を実行する
    Then 終了コード 2 で stderr に "error: unknown option option=--all" が出る

  Scenario Outline: hang-detector.env の監視の調整値が正の整数でなければ走査しない
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、RELAY_GATE_CONFIG_DIR=/etc/relay-gate の hang-detector.env の内容が "<line>" の 1 行である
    When `hang-detector.sh` を実行する
    Then 終了コード 2 で stderr は "error: invalid value key=<key> value=<value> path: /etc/relay-gate/hang-detector.env" と "hint: use a positive integer" の 2 行で、走査は行われない

    Examples:
      | line                                | key                             | value |
      | RAPID_HANG_DETECT_LIMIT_MINUTES=0   | RAPID_HANG_DETECT_LIMIT_MINUTES | 0     |
      | HANG_SCAN_WINDOW_HOURS=072          | HANG_SCAN_WINDOW_HOURS          | 072   |
      | HANG_SCAN_WINDOW_HOURS=             | HANG_SCAN_WINDOW_HOURS          |       |

  Scenario: off では HANG_DB_CONN_REF が無くても監視の調整値と字下げしたコメント行を受理する
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、hang-detector.env の内容が "  # tuning"、"RAPID_HANG_DETECT_LIMIT_MINUTES=90"、"HANG_SCAN_WINDOW_HOURS=24" の 3 行である
    And 走査する run が 1 つも無い
    When `hang-detector.sh` を実行する
    Then 終了コード 0 で stderr に "error:" / "warn:" で始まる行は出ない

  Scenario: 設定エラーが複数あるときは検査の順で最初の 1 件だけを出す
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=background があり、hang-detector.env に HANG_DB_CONN_REF が無く、RAPID_HANG_DETECT_LIMIT_MINUTES=abc がある
    When `hang-detector.sh` を実行する
    Then 終了コード 2 で stderr は "error: option required option=HANG_DB_CONN_REF path: /etc/relay-gate/hang-detector.env" の 1 行だけである

  Scenario: hang-detector.env の未知のキーは warn を出して続ける
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、hang-detector.env の内容が "ALERT_MAIL_TO=ops@example.com" の 1 行で、走査する run が 1 つも無い
    When `hang-detector.sh` を実行する
    Then 終了コード 0 で stderr は "warn: unknown key key=ALERT_MAIL_TO path: /etc/relay-gate/hang-detector.env" の 1 行だけである

  Scenario: 未知のキーの warn は走査を始めるときにファイル内の出現順で、走査中の warn 行より前に出す
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、RELAY_GATE_CONFIG_DIR=/etc/relay-gate の hang-detector.env の内容が "ZZZ_NOTE=1"、"HANG_SCAN_WINDOW_HOURS=72"、"AAA_NOTE=2" の 3 行である
    And facade/20260830T113000-JOB002-9a8b7c6d/ に green/started-at.txt(中身 2026-08-30T11:30:05Z)があり execution-spec.json が無く、RELAY_GATE_NOW=2026-08-30T12:45:00Z である(run は走査の窓の内側)
    When `hang-detector.sh` を実行する
    Then 終了コード 0 で stderr は次の 3 行がこの順に出る(キー名の順ではなく行番号の順)
      | 行 |
      | warn: unknown key key=ZZZ_NOTE path: /etc/relay-gate/hang-detector.env |
      | warn: unknown key key=AAA_NOTE path: /etc/relay-gate/hang-detector.env |
      | warn: execution-spec missing run_id=20260830T113000-JOB002-9a8b7c6d path: $RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB002-9a8b7c6d/execution-spec.json |

  Scenario: 管理 DB に接続できない回も未知のキーの warn を先に出す
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=background があり、hang-detector.env の内容が "HANG_DB_CONN_REF=relaygate-db"、"ALERT_MAIL_TO=ops@example.com" の 2 行で、relaygate-db の接続先に接続できない
    When `hang-detector.sh` を実行する
    Then 終了コード 0 で stderr は "warn: unknown key key=ALERT_MAIL_TO" で始まる行と、"alert: level=warning kind=management-db-unavailable" で始まる行がこの順に出る

  Scenario: 未知のキーがあっても off で印の置き場を読めない回は error 1 行だけを出す
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、hang-detector.env の内容が "ALERT_MAIL_TO=ops@example.com" の 1 行で、$RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/ が hang-detector.sh のプロセスユーザーから読めない
    When `hang-detector.sh` を実行する
    Then 終了コード 6 で stderr は "error: notified mark dir is not readable path: $RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified" の 1 行だけで、"warn: unknown key" で始まる行は出ない

  Scenario: 管理 DB を使う設定でも未知のキーの warn は SELECT のあと、alert 行より前に出す
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=background があり、RELAY_GATE_CONFIG_DIR=/etc/relay-gate の hang-detector.env の内容が "HANG_DB_CONN_REF=relaygate-db"、"ALERT_MAIL_TO=ops@example.com" の 2 行で、relaygate-db に接続でき、monitor_records に該当の行が無い
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に job_id=JOB001 slots.green.mode=background slots.green.hang_detect_limit_minutes=60 があり、green/started-at.txt が 2026-08-30T11:30:05Z で exitcode.txt が無く、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When `hang-detector.sh` を実行する
    Then 終了コード 0 で stderr は "warn: unknown key key=ALERT_MAIL_TO path: /etc/relay-gate/hang-detector.env" と "alert: level=warning kind=hang-suspected run_id=20260830T113000-JOB001-3f9a1c2e role=green job_id=JOB001 elapsed_minutes=74" の 2 行がこの順に出る

  Scenario: 未知のキーの warn は成果物ルートの読み取り失敗の error 行より前に出す
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=background があり、RELAY_GATE_CONFIG_DIR=/etc/relay-gate の hang-detector.env の内容が "HANG_DB_CONN_REF=relaygate-db"、"ALERT_MAIL_TO=ops@example.com" の 2 行で、relaygate-db に接続でき、走査する速報比較依頼が無い
    And $RELAY_GATE_ARTIFACT_ROOT/facade/ が hang-detector.sh のプロセスユーザーから列挙できない
    When `hang-detector.sh` を実行する
    Then 終了コード 6 で stderr は "warn: unknown key key=ALERT_MAIL_TO path: /etc/relay-gate/hang-detector.env" と、"error: artifact root is not readable path: " で始まる 1 行の 2 行がこの順に出る

  Scenario: off で成果物ルートが読めず印の置き場の存在を確認できない回は error 1 行だけを出す
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、hang-detector.env の内容が "ALERT_MAIL_TO=ops@example.com" の 1 行で、$RELAY_GATE_ARTIFACT_ROOT に hang-detector.sh のプロセスユーザーの検索権限が無い
    When `hang-detector.sh` を実行する
    Then 終了コード 6 で stderr は "error: notified mark dir is not readable path: $RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified" の 1 行だけで、"warn: unknown key" / "error: artifact root is not readable" で始まる行は出ない

  Scenario: 成果物ルートがディレクトリでなければ走査前の設定エラーにする
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、hang-detector.env の内容が "ALERT_MAIL_TO=ops@example.com" の 1 行で、RELAY_GATE_ARTIFACT_ROOT=/var/relay-gate が通常のファイルである
    When `hang-detector.sh` を実行する
    Then 終了コード 2 で stderr は "error: artifact root not found path: /var/relay-gate" の 1 行だけで、"warn: unknown key" で始まる行は出ない

  Scenario: feature-flag.env の未知のキーと FINAL_ で始まるキーは hang-detector.sh では検査しない
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off と "LEGACY_FLAG=1" と "FINAL_CROSSCHECK_MODE=on" があり、hang-detector.env の内容が "HANG_SCAN_WINDOW_HOURS=72" の 1 行で、走査する run が 1 つも無い
    When `hang-detector.sh` を実行する
    Then 終了コード 0 で stderr は 0 行である

  Scenario: 未知のキーがあっても走査前の設定エラーで止まる回は warn を出さない
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、RELAY_GATE_CONFIG_DIR=/etc/relay-gate の hang-detector.env の内容が "ALERT_MAIL_TO=ops@example.com"、"HANG_SCAN_WINDOW_HOURS=0" の 2 行である
    When `hang-detector.sh` を実行する
    Then 終了コード 2 で stderr は "error: invalid value key=HANG_SCAN_WINDOW_HOURS value=0 path: /etc/relay-gate/hang-detector.env" と "hint: use a positive integer" の 2 行だけで、"warn: unknown key" で始まる行は出ない

  Scenario: 管理 DB に接続できない回も成果物の走査を続ける
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=foreground があり、HANG_DB_CONN_REF=relaygate-db の接続先に接続できない
    And facade/20260830T113000-JOB001-3f9a1c2e/green/started-at.txt が 2026-08-30T11:30:05Z で exitcode.txt が無く、facade/20260830T113000-JOB002-9a8b7c6d/ には green/started-at.txt があり execution-spec.json が無く、RELAY_GATE_NOW=2026-08-30T12:45:00Z である
    When `hang-detector.sh --verbose` を実行する
    Then 終了コード 0 で stdout は 0 行、stderr に "warn: execution-spec missing" と "info: judged" で始まる行、kind=management-db-unavailable と kind=hang-suspected の "alert:" 行が出る
    And 実行ログに "management db connection failed conn_ref=relaygate-db" を含む行が残る

  Scenario: off で印の置き場を読めない回は走査しない
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、$RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/ が hang-detector.sh のプロセスユーザーから読めない
    And facade/20260830T113000-JOB001-3f9a1c2e/ の green の判定が HANG_SUSPECTED になる成果物がある
    When `hang-detector.sh --verbose` を実行する
    Then 終了コード 6 で stderr は "error: notified mark dir is not readable path: $RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified" の 1 行だけで、"alert:" / "info: judged" で始まる行は出ない

  Scenario Outline: foreground の異常は上限時間によらず判定する
    Given facade/20260830T113000-JOB001-3f9a1c2e/ の foreground が <状態> である
    When `hang-detector.sh` を実行する
    Then stderr に "alert: level=error kind=<kind> run_id=20260830T113000-JOB001-3f9a1c2e" で始まる行が 1 行出て、終了コード 6 で終了する

    Examples:
      | 状態 | kind |
      | receiver.lock のファイルがあって外れており、received.txt が無い | receiver-lost |
      | receiver.lock は保持され、running.lock のファイルがあって外れており、exitcode.txt も aborted.txt も無い | run-vanished |
      | outcome.txt が result-unknown | result-unknown |
      | outcome.txt が stop-unconfirmed | stop-unconfirmed |

  Scenario: execution-spec.json が無い run の印は読まない
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off があり、facade/20260830T113000-JOB002-9a8b7c6d/ に green/started-at.txt があり execution-spec.json が無く、hang-detector-notified/20260830T113000-JOB002-9a8b7c6d.green の内容が空である
    When `hang-detector.sh` を実行する
    Then 終了コード 0 で stderr は "warn: execution-spec missing run_id=20260830T113000-JOB002-9a8b7c6d path: $RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB002-9a8b7c6d/execution-spec.json" の 1 行だけで、"error: notified mark invalid" で始まる行は出ず、印の内容は変わらない

  Scenario: ロックのファイルが無い run は異常にしない
    Given facade/20260830T113000-JOB001-3f9a1c2e/ の foreground は exitcode.txt が 0 で、receiver.lock も running.lock も received.txt も無い
    When `hang-detector.sh` を実行する
    Then 終了コード 0 で、stderr に "alert:" で始まる行は出ない

  Scenario Outline: 検証が始まらない理由で知らせるかどうかを分ける
    Given foreground の started-at.txt から FOREGROUND_START_LIMIT_SEC + 300 秒を過ぎ、green/skipped.txt が <内容> である
    When `hang-detector.sh` を実行する
    Then kind=verification-not-started の alert 行は <行数> 行である

    Examples:
      | 内容 | 行数 |
      | 無い(started-at.txt も exitcode.txt も無い) | 1 |
      | reason=config | 1 |
      | reason=single-container | 1 |
      | reason=foreground-not-started | 0 |
      | reason=stopped | 0 |

  Scenario: 比較の抜けは両系の終了から一定の時間がたってから判定する
    Given blue と green の exitcode.txt がどちらも 0 で、比較依頼の行が無く、遅いほうの exitcode.txt の更新から 60 秒である
    When `hang-detector.sh` を実行し、更新から COMPLETION_NOTICE_LIMIT_SEC + 300 秒を過ぎてもう一度実行する
    Then 1 回目に alert 行は無く、2 回目に kind=compare-missing の行が 1 行出る

  Scenario: background の停止未確認は実行エラーとして知らせる
    Given green(background)の outcome.txt が stop-unconfirmed、exitcode.txt が 6 である
    When `hang-detector.sh` を実行する
    Then stderr に "alert: level=warning kind=background-exec-error run_id=20260830T113000-JOB001-3f9a1c2e role=green" で始まる行が 1 行出る
