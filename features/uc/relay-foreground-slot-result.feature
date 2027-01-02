# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/spec.md#E2E完了条件(BDD)
# 転写: 正常系・異常系の 2 ブロックを意訳せず結合(uc_id=f0147a84)
Feature: foreground slot の結果をジョブスケジューラへ中継する

  Scenario: foreground の 3 ファイルをそのまま中継する(SPEC-002-02)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background がある
    And blue の実装は stdout に "processed 120 rows" を、stderr に "warn: skipped 2 rows" を出し終了コード 0 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then ジョブスケジューラが受け取る標準出力は "processed 120 rows" とバイト単位で同一である
    And 標準エラーは "warn: skipped 2 rows" とバイト単位で同一である
    And 終了コードは 0 である
    And 標準出力・標準エラーに run_id や relay-gate の文字列は含まれない

  Scenario: foreground の 3 ファイルをそのまま中継する(SPEC-002-02) (facade.sh を直接起動)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background がある
    And blue の実装は stdout に "processed 120 rows" を、stderr に "warn: skipped 2 rows" を出し終了コード 0 で終了する
    When ジョブスケジューラが facade.sh JOB001 を実行する
    Then ジョブスケジューラが受け取る標準出力は "processed 120 rows" とバイト単位で同一である
    And 標準エラーは "warn: skipped 2 rows" とバイト単位で同一である
    And 終了コードは 0 である
    And 標準出力・標準エラーに run_id や relay-gate の文字列は含まれない


  Scenario: 非 0 の exitcode.txt をそのまま終了コードにする
    Given blue の実装は終了コード 4 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then ジョブスケジューラが受け取る終了コードは 4 である
    And 標準エラーは blue の stderr.log とバイト単位で同一で、"relay-gate:" で始まる行は無い

  Scenario: 非 0 の exitcode.txt をそのまま終了コードにする (facade.sh を直接起動)
    Given blue の実装は終了コード 4 で終了する
    When ジョブスケジューラが facade.sh JOB001 を実行する
    Then ジョブスケジューラが受け取る終了コードは 4 である
    And 標準エラーは blue の stderr.log とバイト単位で同一で、"relay-gate:" で始まる行は無い


  Scenario: 実装が relay-gate の値と同じ終了コードを返しても状態行を出さない
    Given blue の実装は stderr に "business error" を出し、1 回目は終了コード 6、2 回目は 3 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を 2 回続けて実行する
    Then 受け取る終了コードは 6 と 3 で、標準エラーはどちらも "business error" とバイト単位で同一である
    And 2 回目の実装も起動される(1 回目はもう動いていない)

  Scenario: 速報クロスチェックが失敗しても応答は変わらない(SPEC-005-05)
    Given BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background で blue は終了コード 0、green は終了コード 1 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then ジョブスケジューラが受け取る終了コードは 0 であり、標準出力・標準エラーは blue の stdout.log / stderr.log と同一である

  Scenario: 速報クロスチェックが失敗しても応答は変わらない(SPEC-005-05) (facade.sh を直接起動)
    Given BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background で blue は終了コード 0、green は終了コード 1 で終了する
    When ジョブスケジューラが facade.sh JOB001 を実行する
    Then ジョブスケジューラが受け取る終了コードは 0 であり、標準出力・標準エラーは blue の stdout.log / stderr.log と同一である


  Scenario: background の完了を待たずに応答する
    Given BLUE_MODE=foreground GREEN_MODE=background で blue は 5 秒、green は 600 秒で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then facade は blue 終了後 10 秒以内に応答し、その時点で green は実行中である

  Scenario: background の完了を待たずに応答する (facade.sh を直接起動)
    Given BLUE_MODE=foreground GREEN_MODE=background で blue は 5 秒、green は 600 秒で終了する
    When ジョブスケジューラが facade.sh JOB001 を実行する
    Then facade は blue 終了後 10 秒以内に応答し、その時点で green は実行中である


  Scenario: 中継完了で parallel_run を COMPLETED にする(SPEC-011-01)
    Given RAPID_CROSSCHECK_MODE=background で parallel_runs の run_id が RUNNING である
    When facade が foreground の 3 ファイルを中継し終え、検証の受け持ちが foreground の終了を確かめる
    Then parallel_runs の該当行は status=COMPLETED で completed_at が設定されている
    And green(background)がまだ実行中でも COMPLETED である

  Scenario: RAPID_CROSSCHECK_MODE=off では中継後に管理 DB へ触れない
    Given RAPID_CROSSCHECK_MODE=off である
    When facade が foreground の 3 ファイルを中継し終える
    Then 管理 DB への接続は発生しない

  Scenario: runner が消えて結果を確かめられない場合は結果不明で終える
    Given blue runner が exitcode.txt を書く前に異常終了し、実装も動いておらず、終了コードの記録も無い
    When facade の wait が戻る
    Then facade は終了コード 6 で終了する
    And 標準エラーの最後の行が "relay-gate: status=result-unknown rerun=check run_id=<run_id>" で始まる
    And RAPID_CROSSCHECK_MODE=background の parallel_runs は COMPLETED になる(foreground の slot 実行は、中止まで RUNNING とみなす)

  Scenario: runner が消えても実装の結果を返す
    Given blue の実装が手元で実行中で、あと 5 秒で標準出力に "done" を書いて終了コード 0 で終わる
    When blue runner だけを強制終了する
    Then 標準出力が "done"、終了コードが 0 で、facade/<run_id>/blue/exitcode.txt に 0 がある
    And 標準エラーに "relay-gate:" で始まる行は無い

  Scenario: foreground の 3 ファイルが揃わない場合は終了コード 6
    Given blue runner が exitcode.txt を書く前に異常終了した(started-at.txt のみ存在)
    When facade の wait が戻る
    Then facade は終了コード 6 で終了する
    And 標準エラーに "error: foreground runner result incomplete run_id=<run_id> role=blue" が出る
    And RAPID_CROSSCHECK_MODE=background の parallel_runs は RUNNING のままである
