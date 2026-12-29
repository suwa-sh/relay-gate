# source: docs/specs/latest/実行復旧業務/実行中止フロー/現在状態を確認して停止確認に応答する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 現在状態を確認して停止確認に応答する

  Scenario: 現在状態を表示して yes と答える(SPEC-010-03)
    Given RAPID_CROSSCHECK_MODE=background で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の job_id が JOB001、slots.green.mode が background である
    And facade/20260830T113000-JOB001-3f9a1c2e/green/started-at.txt の中身が 2026-08-30T11:30:05Z で、exitcode.txt と aborted.txt は無い
    And slot_executions に run_id=20260830T113000-JOB001-3f9a1c2e slot=green pid=12345 がある
    When 運用者が TTY から `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行し、プロンプトに `yes` と入力する
    Then stdout の先頭 8 行が run_id=20260830T113000-JOB001-3f9a1c2e / job_id=JOB001 / role=green / mode=background / status=RUNNING / pid=12345 / started_at=2026-08-30T11:30:05 / artifact_dir: /var/relay-gate/facade/20260830T113000-JOB001-3f9a1c2e/green である
    And stderr に `対象ジョブを停止しますか？ [yes/no]: ` が出る
    And UC「実行を ABORTED へ遷移させる」の処理へ進む
    And 実行ログ abort-green.sh.log に `operator=ops01 answer=yes run_id=20260830T113000-JOB001-3f9a1c2e role=green` を含む INFO 行が残る

  Scenario: RAPID_CROSSCHECK_MODE=off でも成果物ファイルから現在状態を表示する(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=off で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の job_id が JOB001、slots.blue.mode が background である
    And facade/20260830T113000-JOB001-3f9a1c2e/blue/started-at.txt の中身が 2026-08-30T11:30:05Z で、exitcode.txt と aborted.txt は無い
    When 運用者が TTY から `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then stdout の先頭 8 行が run_id=20260830T113000-JOB001-3f9a1c2e / job_id=JOB001 / role=blue / mode=background / status=RUNNING / pid=- / started_at=2026-08-30T11:30:05 / artifact_dir: /var/relay-gate/facade/20260830T113000-JOB001-3f9a1c2e/blue で、管理 DB への接続は行われない
    And stderr に `対象ジョブを停止しますか？ [yes/no]: ` が出る

  Scenario: 速報比較依頼の現在状態を表示して --yes で確認を省略する
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e job_id=JOB001 status=RUNNING worker_id=worker-01 lease_until=2026-08-30T12:10:00 started_at=2026-08-30T11:46:00 がある(日時はローカル時刻。TZ=UTC 前提)
    When ジョブスケジューラから非 TTY で `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then stdout の先頭 7 行が run_id=20260830T113000-JOB001-3f9a1c2e / job_id=JOB001 / role=rapid-crosscheck / status=RUNNING / worker_id=worker-01 / lease_until=2026-08-30T12:10:00 / started_at=2026-08-30T11:46:00 である
    And stderr にプロンプトは出ない
    And 実行ログに `answer=yes(--yes)` が残る

  Scenario: CLAIMED の速報比較依頼でも現在状態を表示して停止確認へ進む
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e job_id=JOB001 status=CLAIMED worker_id=worker-01 lease_until=2026-08-30T12:10:00 started_at=NULL がある
    When 運用者が TTY から `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then stdout の先頭 7 行が run_id=20260830T113000-JOB001-3f9a1c2e / job_id=JOB001 / role=rapid-crosscheck / status=CLAIMED / worker_id=worker-01 / lease_until=2026-08-30T12:10:00 / started_at=- である
    And stderr に `対象ジョブのプロセスは強制終了してありますか？ [yes/no]: ` が出る(REQUESTED / CLAIMED / RUNNING のいずれでも省略しない)

  Scenario: no と答えると状態は変わらない(SPEC-010-03)
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.mode が background で、facade/20260830T113000-JOB001-3f9a1c2e/green/ に started-at.txt(2026-08-30T11:30:05Z)だけがある
    When 運用者が TTY から `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行し、プロンプトに `no` と入力する
    Then 終了コード 3 で stdout の最終行が `status=RUNNING`、stderr に `info: aborted by operator; status not changed` が出る
    And facade/20260830T113000-JOB001-3f9a1c2e/green/aborted.txt は作成されず、slot_executions の status も RUNNING のままである

  Scenario: aborted.txt がある slot は ABORTED と表示する(SPEC-010-01)
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.mode が background で、facade/20260830T113000-JOB001-3f9a1c2e/green/ に started-at.txt と aborted.txt(中身 2026-08-30T12:40:00Z)があり exitcode.txt は無い
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then stdout の 5 行目が `status=ABORTED` であり、UC「実行を ABORTED へ遷移させる」が中止不可(既に中止済み)として終了コード 3 で終了する

  Scenario: 非 TTY で --yes なし
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.mode が background で green/ に started-at.txt だけがある
    When stdin を /dev/null にして `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コード 2 で stderr に `error: interactive confirmation required (use --yes for non-interactive)` が出る
    And 状態は変更されない

  Scenario: 対象 run_id が存在しない
    Given facade/20260830T000000-JOB999-00000000/execution-spec.json が存在しない
    When `abort-blue.sh --run-id 20260830T000000-JOB999-00000000` を実行する
    Then 終了コード 3 で stderr に `error: run not found run_id=20260830T000000-JOB999-00000000 role=blue` が出る

  Scenario: off では速報比較依頼を中止できない
    Given RAPID_CROSSCHECK_MODE=off である
    When `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 3 で stderr に `error: management db is not configured (RAPID_CROSSCHECK_MODE=off) run_id=20260830T113000-JOB001-3f9a1c2e` が出て、管理 DB への接続は行われない

  Scenario: 確報の中止は速報モードに依存しない
    Given RAPID_CROSSCHECK_MODE=off で final-crosscheck.env に FINAL_DB_CONN_REF が設定され、final_crosscheck_requests に final_crosscheck_id=20260830T020000-final-1a2b3c4d status=RUNNING がある
    When `abort-final-crosscheck.sh --run-id 20260830T020000-final-1a2b3c4d --yes` を実行する
    Then 終了コード 0 で stdout の先頭 4 行が run_id=20260830T020000-final-1a2b3c4d / job_id=- / role=final-crosscheck / status=RUNNING であり、stderr に `management db is not configured` は出ない
