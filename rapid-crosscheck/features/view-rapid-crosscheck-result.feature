# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報比較結果を参照する/tier-rapid-crosscheck.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 速報比較結果を参照する - 速報クロスチェックティア

  Scenario: 依頼を run_id で固定 10 行で出力する
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, job_id=JOB001, status=SUCCEEDED, exit_code=0 の行があり、rapid_runs に同 run_id, blue_status=SUCCEEDED, green_status=SUCCEEDED の行がある
    When `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コード 0 で stdout は固定 10 行で、`request_status=SUCCEEDED` と `exit_code=0` を含む

  Scenario: --show-output で依頼の stdout / stderr 本文を出す
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, stdout="result=NG mismatch=12", stderr="rows differ" の行がある
    When `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e --show-output` を実行する
    Then 終了コード 0 で stdout の 10 行の後に `--- stdout ---`、`result=NG mismatch=12`、`--- stderr ---`、`rows differ` が順に出る

  Scenario: run_id の形式が不正
    Given 引数 `--run-id abc`
    When `rapid-crosscheck-result.sh --run-id abc` を実行する
    Then 終了コード 2 で stderr に `error: invalid value option=--run-id value=abc` が出る

  Scenario: 未知のオプション
    When `rapid-crosscheck-result.sh --run-id 20260830T113000-JOB001-3f9a1c2e --json` を実行する
    Then 終了コード 2 で stderr に `error: unknown option option=--json` が出る
