# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報比較依頼を claim する/tier-rapid-crosscheck.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 速報比較依頼を claim する - 速報クロスチェックティア

  Scenario: --once で REQUESTED を 1 件 claim する
    Given rapid_crosscheck_requests に status=REQUESTED の行が run_id=20260830T113000-JOB001-3f9a1c2e(requested_at=2026-08-30T11:45:10)と run_id=20260830T113500-JOB002-1a2b3c4d(requested_at=2026-08-30T11:50:10)の 2 件ある
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を実行する
    Then 終了コード 0 で stdout に `run_id=20260830T113000-JOB001-3f9a1c2e` と `worker_id=worker-01` が出て、JOB002 の依頼は REQUESTED のままである

  Scenario: 依頼が無いときは 0 で終了する
    Given rapid_crosscheck_requests に status=REQUESTED の行が無い
    When `rapid-crosscheck-worker.sh --once` を実行する
    Then 終了コード 0 で stdout は 0 行である

  Scenario: lease 失効かつ未開始を REQUESTED に戻してから claim する
    Given rapid_crosscheck_requests に status=CLAIMED, worker_id=worker-01, lease_until=2026-08-30T11:55:40, started_at=NULL の行があり、RELAY_GATE_NOW=2026-08-30T11:56:00Z が設定されている(TZ=UTC 前提)
    When `rapid-crosscheck-worker.sh --once --worker-id worker-02` を実行する
    Then 終了コード 0 で依頼の worker_id は worker-02、lease_until は 2026-08-30T12:06:00 である

  Scenario: rapid-crosscheck.env の lease 期間と poll 間隔を使う(SPEC-005-06)
    Given $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env に RAPID_DB_CONN_REF=relaygate-db, RAPID_COMPARE_COMMAND=/opt/compare/stub-ok.sh {job_id}, RAPID_LEASE_SEC=300, RAPID_POLL_INTERVAL_SEC=10 があり、rapid_crosscheck_requests に status=REQUESTED の行が 1 件あり、RELAY_GATE_NOW=2026-08-30T11:45:40Z が設定されている(TZ=UTC 前提)
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を実行する
    Then 参照名 relaygate-db で管理 DB に接続し、終了コード 0 で依頼の lease_until は 2026-08-30T11:50:40(now + 300 秒)である
    And 常駐起動時の claim 0 件後の sleep は 10 秒である

  Scenario: RUNNING(started_at 設定済み)は lease 失効しても解放しない
    Given rapid_crosscheck_requests に status=RUNNING, worker_id=worker-01, lease_until=2026-08-30T11:55:40, started_at=2026-08-30T11:46:00 の行があり、RELAY_GATE_NOW=2026-08-30T12:30:00Z が設定されている(TZ=UTC 前提)
    When `rapid-crosscheck-worker.sh --once --worker-id worker-02` を実行する
    Then 依頼は RUNNING, worker_id=worker-01 のままで、終了コードは 0 である

  Scenario: worker_id の形式が不正
    When `rapid-crosscheck-worker.sh --once --worker-id "w 1"` を実行する
    Then 終了コード 2 で stderr に `error: invalid worker_id value=w 1` が出る

  Scenario: rapid-crosscheck.env に RAPID_DB_CONN_REF が無い
    Given feature-flag.env に RAPID_CROSSCHECK_MODE=background があり、$RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env に RAPID_DB_CONN_REF の行が無い
    When `rapid-crosscheck-worker.sh --once` を実行する
    Then 終了コード 2 で stderr に `error: option required option=RAPID_DB_CONN_REF path: $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env` が出て、管理 DB へは接続しない

  Scenario: rapid-crosscheck.env が無い
    Given feature-flag.env に RAPID_CROSSCHECK_MODE=background があり、$RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env が存在しない
    When `rapid-crosscheck-worker.sh --once` を実行する
    Then 終了コード 2 で stderr に `error: config file not found path: $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env` が出て、管理 DB へは接続しない

  Scenario: lease 期間が正の整数でない
    Given feature-flag.env に RAPID_CROSSCHECK_MODE=background があり、$RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env に RAPID_DB_CONN_REF=relaygate-db、RAPID_COMPARE_COMMAND=/opt/compare/rapid.sh {job_id}、RAPID_LEASE_SEC=0 の行がある
    When `rapid-crosscheck-worker.sh --once` を実行する
    Then 終了コード 2 で stderr は `error: invalid value key=RAPID_LEASE_SEC value=0 path: $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env` と `hint: use a positive integer` の 2 行だけで、管理 DB へは接続しない

  Scenario: 任意キーを省き、空白と引用符を含む設定を受理する
    Given feature-flag.env に RAPID_CROSSCHECK_MODE=background があり、$RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env が `  RAPID_DB_CONN_REF = "relaygate-db" ` と `RAPID_COMPARE_COMMAND='/opt/compare/stub-ok.sh {job_id}'` の 2 行だけで(/opt/compare/stub-ok.sh は終了コード 0 を返すスタブ)、rapid_crosscheck_requests に status=REQUESTED の行が 1 件あり、RELAY_GATE_NOW=2026-08-30T11:45:40Z が設定されている(TZ=UTC 前提)
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を実行する
    Then 終了コード 0 で、stderr に `error: config file` / `error: option required` / `error: invalid value` / `error: invalid line` / `error: duplicate key` で始まる行は無い
    And 管理 DB 接続参照名 relaygate-db で接続して依頼を claim し、stdout の lease_until は 2026-08-30T11:55:40(既定の 600 秒)である

  Scenario: RAPID_CROSSCHECK_MODE=off では DB に接続せず 3 で終了する
    Given feature-flag.env に RAPID_CROSSCHECK_MODE=off があり、rapid-crosscheck.env が存在しない
    When `rapid-crosscheck-worker.sh --once` を実行する
    Then 終了コード 3 で stderr に `error: management db is not configured mode=off` が出て、管理 DB へは接続しない
