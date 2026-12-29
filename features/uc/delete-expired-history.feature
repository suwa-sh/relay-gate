# source: docs/specs/latest/ハウスキープ業務/ハウスキープフロー/成果物と管理 DB の履歴を削除する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
# 写していない Scenario(理由):
#   - 成果物が消えて管理 DB の行が残った実行の blue・green リランは execution-spec not found で終わる(SPEC-014-05): リランのコマンド(background-rerun.sh)が要る。リランを作る段で実装する
#   - ハウスキープ専用 DB ロールは対象 6 テーブルの SELECT と DELETE だけを持つ(SPEC-014-07): 管理 DB の構築(DB ロールの作成と権限付与)はインフラ構築の責務で、このリポジトリに検査の対象が無い(rdb-schema.yaml db_roles)
#   - 業務用と参照用の DB ロールは DELETE 権限を持たない(SPEC-014-07): 管理 DB の構築(DB ロールの作成と権限付与)はインフラ構築の責務で、このリポジトリに検査の対象が無い(rdb-schema.yaml db_roles)
Feature: 成果物と管理 DB の履歴を削除する

  Background:
    Given RELAY_GATE_NOW=2026-11-28T12:00:00Z で TZ=UTC である
    And RAPID_CROSSCHECK_MODE=background で housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep がある

  Scenario: 前回置き場へ移したあとに失敗した成果物と管理 DB の行を次の実行で削除する(SPEC-014-05)
    Given 前回の housekeep.sh が facade/20260830T110000-JOB001-3f9a1c2e/ を housekeep-pending/20260830T110000-JOB001-3f9a1c2e/ へ移したあとで異常終了し、管理 DB に run_id=20260830T110000-JOB001-3f9a1c2e の行が残っている
    When housekeep.sh を実行する
    Then 終了コード 0 で housekeep-pending/ が空になり、管理 DB に run_id=20260830T110000-JOB001-3f9a1c2e の行が無い
    And stdout に purged_pending_entries=1 と deleted_run_units=1 と deleted_runs=1 が出る

  Scenario: 前回管理 DB の行の削除に失敗した単位を次の実行で削除する(SPEC-014-05)
    Given 前回の housekeep.sh が facade/20260830T110000-JOB001-3f9a1c2e/ と印を削除したあと管理 DB の行の削除に失敗し、管理 DB に同じ run_id の行が残っている
    When housekeep.sh を実行する
    Then 終了コード 0 で管理 DB の parallel_runs / slot_executions / rapid_runs / rapid_crosscheck_requests / monitor_records に run_id=20260830T110000-JOB001-3f9a1c2e の行が無い
    And stderr に error: 行も "warn: run kept" で始まる行も出ない(成果物が無くても parallel_runs 行がある実行は管理 DB の行で判定する。契約 shared_rules.housekeep_rules.member_source)

  Scenario: 削除し終えた直後にもう一度実行すると削除件数 0 で終わる(SPEC-014-05)
    Given housekeep.sh が単位 1 件と確報比較依頼 1 件を削除して終了コード 0 で終わった直後である
    When 同じ状態のまま housekeep.sh をもう一度実行する
    Then 終了コード 0 で stdout に purged_pending_entries=0 / deleted_run_units=0 / deleted_runs=0 / deleted_final_crosscheck_requests=0 / deleted_orphan_marks=0 が出る
    And 成果物ルートと管理 DB の内容は 1 回目の実行の後と同じである

  Scenario: 削除が成功すると削除件数を stdout に出して終了コード 0 で終わる(SPEC-014-06)
    Given 削除対象の単位 20260830T110000-JOB001-3f9a1c2e(run 1 件)と、completed_at=2026-08-29T22:00:00 の SUCCEEDED の確報比較依頼 20260829T210000-final-7b2c9e1f があり、保持日数以内の単位が 1 件ある
    When housekeep.sh を実行する
    Then 終了コード 0 で stdout が次の 8 行である
      | retention_days=90                     |
      | cutoff=2026-08-30T12:00:00            |
      | purged_pending_entries=0              |
      | deleted_run_units=1                   |
      | deleted_runs=1                        |
      | deleted_final_crosscheck_requests=1   |
      | deleted_orphan_marks=0                |
      | kept_units=1                          |

  Scenario: 置き場へ移したあとに削除が失敗すると stderr に出して非 0 で終わる(SPEC-014-06)
    Given housekeep-pending/20260830T110000-JOB001-3f9a1c2e/blue/ の削除が権限不足で失敗する
    When housekeep.sh を実行する
    Then 終了コード 6 で stderr に "error: artifact delete failed path: $RELAY_GATE_ARTIFACT_ROOT/housekeep-pending/20260830T110000-JOB001-3f9a1c2e" が出る
    And 管理 DB の run_id=20260830T110000-JOB001-3f9a1c2e の行は残り、stdout に deleted_run_units=0 が出る

  Scenario: 管理 DB の行の削除が失敗すると stderr に出して非 0 で終わる(SPEC-014-06)
    Given run_id=20260830T110000-JOB001-3f9a1c2e の行の削除中に管理 DB がエラーを返す
    When housekeep.sh を実行する
    Then 終了コード 6 で stderr に "error: management db delete failed run_ids=20260830T110000-JOB001-3f9a1c2e" が出る
    And 管理 DB の run_id=20260830T110000-JOB001-3f9a1c2e の行はすべて残る(ロールバック)

  Scenario: 削除中に速報比較依頼だけのリランで新しい run ができたら単位を残す
    Given 判定のあと管理 DB の削除の前に、background-rerun.sh --role rapid-crosscheck が parent_run_id=20260830T110000-JOB001-3f9a1c2e の run_id=20261128T120000-JOB001-0badcafe を作った
    When housekeep.sh が単位 20260830T110000-JOB001-3f9a1c2e の parallel_runs を DELETE する
    Then 外部キー違反でロールバックし、終了コード 6 で stderr に "error: management db delete failed run_ids=20260830T110000-JOB001-3f9a1c2e" が出る
    And 次の housekeep.sh --verbose では stderr に "info: unit kept root_run_id=20260830T110000-JOB001-3f9a1c2e reason=unfinished" が出て、両方の run の管理 DB の行が残る

  Scenario: ハウスキープ設定は認証情報の値を含まず接続参照名だけを持つ(SPEC-014-07)
    Given CLI 契約の config_files に housekeep.env がある
    When housekeep.env のキーを確認する
    Then キーは HOUSEKEEP_RETENTION_DAYS と HOUSEKEEP_DB_CONN_REF だけで、HOUSEKEEP_DB_CONN_REF は接続情報の参照名であり、パスワードなどの認証情報の値を置くキーは無い
