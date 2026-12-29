# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報クロスチェック runner へ完了通知を送信する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 速報クロスチェック runner へ完了通知を送信する

  Scenario: blue の完了通知が rapid_runs に登録される(SPEC-005-01)
    Given feature flag 設定に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh が定義されている
    And rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e, blue_status=NULL, green_status=NULL の行がある
    And facade/20260830T113000-JOB001-3f9a1c2e/blue/exitcode.txt の中身が `0` である
    When blue runner が実装実行を終えて Runner Result を公開する
    Then 検証の受け持ちは `/opt/relay-gate/rapid-crosscheck-runner.sh blue-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を起動する(送信先は環境変数 RAPID_CROSSCHECK_RUNNER の値。成果物のファイルパスは引数に含まれない)
    And rapid_runs の blue_status は `SUCCEEDED`、blue_completed_at はローカル ISO 8601(タイムゾーン指示子なし)の値である
    And green_status は NULL のままである

  Scenario: 設定された参照名で管理 DB に接続して完了結果を登録する(SPEC-005-06)
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh が定義されている
    And 速報クロスチェック設定 $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env に `RAPID_DB_CONN_REF=relaygate-db` の行があり、認証情報の値は含まれない
    And rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e, blue_status=NULL の行がある
    When blue(foreground)が exit_code=0 で実装実行を終え、検証の受け持ちが完了通知を送る
    Then 速報クロスチェック runner は参照名 `relaygate-db` から解決した接続情報で管理 DB に接続し、rapid_runs.blue_status は `SUCCEEDED` になる
    And 速報クロスチェック runner の終了コードは 0 で、rapid-crosscheck.env 以外から接続先を解決しない

  Scenario: RAPID_CROSSCHECK_MODE=foreground でも background と同じく通知する(SPEC-005-04)
    Given feature flag 設定に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=foreground RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh が定義されている
    And rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e, green_status=NULL の行がある
    When green runner が exit_code=0 で実装実行を終えて Runner Result を公開する
    Then green runner は `/opt/relay-gate/rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を起動する
    And rapid_runs の green_status は `SUCCEEDED` になる(background のときと同じ)

  Scenario: green 未完了でも blue の通知は完結する(SPEC-005-01)
    Given RAPID_CROSSCHECK_MODE=background で run_id=20260830T113000-JOB001-3f9a1c2e の green slot が RUNNING である
    When blue(foreground)が exit_code=3 で終わり、検証の受け持ちが完了通知を送る
    Then rapid-crosscheck-runner.sh は終了コード 0 で終了し rapid_runs.blue_status は `FAILED` になる
    And 検証の受け持ちは green の状態を参照せず、blue runner の終了コードは exitcode.txt の `3` のままである

  Scenario: aborted.txt がある slot でも完了通知は通常どおり送る(SPEC-005-01)
    Given RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh で run_id=20260830T113000-JOB001-3f9a1c2e の green slot(background)に対して運用者が abort-green を実行し、facade/20260830T113000-JOB001-3f9a1c2e/green/aborted.txt が公開されている
    And 中止後も green の実装スクリプトが走り切り、facade/20260830T113000-JOB001-3f9a1c2e/green/exitcode.txt が `0` で公開された
    When green runner が Runner Result の公開に続けて完了通知を送る
    Then green runner は aborted.txt の有無を判断せず `/opt/relay-gate/rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を通常どおり起動する
    And rapid_runs.green_status は `SUCCEEDED` になり、比較依頼の要否は green runner ではなく速報クロスチェック runner(dispatcher)が判断する(条件「中止済み run の比較依頼作成除外」。UC「両系成功時に速報比較依頼を作成する」)

  Scenario: RAPID_CROSSCHECK_MODE=off では通知しない(SPEC-005-04)
    Given feature flag 設定に BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off が定義されている
    And 管理 DB の接続設定が存在しない
    When green runner が exit_code=0 で実装実行を終える
    Then 速報クロスチェック runner(RAPID_CROSSCHECK_RUNNER)は起動されない
    And 管理 DB への接続は行われず、green runner は終了コード 0 で終了する

  Scenario: 通知先が終了コード 6 でも Runner Result は変わらない(SPEC-005-01)
    Given RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh で rapid_runs の UPDATE が SQL エラーになる(例: green_status 列に対する権限が無い)
    And facade/20260830T113000-JOB001-3f9a1c2e/green/exitcode.txt の中身が `0` である
    When green runner が完了通知を送る
    Then 速報クロスチェック runner は stderr に `error: management db update failed run_id=20260830T113000-JOB001-3f9a1c2e role=green` を出し終了コード 6 で終了する
    And green runner の実行ログに `WARN completion notice failed run_id=20260830T113000-JOB001-3f9a1c2e role=green runner=/opt/relay-gate/rapid-crosscheck-runner.sh exit_code=6` が残る
    And facade/20260830T113000-JOB001-3f9a1c2e/green/ の stdout.log / stderr.log / exitcode.txt は通知前と同一で(stderr.log への追記なし)、exitcode.txt は `0` のまま、green runner の終了コードは 0 である

  Scenario: 通知失敗を運用者が同じ引数の再実行で復旧する(SPEC-005-01)
    Given run_id=20260830T113000-JOB001-3f9a1c2e の green の完了通知が終了コード 6 で失敗し、rapid_runs.green_status が NULL、exitcode.txt が `0` である
    And 管理 DB が復旧している
    When 運用者が `/opt/relay-gate/rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を再実行する
    Then 終了コードは 0 で rapid_runs.green_status は `SUCCEEDED` になり、green の Runner Result と業務ジョブのジョブスケジューラ応答は変わらない
    And 同じコマンドをもう 1 回実行しても終了コードは 0 で rapid_runs の green_* 列は変わらない(先勝ち。完了結果は一度だけ登録される)

  Scenario: 通知失敗は見回りが比較の抜けとして知らせる(SPEC-005-01)
    Given run_id=20260830T113000-JOB001-3f9a1c2e の green(background)の完了通知が終了コード 6 で失敗し、rapid_runs.green_status が NULL、facade/20260830T113000-JOB001-3f9a1c2e/green/exitcode.txt が `0` である
    When ジョブスケジューラが hang-detector.sh を起動する
    Then green の監視対象は exitcode.txt=0 により正常終了と判定される
    And blue の exitcode.txt も `0` なので、stderr に "alert: level=warning kind=compare-missing run_id=20260830T113000-JOB001-3f9a1c2e" で始まる行が 1 行出る(復旧は運用者の同一引数再実行)
