# source: docs/specs/latest/実行復旧業務/実行中止フロー/現在状態を確認して停止確認に応答する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 現在状態を確認して停止確認に応答する - 実行監視・復旧ティア

  Scenario: abort-green.sh が現在状態を固定順で出しプロンプトを stderr に出す
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の job_id が JOB001、slots.green.mode が background で、green/started-at.txt の中身が 2026-08-30T11:30:05Z、exitcode.txt と aborted.txt は無い
    And RAPID_CROSSCHECK_MODE=background で slot_executions(run_id, green).pid=12345 である
    When TTY から `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行し stdin に `no` を入力する
    Then stdout の 1〜8 行目のキーが run_id, job_id, role, mode, status, pid, started_at, artifact_dir の順で、5 行目が `status=RUNNING`、6 行目が `pid=12345`、7 行目が `started_at=2026-08-30T11:30:05`(started-at.txt の UTC 値をローカルへ変換。TZ=UTC 前提)、9 行目が `status=RUNNING` である
    And stderr に `対象ジョブを停止しますか？ [yes/no]: ` と `info: aborted by operator; status not changed` が出て終了コード 3 である

  Scenario: abort-blue.sh は RAPID_CROSSCHECK_MODE=off でも成果物ファイルから現在状態を出す
    Given RAPID_CROSSCHECK_MODE=off で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.blue.mode が background、blue/started-at.txt があり exitcode.txt と aborted.txt は無い
    When TTY から `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行し stdin に `no` を入力する
    Then stdout の 4〜6 行目が `mode=background` / `status=RUNNING` / `pid=-` で、管理 DB への接続は行われない

  Scenario: abort-green.sh は exitcode.txt がある slot を終端済みとして表示する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.mode が background で、green/ に started-at.txt と exitcode.txt(中身 0)がある
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then stdout の 5 行目が `status=SUCCEEDED` で、後半 UC が中止不可として終了コード 3 で終了する

  Scenario: abort-green.sh は slots.green 節が無い run を mode=off として表示する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に slots.green 節が無い(GREEN_MODE=off で起動された run)
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then stdout の 4〜5 行目が `mode=off` / `status=-` で、後半 UC が中止不可として終了コード 3 で終了する

  Scenario: abort-final-crosscheck.sh が依頼の現在状態を出す
    Given final_crosscheck_requests に final_crosscheck_id=20260830T020000-final-1a2b3c4d status=RUNNING worker_id=worker-db-01 lease_until=2026-08-30T02:15:00 started_at=2026-08-30T02:05:00 がある(日時はローカル時刻。TZ=UTC 前提)
    When `abort-final-crosscheck.sh --run-id 20260830T020000-final-1a2b3c4d --yes` を実行する
    Then stdout の 1〜7 行目が run_id=20260830T020000-final-1a2b3c4d / job_id=- / role=final-crosscheck / status=RUNNING / worker_id=worker-db-01 / lease_until=2026-08-30T02:15:00 / started_at=2026-08-30T02:05:00 である

  Scenario: abort-final-crosscheck.sh は RAPID_CROSSCHECK_MODE=off でも final-crosscheck.env があれば動く
    Given RAPID_CROSSCHECK_MODE=off で final-crosscheck.env に FINAL_DB_CONN_REF が設定され、final_crosscheck_requests に final_crosscheck_id=20260830T020000-final-1a2b3c4d status=RUNNING がある
    When `abort-final-crosscheck.sh --run-id 20260830T020000-final-1a2b3c4d --yes` を実行する
    Then 終了コード 0 で stdout の 1 行目が `run_id=20260830T020000-final-1a2b3c4d`、stderr に `management db is not configured` は出ない

  Scenario: abort-final-crosscheck.sh は final-crosscheck.env が無ければ終了コード 3
    Given RAPID_CROSSCHECK_MODE=background で final-crosscheck.env が存在しない
    When `abort-final-crosscheck.sh --run-id 20260830T020000-final-1a2b3c4d --yes` を実行する
    Then 終了コード 3 で stderr の 1 行目が `error: management db is not configured run_id=20260830T020000-final-1a2b3c4d` で、管理 DB への接続は行われない

  Scenario: abort-final-crosscheck.sh は FINAL_DB_CONN_REF の値が空なら終了コード 3
    Given RAPID_CROSSCHECK_MODE=background で final-crosscheck.env に `FINAL_DB_CONN_REF=` の行だけがある
    When `abort-final-crosscheck.sh --run-id 20260830T020000-final-1a2b3c4d --yes` を実行する
    Then 終了コード 3 で stderr の 1 行目が `error: management db is not configured run_id=20260830T020000-final-1a2b3c4d` で、管理 DB への接続は行われない

  Scenario: abort-final-crosscheck.sh は FINAL_DB_CONN_REF が 2 行あれば管理 DB なしではなく終了コード 2
    Given final-crosscheck.env の 1 行目が FINAL_DB_CONN_REF=relay_gate_final、2 行目が FINAL_DB_CONN_REF=relay_gate_final2 である
    When `abort-final-crosscheck.sh --run-id 20260830T020000-final-1a2b3c4d --yes` を実行する
    Then 終了コード 2 で stderr の error 行は `error: duplicate key key=FINAL_DB_CONN_REF lines=1,2 path: <final-crosscheck.env のパス>` の 1 行だけで、`error: management db is not configured` は出ず、管理 DB への接続は行われない(契約 config_input_rules.env_files)

  Scenario: abort-rapid-crosscheck.sh は RAPID_CROSSCHECK_MODE=off では終了コード 3
    Given RAPID_CROSSCHECK_MODE=off である
    When `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 3 で stderr の 1 行目が `error: management db is not configured (RAPID_CROSSCHECK_MODE=off) run_id=20260830T113000-JOB001-3f9a1c2e` で、管理 DB への接続は行われない

  Scenario: YES(大文字)は否定として扱う
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.blue.mode が background で blue/ に started-at.txt だけがある
    When TTY から `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行し stdin に `YES` を入力する
    Then 終了コード 3 で blue/aborted.txt は作成されない

  Scenario: --run-id 欠落は終了コード 2
    When `abort-green.sh` を引数なしで実行する
    Then 終了コード 2 で stderr に `error: option required option=--run-id` が出る

  Scenario: 非 TTY で --yes なしは現在状態を出さずに終了コード 2
    When stdin をパイプにして `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コード 2 で stdout は 0 行、stderr に `error: interactive confirmation required (use --yes for non-interactive)` が出る
