# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報クロスチェック runner へ完了通知を送信する/tier-rapid-crosscheck.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 速報クロスチェック runner へ完了通知を送信する - 速報クロスチェックティア

  Scenario: blue-completed で blue 列を更新する
    Given rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e, blue_status=NULL の行がある
    When `rapid-crosscheck-runner.sh blue-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を実行する
    Then 終了コード 0 で stdout に `role=blue` と `slot_status=SUCCEEDED` が出て、rapid_runs.blue_status は SUCCEEDED、green_status は NULL のままである

  Scenario: exit_code が非 0 なら FAILED として登録する
    Given rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e, green_status=NULL の行がある
    When `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 6` を実行する
    Then 終了コード 0 で rapid_runs.green_status は FAILED である

  Scenario: 必須オプションが欠落している
    When `rapid-crosscheck-runner.sh blue-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001` を実行する
    Then 終了コード 2 で stderr に `error: option required option=--exit-code` が出て、管理 DB は更新されない

  Scenario: rapid-crosscheck.env に RAPID_DB_CONN_REF が無い
    Given $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env に RAPID_DB_CONN_REF の行が無い
    When `rapid-crosscheck-runner.sh blue-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を実行する
    Then 終了コード 2 で stderr に `error: option required option=RAPID_DB_CONN_REF path: $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env` が出て、管理 DB へは接続しない

  Scenario: rapid-crosscheck.env が無い
    Given $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env が存在しない
    When `rapid-crosscheck-runner.sh blue-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を実行する
    Then 終了コード 2 で stderr に `error: config file not found path: $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env` が出て、管理 DB へは接続しない

  Scenario: rapid_runs に行が無い
    Given rapid_runs に run_id=20260830T113000-JOB002-aaaaaaaa の行が無い
    When `rapid-crosscheck-runner.sh blue-completed --run-id 20260830T113000-JOB002-aaaaaaaa --job-id JOB002 --exit-code 0` を実行する
    Then 終了コード 3 で stderr に `error: rapid run not found run_id=20260830T113000-JOB002-aaaaaaaa` が出る

  Scenario: 再通知は既存値を保持して 0 で終了する(先勝ち)
    Given rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e, blue_status=SUCCEEDED, blue_completed_at=2026-08-30T11:46:00 の行がある
    When `rapid-crosscheck-runner.sh blue-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 3` を実行する
    Then 終了コード 0 で stderr は 0 行、rapid_runs.blue_status は SUCCEEDED、blue_completed_at は 2026-08-30T11:46:00 のままである

  Scenario: 速報クロスチェック設定の参照名で管理 DB に接続する(SPEC-005-06)
    Given $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env に `RAPID_DB_CONN_REF=relaygate-db` の行があり、パスワード等の認証情報の値は含まれない
    And rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e, green_status=NULL の行がある
    When `rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0` を実行する
    Then gateway は参照名 `relaygate-db` から解決した接続情報で管理 DB に接続し、終了コード 0 で rapid_runs.green_status は SUCCEEDED になる
