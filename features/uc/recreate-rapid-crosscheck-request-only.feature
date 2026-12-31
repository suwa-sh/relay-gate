# source: docs/specs/latest/実行復旧業務/background 側リランフロー/速報比較依頼だけを新規作成する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 速報比較依頼だけを新規作成する

  Scenario: ABORTED の速報比較依頼を新しい依頼として再作成する(SPEC-009-03)
    Given RAPID_CROSSCHECK_MODE=background で RELAY_GATE_NOW=2026-08-30T13:00:00Z であり、run_id=20260830T113000-JOB001-3f9a1c2e(R1)の rapid_crosscheck_requests が status=ABORTED job_id=JOB001 parameters=["2026-08-30"] blue_exit_code=0 green_exit_code=0、parallel_runs.job_id=JOB001 である
    When ジョブスケジューラが `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を起動する
    Then 終了コード 0 で stdout の最終 2 行が `run_id={新 run_id}` と `parent_run_id=20260830T113000-JOB001-3f9a1c2e` であり、{新 run_id}(R2)は正規表現 `^20260830T130000-JOB001-[0-9a-f]{8}$` に一致し、それより前に `request_status=REQUESTED` がある
    And rapid_crosscheck_requests に run_id={新 run_id} job_id=JOB001 parameters=["2026-08-30"] blue_exit_code=0 green_exit_code=0 status=REQUESTED worker_id=NULL lease_until=NULL requested_at=2026-08-30T13:00:00 がある
    And rapid_runs に run_id={新 run_id} blue_status=SUCCEEDED green_status=SUCCEEDED completion_status=REQUEST_CREATED がある
    And parallel_runs に run_id={新 run_id} parent_run_id=20260830T113000-JOB001-3f9a1c2e status=RUNNING がある
    And blue / green の runner は起動されず、background-rerun.sh の終了直後には facade/{新 run_id}/ ディレクトリが存在しない

  Scenario: 作成した依頼を worker が claim できる
    Given 上記で run_id={新 run_id}(R2)の依頼が REQUESTED で作成された
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を実行する
    Then 同依頼が worker-01 により CLAIMED → RUNNING と遷移し、worker が依頼の run_id / job_id / parameters / blue_exit_code / green_exit_code で起動コマンドを置換して比較ツールを起動する

  Scenario: 再作成した依頼が終端すると parallel_runs は COMPLETED になる
    Given 上記で作成された run_id={新 run_id}(R2)の依頼を worker-01 が claim して比較を実行した
    When 比較ツールが終了し worker が依頼を SUCCEEDED(または FAILED)にする
    Then parallel_runs の run_id={新 run_id} の status が RUNNING から COMPLETED になり completed_at が設定される(遷移 UC「比較ツールでジョブ単位比較を実行して結果を登録する」。parent_run_id 非 null かつ slot_executions 0 件の run が対象)
    And `run-lineage.sh --run-id {新 run_id}` の run_status 列が COMPLETED で出る

  Scenario: 元 run の依頼は変更されない
    Given R1 の rapid_crosscheck_requests が status=FAILED exit_code=6 である
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を起動する
    Then R1 の rapid_crosscheck_requests は status=FAILED exit_code=6 のままで、新 run_id の依頼が別に 1 件増えている

  Scenario: 再作成した run をさらに再作成して系譜を伸ばす(SPEC-009-01)
    Given RAPID_CROSSCHECK_MODE=background で {R2}(上記シナリオで再作成された新 run_id。`^20260830T130000-JOB001-[0-9a-f]{8}$` に一致)は R1 から `--role rapid-crosscheck` で再作成された run であり、facade/{R2}/execution-spec.json は存在しない
    And R2 の rapid_crosscheck_requests が status=FAILED job_id=JOB001 parameters=["2026-08-30"] blue_exit_code=0 green_exit_code=0、parallel_runs.parent_run_id=20260830T113000-JOB001-3f9a1c2e である
    And RELAY_GATE_NOW=2026-08-30T13:30:00Z である
    When ジョブスケジューラが `background-rerun.sh --source-run-id {R2} --role rapid-crosscheck` を起動する
    Then 終了コード 0 で stdout の最終行が `parent_run_id={R2}` であり、最終 2 行目の `run_id={R3}` は `^20260830T133000-JOB001-[0-9a-f]{8}$` に一致する
    And 新 run_id(R3)の parallel_runs.parent_run_id が {R2}、rapid_crosscheck_requests の job_id / parameters / blue_exit_code / green_exit_code が R2(= R1)と同じ値、execution_spec_uri が R2(= R1)と同じ値である
    And `run-lineage.sh --run-id {R3}` の depth が R3=2、R2=1、R1=0 で出る

  Scenario: 依頼 INSERT の失敗でトランザクションを戻す
    Given 管理 DB が rapid_crosscheck_requests への INSERT を拒否する
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を起動する
    Then 終了コード 6 で stderr に `error: management db insert failed table=rapid_crosscheck_requests run_id=...` が出る
    And parallel_runs / rapid_runs にも新 run_id の行は残らない
