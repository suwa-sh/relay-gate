# source: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/確報比較依頼を claim する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 確報比較依頼を claim する

  Scenario: REQUESTED の依頼を claim する(SPEC-006-02)
    Given final_crosscheck_requests に final_crosscheck_id=20260830T210000-final-7b2c9e1f status=REQUESTED requested_at=2026-08-30T21:00:00 の行がある
    And final-crosscheck.env に FINAL_LEASE_MINUTES=10 がある
    And final-crosscheck.env の FINAL_COMPARE_COMMAND が、起動後に停止シグナルを受けるまで待機するスタブを指す(claim 後の比較実行を止めて CLAIMED → RUNNING の途中状態を観測可能にする)
    And RELAY_GATE_NOW=2026-08-30T21:00:30Z である
    When final-crosscheck-worker.sh --once --worker-id final-worker-01 を実行する
    Then 実行ログに "INFO claimed final_crosscheck_id=20260830T210000-final-7b2c9e1f worker_id=final-worker-01 lease_until=2026-08-30T21:10:30" が残る
    And スタブが待機している間、該当行は worker_id=final-worker-01 lease_until=2026-08-30T21:10:30 で、status は CLAIMED または RUNNING である(`--once` は claim 後に同一プロセスで次 UC の比較実行まで進むため、プロセス終了時点の status=CLAIMED は観測できない)
    And スタブに停止シグナルを送ると worker は依頼を終端(FAILED)まで保存して終了コード 0 で終了する

  Scenario: lease 失効かつ未開始の依頼を再取得できる(SPEC-007-01)
    Given final_crosscheck_requests に status=CLAIMED worker_id=final-worker-01 lease_until=2026-08-30T21:10:30 started_at=NULL の行がある
    And FINAL_COMPARE_COMMAND が停止シグナルを受けるまで待機するスタブを指す
    And RELAY_GATE_NOW=2026-08-30T21:11:00Z である
    When final-crosscheck-worker.sh --once --worker-id final-worker-02 を実行する
    Then 該当行はいったん REQUESTED に戻された後、スタブが待機している間は worker_id=final-worker-02 lease_until=2026-08-30T21:21:00 で status は CLAIMED または RUNNING である
    And 実行ログに "WARN lease expired requests reset count=1" が残る

  Scenario: 2 つの worker が同時に poll しても 1 件は 1 worker だけが claim する
    Given final_crosscheck_requests に status=REQUESTED の行が 1 件だけある
    When final-crosscheck-worker.sh --once --worker-id final-worker-01 と --worker-id final-worker-02 を同時に実行する
    Then 該当行の worker_id は final-worker-01 または final-worker-02 のどちらか 1 つである
    And もう一方の worker の実行ログには "INFO no request to claim" が残り、両方とも終了コード 0 で終了する

  Scenario: 比較開始済み(started_at あり)の依頼は lease が失効しても戻さない
    Given final_crosscheck_requests に status=RUNNING worker_id=final-worker-01 lease_until=2026-08-30T21:10:30 started_at=2026-08-30T21:01:00 の行がある
    And RELAY_GATE_NOW=2026-08-30T21:30:00Z である
    When final-crosscheck-worker.sh --once --worker-id final-worker-02 を実行する
    Then 該当行は status=RUNNING worker_id=final-worker-01 のままである
    And final-worker-02 は終了コード 0 で "INFO no request to claim" を実行ログに残す

  Scenario: 管理 DB に接続できない
    Given FINAL_DB_CONN_REF が解決できない接続先を指す
    When final-crosscheck-worker.sh --once を実行する
    Then 終了コード 6 で stderr に "error: management db connection failed worker_id=" で始まる行が出る
