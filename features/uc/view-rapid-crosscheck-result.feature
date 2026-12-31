# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報比較結果を参照する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 速報比較結果を参照する

  Scenario: 比較 OK の依頼を参照する(SPEC-011-02)
    Given RAPID_CROSSCHECK_MODE=background である
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=SUCCEEDED, exit_code=0, worker_id=worker-01, requested_at=2026-08-30T11:46:00, completed_at=2026-08-30T11:47:01, stdout="result=OK rows=1000", stderr="" の行がある
    And rapid_runs に run_id=20260830T113000-JOB001-3f9a1c2e, blue_status=SUCCEEDED, green_status=SUCCEEDED の行がある
    When 運用者が `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コードは 0 である
    And stdout は固定 10 行で、`run_id=20260830T113000-JOB001-3f9a1c2e` / `job_id=JOB001` / `request_status=SUCCEEDED` / `blue_status=SUCCEEDED` / `green_status=SUCCEEDED` / `exit_code=0` / `worker_id=worker-01` / `requested_at=2026-08-30T11:46:00` / `completed_at=2026-08-30T11:47:01` / `predecessors_failed=-` の順である
    And final_crosscheck_requests は参照されない

  Scenario: 比較 NG の依頼を参照する(SPEC-005-05)
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, status=FAILED, exit_code=3, stdout="result=NG mismatch=12", stderr="rows differ" の行がある
    And rapid_runs に同 run_id, blue_status=SUCCEEDED, green_status=SUCCEEDED の行がある
    When 運用者が `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コードは 0 である
    And stdout に `request_status=FAILED` と `exit_code=3` が出る
    And stderr に `info: rapid result is for investigation only; use final crosscheck for release decision` が出る

  Scenario: --show-output で比較ツールの出力本文を確認する
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, stdout="result=NG mismatch=12", stderr="rows differ" の行がある
    When 運用者が `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e --show-output` を実行する
    Then 終了コードは 0 である
    And stdout の 10 行の後に空行 1 行、`--- stdout ---` 行、`result=NG mismatch=12` 行、`--- stderr ---` 行、`rows differ` 行の順で出る(`_cross-cutting/ux-ui/data-visualization.md` の `--show-output` 出力構造が正)

  Scenario: 存在しない run_id を参照する
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB999-00000000 の行が無い
    When 運用者が `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB999-00000000` を実行する
    Then 終了コードは 3 である
    And stderr に `error: rapid crosscheck request not found run_id=20260830T113000-JOB999-00000000` が出る
    And stdout は 0 行である

  Scenario: RAPID_CROSSCHECK_MODE=off で参照する
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off が定義されている
    When 運用者が `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コードは 3 である
    And stderr に `error: rapid crosscheck is off; no management db to query mode=off` が出る
    And 管理 DB への接続は行われない

  Scenario: 前の検証側が成功しないまま動いた検証側の結果を参照する(SPEC-018-05)
    Given 前の検証側が失敗したまま動いた検証側の速報比較が終わっている
    When 速報比較結果を参照する
    Then 成功していなかった前の実行の run_id が出る
