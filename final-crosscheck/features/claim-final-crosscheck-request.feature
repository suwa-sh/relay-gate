# source: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/確報比較依頼を claim する/tier-final-crosscheck.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 確報比較依頼を claim する - 確報クロスチェックティア

  Scenario: 比較ツール起動コマンドが無いと起動時に止まる
    Given final-crosscheck.env に FINAL_DB_CONN_REF=relaygate-db の行だけがある
    When `final-crosscheck-worker.sh --once` を実行する
    Then 終了コード 2 で stderr は `error: option required option=FINAL_COMPARE_COMMAND path: $RELAY_GATE_CONFIG_DIR/final-crosscheck.env` の 1 行だけで、管理 DB へは接続しない

  Scenario: lease 期間が正の整数でないと起動時に止まり、runner だけが使うキーは検査しない
    Given final-crosscheck.env に FINAL_DB_CONN_REF=relaygate-db、FINAL_COMPARE_COMMAND=/opt/compare/stub-ok.sh、FINAL_POLL_LIMIT_SEC=abc、FINAL_LEASE_MINUTES=0 の行がある
    When `final-crosscheck-worker.sh --once` を実行する
    Then 終了コード 2 で stderr は `error: invalid value key=FINAL_LEASE_MINUTES value=0 path: $RELAY_GATE_CONFIG_DIR/final-crosscheck.env` と `hint: use a positive integer` の 2 行だけで、FINAL_POLL_LIMIT_SEC を含む行は出ず、管理 DB へは接続しない

  Scenario: --once で 1 件 claim して終了コード 0
    Given final_crosscheck_requests に status=REQUESTED の行が 2 件(requested_at=2026-08-30T21:00:00 と 21:05:00)ある
    And final-crosscheck.env の FINAL_COMPARE_COMMAND が、起動後に停止シグナルを受けるまで待機するスタブを指す(claim 後の比較実行を止めて途中状態を観測する。--once は claim 後に同一プロセスで比較実行まで進むため、プロセス終了時点の status=CLAIMED は観測できない)
    And RELAY_GATE_NOW=2026-08-30T21:00:30Z である
    When `final-crosscheck-worker.sh --once --worker-id final-worker-01` を実行する
    Then スタブが待機している間、requested_at=2026-08-30T21:00:00 の行だけが worker_id=final-worker-01 lease_until=2026-08-30T21:10:30 で status は CLAIMED または RUNNING になり、21:05:00 の行は status=REQUESTED のままである
    And スタブに停止シグナルを送ると終了コード 0 で終了し、stdout は 0 行である

  Scenario: 依頼が無くても終了コード 0
    Given final_crosscheck_requests に REQUESTED の行が無い
    When `final-crosscheck-worker.sh --once --verbose` を実行する
    Then 終了コード 0 で stderr に "info: no request to claim worker_id=" で始まる行が出る

  Scenario: lease 失効の回収
    Given status=CLAIMED lease_until=2026-08-30T21:10:30 started_at=NULL の行がある
    And FINAL_COMPARE_COMMAND が停止シグナルを受けるまで待機するスタブを指す
    And RELAY_GATE_NOW=2026-08-30T21:11:00Z である
    When `final-crosscheck-worker.sh --once --worker-id final-worker-02` を実行する
    Then スタブが待機している間、該当行は worker_id=final-worker-02 lease_until=2026-08-30T21:21:00 で status は CLAIMED または RUNNING である
    And 実行ログに "WARN lease expired requests reset count=1" が残る

  Scenario: --worker-id の文字種が不正
    When `final-crosscheck-worker.sh --once --worker-id "worker 01"` を実行する
    Then 終了コード 2 で stderr に "error: invalid worker_id value=worker 01" が出る
