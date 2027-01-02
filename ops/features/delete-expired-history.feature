# source: docs/specs/latest/ハウスキープ業務/ハウスキープフロー/成果物と管理 DB の履歴を削除する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 成果物と管理 DB の履歴を削除する - 実行監視・復旧ティア

  Background:
    Given RELAY_GATE_NOW=2026-11-28T12:00:00Z で TZ=UTC である
    And RAPID_CROSSCHECK_MODE=background で housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep がある

  Scenario: リランの親子は子孫から parallel_runs を削除する
    Given run_id=20260830T110000-JOB001-3f9a1c2e、その子 20260830T113000-JOB001-5d6e7f80、孫 20260830T114000-JOB001-6e7f8091 がすべて終端し、completed_at の最大が 2026-08-30T11:50:00 である
    When `housekeep.sh --verbose` を実行する
    Then 終了コード 0 で 3 件の parallel_runs 行が無く、stderr に "info: unit deleted root_run_id=20260830T110000-JOB001-3f9a1c2e run_ids=3 latest_completed_at=2026-08-30T11:50:00" が出る
    And housekeep.sh.log に "INFO run deleted root_run_id=20260830T110000-JOB001-3f9a1c2e" を含む行が 3 行ある

  Scenario: run ディレクトリを移してから印を移す
    Given RAPID_CROSSCHECK_MODE=off で final-crosscheck.env が無く(管理 DB を一切使わない設置)、HOUSEKEEP_DB_CONN_REF が無く、facade/20260830T110000-JOB001-3f9a1c2e/(execution-spec.json の rapid_crosscheck_mode が off)が削除対象で、hang-detector-notified/20260830T110000-JOB001-3f9a1c2e.green がある
    And housekeep-pending/ への rename を記録する
    When `housekeep.sh` を実行する
    Then rename の記録は facade/20260830T110000-JOB001-3f9a1c2e → housekeep-pending/20260830T110000-JOB001-3f9a1c2e、hang-detector-notified/20260830T110000-JOB001-3f9a1c2e.green → housekeep-pending/notified-20260830T110000-JOB001-3f9a1c2e.green の順である

  Scenario: 移動先が置き場に既にあれば単位を削除しない
    Given housekeep-pending/20260830T110000-JOB001-3f9a1c2e/ が削除できずに残り、facade/20260830T110000-JOB001-3f9a1c2e/ が削除対象である
    When `housekeep.sh` を実行する
    Then 終了コード 6 で stderr に "error: pending entry delete failed path: $RELAY_GATE_ARTIFACT_ROOT/housekeep-pending/20260830T110000-JOB001-3f9a1c2e" と "error: artifact move failed run_id=20260830T110000-JOB001-3f9a1c2e path: $RELAY_GATE_ARTIFACT_ROOT/facade/20260830T110000-JOB001-3f9a1c2e" が出る
    And facade/20260830T110000-JOB001-3f9a1c2e/ と管理 DB の行は残る

  Scenario: 置き場の残りは名前の昇順に削除し、失敗の error 行もその順に出す
    Given 前回の実行の残りとして housekeep-pending/ の直下に notified-20260830T110000-JOB001-3f9a1c2e.green、20260901T080000-JOB002-0a0b0c0d/、20260830T110000-JOB001-3f9a1c2e/ がこの順に作られている
    And 3 つのエントリの削除がどれも権限不足で失敗する
    When `housekeep.sh` を実行する
    Then 終了コード 6 で stderr の "error: pending entry delete failed" で始まる行は次の 3 行で、この順に出る
      | error: pending entry delete failed path: $RELAY_GATE_ARTIFACT_ROOT/housekeep-pending/20260830T110000-JOB001-3f9a1c2e |
      | error: pending entry delete failed path: $RELAY_GATE_ARTIFACT_ROOT/housekeep-pending/20260901T080000-JOB002-0a0b0c0d |
      | error: pending entry delete failed path: $RELAY_GATE_ARTIFACT_ROOT/housekeep-pending/notified-20260830T110000-JOB001-3f9a1c2e.green |
    And stdout に purged_pending_entries=0 が出る(作られた順やディレクトリの列挙順によらない)

  Scenario: 1 つの単位の失敗は次の単位の削除を止めない
    Given 削除対象の単位 20260830T090000-JOB007-01020304 と 20260830T110000-JOB001-3f9a1c2e があり、前者の管理 DB の削除がエラーになる
    When `housekeep.sh` を実行する
    Then 終了コード 6 で stderr に "error: management db delete failed run_ids=20260830T090000-JOB007-01020304" が出る
    And 20260830T110000-JOB001-3f9a1c2e の成果物と管理 DB の行は無く、stdout に deleted_run_units=1 と kept_units=0 が出る

  Scenario: 孤立した印を削除する
    Given RAPID_CROSSCHECK_MODE=off で final-crosscheck.env が無く(管理 DB を一切使わない設置)、HOUSEKEEP_DB_CONN_REF が無く、hang-detector-notified/20260520T080000-JOB008-0f0e0d0c.blue があり、facade/20260520T080000-JOB008-0f0e0d0c/ が無い
    And hang-detector-notified/README がある
    When `housekeep.sh` を実行する
    Then 終了コード 0 で hang-detector-notified/20260520T080000-JOB008-0f0e0d0c.blue が無く、hang-detector-notified/README は残る
    And stdout に deleted_orphan_marks=1 が出る

  Scenario: off で管理 DB に接続しないときは成果物だけを削除する
    Given RAPID_CROSSCHECK_MODE=off で final-crosscheck.env が無く(管理 DB を一切使わない設置)、HOUSEKEEP_DB_CONN_REF が無く、facade/20260830T110000-JOB001-3f9a1c2e/(execution-spec.json の rapid_crosscheck_mode が off)が削除対象である
    When `housekeep.sh` を実行する
    Then 終了コード 0 で facade/20260830T110000-JOB001-3f9a1c2e/ が無く、管理 DB には接続しない
    And stdout に deleted_run_units=1 と deleted_final_crosscheck_requests=0 が出る

  Scenario: 管理 DB の削除はハウスキープ専用 DB ロールで行う
    Given HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep が housekeep_del の接続を指す
    When `housekeep.sh` が単位 20260830T110000-JOB001-3f9a1c2e を削除する
    Then DELETE を発行したセッションのロールは housekeep_del である

  Scenario: 設定エラーの実行では置き場の残りを削除しない
    Given RAPID_CROSSCHECK_MODE=off で final-crosscheck.env に FINAL_DB_CONN_REF=relay_gate_final があり(確報クロスチェックを使う設置)、housekeep.env に HOUSEKEEP_DB_CONN_REF が無い
    And 前回の実行の残りとして housekeep-pending/20260830T110000-JOB001-3f9a1c2e/ と housekeep-pending/notified-20260830T110000-JOB001-3f9a1c2e.green がある
    When `housekeep.sh` を実行する
    Then 終了コード 2 で stdout は 0 行で、housekeep-pending/ の 2 つのエントリは残る

  Scenario: foreground の異常の印も実行と一緒に消し、管理 DB の印は残す
    Given 削除対象の run 20260830T110000-JOB001-3f9a1c2e に hang-detector-notified/20260830T110000-JOB001-3f9a1c2e.foreground.receiver-lost があり、hang-detector-notified/management-db もある
    When `housekeep.sh` を実行する
    Then 前者は無くなり、management-db は残る
