# source: docs/specs/latest/実行復旧業務/background 側リランフロー/リラン対象を検証する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: リラン対象を検証する

  Scenario: background で完了した green は検証を通過する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json が存在し green の mode が background である
    And facade/20260830T113000-JOB001-3f9a1c2e/green/ に started-at.txt と aborted.txt があり exitcode.txt は無い
    And RAPID_CROSSCHECK_MODE=background である
    When ジョブスケジューラが `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 事前検証を通過し UC「元の execution-spec.json から復元して新しい run_id で起動する」へ進む
    And 実行ログ background-rerun.sh.log に `INFO precheck passed source_run_id=20260830T113000-JOB001-3f9a1c2e role=green mode=background status=ABORTED` が残る
    And 事前検証で slot_executions は読まれない

  Scenario: ABORTED の速報比較依頼は検証を通過する(SPEC-009-03)
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=ABORTED がある
    When ジョブスケジューラが `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を起動する
    Then 事前検証を通過し UC「速報比較依頼だけを新規作成する」へ進む
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json は開かれない

  Scenario: rapid-crosscheck リランで作られた run を再度リラン元にできる(SPEC-009-01)
    Given RAPID_CROSSCHECK_MODE=background で run_id=20260830T130000-JOB001-a1b2c3d4 は `background-rerun.sh --role rapid-crosscheck` で作られた run であり、facade/20260830T130000-JOB001-a1b2c3d4/execution-spec.json は存在しない
    And rapid_crosscheck_requests に run_id=20260830T130000-JOB001-a1b2c3d4 status=FAILED があり、parallel_runs の同 run_id の parent_run_id が 20260830T113000-JOB001-3f9a1c2e である
    When ジョブスケジューラが `background-rerun.sh --source-run-id 20260830T130000-JOB001-a1b2c3d4 --role rapid-crosscheck` を起動する
    Then 事前検証を通過し UC「速報比較依頼だけを新規作成する」へ進む(新 run の parent_run_id は 20260830T130000-JOB001-a1b2c3d4 になる)
    And stderr に `execution-spec not found` は出ない

  Scenario: RAPID_CROSSCHECK_MODE=off で aborted.txt がある元 run は ABORTED として通過する(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=off で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の blue の mode が background、facade/20260830T113000-JOB001-3f9a1c2e/blue/ に started-at.txt と aborted.txt(abort-blue.sh が書いた中止日時 1 行)があり exitcode.txt は無い
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role blue` を起動する
    Then 元状態 ABORTED として事前検証を通過し、管理 DB への接続は行われない
    And 実行ログに `INFO precheck passed source_run_id=20260830T113000-JOB001-3f9a1c2e role=blue mode=background status=ABORTED` が残る

  Scenario: RAPID_CROSSCHECK_MODE=off でも exitcode.txt から元状態を導出して通過する
    Given RAPID_CROSSCHECK_MODE=off で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の green の mode が background、facade/20260830T113000-JOB001-3f9a1c2e/green/started-at.txt が存在し exitcode.txt の中身が 6 である
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 元状態 FAILED として事前検証を通過する

  Scenario: foreground の blue は拒否する(SPEC-009-03 / SPEC-009-04)
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の blue の mode が foreground で、blue/ に started-at.txt と exitcode.txt(中身 0)がある
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role blue` を起動する
    Then 終了コード 3 で stderr に `error: source run is not rerunnable run_id=20260830T113000-JOB001-3f9a1c2e role=blue mode=foreground status=SUCCEEDED` と `hint: rerun the scheduler job instead (foreground slot / final crosscheck are not handled by background-rerun.sh)` が出る
    And 新しい run_id は発行されない

  Scenario: RUNNING の green は中止を促して拒否する(SPEC-009-03)
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の green の mode が background で、green/ に started-at.txt だけがあり exitcode.txt も aborted.txt も無い
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 終了コード 3 で stderr に `error: source run is not rerunnable run_id=20260830T113000-JOB001-3f9a1c2e role=green status=RUNNING` と `hint: abort the run with abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e before rerun` が出る

  Scenario: enum 外の role(final-crosscheck)は引数エラー
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role final-crosscheck` を起動する
    Then 終了コード 2 で stderr に `error: invalid value option=--role value=final-crosscheck` が出る(確報はジョブスケジューラの正規ジョブで再実行する)

  Scenario: 列挙外の role 文字列は引数エラー
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role foo` を起動する
    Then 終了コード 2 で stderr に `error: invalid value option=--role value=foo` が出る

  Scenario: 元の実行が見つからない(blue / green は execution-spec.json で特定する)
    Given facade/20260830T000000-JOB999-00000000/execution-spec.json が存在しない
    When `background-rerun.sh --source-run-id 20260830T000000-JOB999-00000000 --role green` を起動する
    Then 終了コード 3 で stderr に `error: execution-spec not found run_id=20260830T000000-JOB999-00000000 path: /var/relay-gate/facade/20260830T000000-JOB999-00000000/execution-spec.json` が出る

  Scenario: 元の速報比較依頼が見つからない(rapid-crosscheck は依頼レコードで特定する)
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T000000-JOB999-00000000 の行が無い
    When `background-rerun.sh --source-run-id 20260830T000000-JOB999-00000000 --role rapid-crosscheck` を起動する
    Then 終了コード 3 で stderr に `error: source request not found run_id=20260830T000000-JOB999-00000000 role=rapid-crosscheck` と `hint: rapid crosscheck request is created only when both slots succeeded` が出る
    And facade/20260830T000000-JOB999-00000000/execution-spec.json は開かれない

  Scenario: started-at.txt が無い元 run は未起動として拒否する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の green の mode が background、facade/20260830T113000-JOB001-3f9a1c2e/green/started-at.txt が存在しない
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 終了コード 3 で stderr に `error: source run is not rerunnable run_id=20260830T113000-JOB001-3f9a1c2e role=green mode=background status=-` と `hint: source run has not started; rerun the scheduler job instead` が出る

  Scenario: 結果不明の green は中止を促して拒否する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の green の mode が background で、green/ に exitcode.txt(中身 6)と outcome.txt(result-unknown)があり aborted.txt は無い
    When background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green を起動する
    Then 終了コード 3 で stderr に `error: source run is not rerunnable run_id=20260830T113000-JOB001-3f9a1c2e role=green status=RUNNING` と abort-green.sh を案内する hint が出る
    And abort-green.sh で止まったことを確かめて aborted.txt が残ると、リランできる

  Scenario: RUNNING の速報比較依頼は拒否する
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=RUNNING がある
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を起動する
    Then 終了コード 3 で stderr に `error: source request is not rerunnable run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck status=RUNNING` と `hint: abort the request with abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e before rerun` が出る

  Scenario: RAPID_CROSSCHECK_MODE=off の rapid-crosscheck は管理 DB 無しとして拒否する
    Given RAPID_CROSSCHECK_MODE=off である
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を起動する
    Then 終了コード 3 で stderr に `error: management db is not configured (RAPID_CROSSCHECK_MODE=off) run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck` が出て、管理 DB への接続は行われない
