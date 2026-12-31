# source: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報比較依頼を claim する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 速報比較依頼を claim する

  Scenario: REQUESTED の依頼を claim する(SPEC-005-03)
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, status=REQUESTED, requested_at=2026-08-30T11:45:10 の行がある
    And テスト専用環境変数 RELAY_GATE_NOW=2026-08-30T11:45:40Z が設定されている(worker はこれをローカル時刻へ変換して now として使う。TZ=UTC 前提)
    When ジョブスケジューラが `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then 依頼の status は `CLAIMED`、worker_id は `worker-01`、lease_until は `2026-08-30T11:55:40` である
    And 実行ログに `INFO claimed run_id=20260830T113000-JOB001-3f9a1c2e worker_id=worker-01 lease_until=2026-08-30T11:55:40` が残る
    And final_crosscheck_requests は変更されない

  Scenario: 設定された lease 期間と poll 間隔で claim と poll が行われる(SPEC-005-06)
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=background が定義されている
    And 速報クロスチェック設定 $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env に `RAPID_DB_CONN_REF=relaygate-db`、`RAPID_COMPARE_COMMAND=/opt/compare/stub-ok.sh {job_id}`(終了コード 0 を返すスタブ)、`RAPID_LEASE_SEC=300`、`RAPID_POLL_INTERVAL_SEC=10` の行があり、認証情報の値は含まれない
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, status=REQUESTED の行がある
    And RELAY_GATE_NOW=2026-08-30T11:45:40Z が設定されている(TZ=UTC 前提)
    When `rapid-crosscheck-worker.sh --worker-id worker-01` を常駐起動する
    Then worker は参照名 `relaygate-db` から解決した接続情報で管理 DB に接続し、依頼の status は `CLAIMED`、lease_until は `2026-08-30T11:50:40`(now + 300 秒)である
    And 依頼が無くなった後の poll 間隔は 10 秒である(既定の 30 秒ではない)

  Scenario: 速報クロスチェック設定の所有者は基盤適用設計者である(SPEC-005-06)
    Given 契約 config_files[rapid-crosscheck.env] の owner が `基盤適用設計者(設定所有区分: 速報クロスチェック設定。RDRA 情報「速報クロスチェック設定」)` で、バリエーション「設定所有区分」の値に `速報クロスチェック設定` がある
    When 速報クロスチェック設定(rapid-crosscheck.env)の所有者を確認する
    Then 管理 DB 接続参照名・lease 期間・worker の poll 間隔の正本は速報クロスチェック設定であり、所有者は基盤適用設計者である
    And worker はこれらの値を読むだけで、他の設定ファイル(feature-flag.env / hang-detector.env)から lease 期間・poll 間隔を読まない

  Scenario: lease 失効かつ未開始の依頼を再取得する(SPEC-007-01)
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e, status=CLAIMED, worker_id=worker-01, lease_until=2026-08-30T11:55:40, started_at=NULL の行がある
    And RELAY_GATE_NOW=2026-08-30T11:56:00Z が設定されている(TZ=UTC 前提)
    When `rapid-crosscheck-worker.sh --once --worker-id worker-02` を起動する
    Then 依頼はいったん REQUESTED に戻された後 `CLAIMED` になり、worker_id は `worker-02`、lease_until は `2026-08-30T12:06:00` である

  Scenario: 2 worker が同時に poll しても claim は 1 つ
    Given rapid_crosscheck_requests に status=REQUESTED の行が 1 件だけある
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` と `rapid-crosscheck-worker.sh --once --worker-id worker-02` を同時に起動する
    Then 依頼の worker_id は worker-01 か worker-02 のどちらか一方で、両 worker の終了コードは 0 である

  Scenario: lease 有効中の依頼は他 worker が取得できない
    Given rapid_crosscheck_requests に status=CLAIMED, worker_id=worker-01, lease_until=2026-08-30T11:55:40, started_at=NULL の行がある
    And RELAY_GATE_NOW=2026-08-30T11:50:00Z が設定されている(TZ=UTC 前提)
    When `rapid-crosscheck-worker.sh --once --worker-id worker-02` を起動する
    Then 依頼の status は `CLAIMED`、worker_id は `worker-01` のままで、worker-02 は終了コード 0 で終了する

  Scenario: 管理 DB に接続できない
    Given RAPID_CROSSCHECK_MODE=background で rapid-crosscheck.env の RAPID_DB_CONN_REF=relaygate-db が指す管理 DB が停止している
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then 終了コードは 6 で stderr に `error: management db connection failed worker_id=worker-01 conn_ref=relaygate-db` が出る

  Scenario: RAPID_CROSSCHECK_MODE=off では管理 DB に接続しない
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off が定義されている
    And rapid-crosscheck.env が存在しない
    When `rapid-crosscheck-worker.sh --once --worker-id worker-01` を起動する
    Then 終了コードは 3 で stderr に `error: management db is not configured mode=off` が出る
    And 管理 DB への接続は行われず、rapid_crosscheck_requests は変更されない
