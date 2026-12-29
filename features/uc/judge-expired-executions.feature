# source: docs/specs/latest/ハウスキープ業務/ハウスキープフロー/保持日数を過ぎた終了済みの実行と確報比較依頼を判定する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 保持日数を過ぎた終了済みの実行と確報比較依頼を判定する

  Background:
    Given RELAY_GATE_NOW=2026-11-28T12:00:00Z で TZ=UTC である
    And シナリオに記載が無ければ RAPID_CROSSCHECK_MODE=background で housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep がある
    And シナリオに記載が無ければ $RELAY_GATE_CONFIG_DIR/final-crosscheck.env は無い(確報クロスチェックを使わない設置)

  Scenario: 保持日数を指定しないと 90 日を過ぎた終了済みの実行だけを削除する(SPEC-014-01)
    Given housekeep.env に HOUSEKEEP_RETENTION_DAYS が無く、RAPID_CROSSCHECK_MODE=background で HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep がある
    And run_id=20260830T110000-JOB001-3f9a1c2e は parallel_runs が COMPLETED、slot_executions の blue / green が SUCCEEDED、rapid_crosscheck_requests が SUCCEEDED で、completed_at の最大が 2026-08-30T11:20:00 である
    And run_id=20260830T130000-JOB002-9a8b7c6d は同じくすべて終端し、completed_at の最大が 2026-08-30T13:10:00 である
    When housekeep.sh を実行する
    Then 終了コード 0 で stdout の 1 行目が retention_days=90、2 行目が cutoff=2026-08-30T12:00:00 である
    And facade/20260830T110000-JOB001-3f9a1c2e/ と管理 DB の run_id=20260830T110000-JOB001-3f9a1c2e の行が無い
    And facade/20260830T130000-JOB002-9a8b7c6d/ と管理 DB の run_id=20260830T130000-JOB002-9a8b7c6d の行は残る

  Scenario Outline: 保持日数が正の整数でない設定は設定検証で拒否する(SPEC-014-01)
    Given housekeep.env に HOUSEKEEP_RETENTION_DAYS=<value> がある
    When validate-config.sh --housekeep $RELAY_GATE_CONFIG_DIR/housekeep.env を実行する
    Then 終了コード 2 で stderr に "error: invalid value key=HOUSEKEEP_RETENTION_DAYS value=<value> path: $RELAY_GATE_CONFIG_DIR/housekeep.env" と "hint: use a positive integer" が出る
    And stdout に retention_days=- と status=invalid と violations=1 が出る

    Examples:
      | value |
      | 0     |
      | -1    |
      | 1.5   |

  Scenario: 業務ジョブの起動では期限切れの実行を削除しない(SPEC-014-01)
    Given run_id=20260830T110000-JOB001-3f9a1c2e がすべて終端し、completed_at の最大が 2026-08-30T11:20:00 である
    When ジョブスケジューラが relay-gate.sh JOB001 20261128 を起動して終了コード 0 で終わる
    Then facade/20260830T110000-JOB001-3f9a1c2e/ と管理 DB の run_id=20260830T110000-JOB001-3f9a1c2e の行は残る

  Scenario: ハウスキープ設定の所有者は基盤適用設計者である(SPEC-014-01)
    Given CLI 契約の config_files に housekeep.env がある
    When housekeep.env の owner を確認する
    Then 基盤適用設計者(設定所有区分: ハウスキープ設定)である

  Scenario: すべて終端して保持日数を過ぎた実行は成果物・管理 DB の行・通知済みの印がすべて無くなる(SPEC-014-02)
    Given RAPID_CROSSCHECK_MODE=background で run_id=20260830T110000-JOB001-3f9a1c2e の parallel_runs / slot_executions(blue, green)/ rapid_runs / rapid_crosscheck_requests / monitor_records(green)の行があり、すべて終端して completed_at の最大が 2026-08-30T11:20:00 である
    And hang-detector-notified/20260830T110000-JOB001-3f9a1c2e.green がある
    When housekeep.sh を実行する
    Then 終了コード 0 で facade/20260830T110000-JOB001-3f9a1c2e/ と hang-detector-notified/20260830T110000-JOB001-3f9a1c2e.green が無い
    And parallel_runs / slot_executions / rapid_runs / rapid_crosscheck_requests / monitor_records に run_id=20260830T110000-JOB001-3f9a1c2e の行が無い
    And stdout に deleted_run_units=1 と deleted_runs=1 が出る

  Scenario: すべて終端しても保持日数以内の実行は残る(SPEC-014-02)
    Given run_id=20260830T130000-JOB002-9a8b7c6d がすべて終端し、completed_at の最大が 2026-08-30T13:10:00 である
    When housekeep.sh --verbose を実行する
    Then 終了コード 0 で facade/20260830T130000-JOB002-9a8b7c6d/ と管理 DB の行は残る
    And stderr に "info: unit kept root_run_id=20260830T130000-JOB002-9a8b7c6d reason=within_retention" が出て、stdout に kept_units=1 が出る

  Scenario: 最も遅い終了日時が cutoff と同時刻の実行は残る
    Given run_id=20260830T113000-JOB003-1a2b3c4d がすべて終端し、completed_at の最大が 2026-08-30T12:00:00 である
    When housekeep.sh を実行する
    Then facade/20260830T113000-JOB003-1a2b3c4d/ と管理 DB の行は残る

  Scenario: リラン先が保持日数以内ならリラン元も残る(SPEC-014-02)
    Given run_id=20260830T110000-JOB001-3f9a1c2e がすべて終端し completed_at の最大が 2026-08-30T11:20:00 である
    And background-rerun.sh --role green で作られた run_id=20260901T090000-JOB001-5d6e7f80 の parallel_runs.parent_run_id と execution-spec.json の parent_run_id が 20260830T110000-JOB001-3f9a1c2e で、completed_at の最大が 2026-09-01T09:30:00 である
    When housekeep.sh --verbose を実行する
    Then 両方の run の成果物ディレクトリと管理 DB の行が残る
    And stderr に "info: unit kept root_run_id=20260830T110000-JOB001-3f9a1c2e reason=within_retention" が出る

  Scenario: リランの親子すべてが保持日数を過ぎたら親子すべてが無くなる(SPEC-014-02)
    Given run_id=20260830T110000-JOB001-3f9a1c2e と、その parent_run_id を持つ run_id=20260830T113000-JOB001-5d6e7f80 がすべて終端し、親子全体の completed_at の最大が 2026-08-30T11:50:00 である
    When housekeep.sh を実行する
    Then 終了コード 0 で両方の run の成果物ディレクトリと管理 DB の行が無い
    And stdout に deleted_run_units=1 と deleted_runs=2 が出る

  Scenario: background slot が RUNNING の実行は残る(SPEC-014-03)
    Given run_id=20260601T100000-JOB004-0a0b0c0d の parallel_runs が COMPLETED(completed_at=2026-06-01T10:05:00)、slot_executions の blue(foreground)が SUCCEEDED(completed_at=2026-06-01T10:05:00)で、green(background)が RUNNING である
    When housekeep.sh --verbose を実行する
    Then 成果物ディレクトリと管理 DB の行は残り、stderr に "info: unit kept root_run_id=20260601T100000-JOB004-0a0b0c0d reason=unfinished" が出る

  Scenario Outline: 速報比較依頼が終わっていない実行は残る(SPEC-014-03)
    Given run_id=20260601T100000-JOB004-0a0b0c0d の parallel_runs が COMPLETED、slot_executions がすべて SUCCEEDED で completed_at の最大が 2026-06-01T10:30:00 である
    And rapid_crosscheck_requests の status が <status> である
    When housekeep.sh を実行する
    Then 成果物ディレクトリと管理 DB の行は残る

    Examples:
      | status    |
      | REQUESTED |
      | CLAIMED   |
      | RUNNING   |

  Scenario: off で起動対象の slot がすべて終了し保持日数を過ぎた実行は成果物と印が無くなる(SPEC-014-03)
    Given RAPID_CROSSCHECK_MODE=off で housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep があり、管理 DB に run_id=20260830T110000-JOB001-3f9a1c2e の行が無い
    And facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json の rapid_crosscheck_mode が off で、slots に blue と green があり、blue/exitcode.txt の更新時刻が 2026-08-30T11:05:00、green/exitcode.txt の更新時刻が 2026-08-30T11:40:00 である
    And hang-detector-notified/20260830T110000-JOB001-3f9a1c2e.green がある
    When housekeep.sh を実行する
    Then 終了コード 0 で facade/20260830T110000-JOB001-3f9a1c2e/ と hang-detector-notified/20260830T110000-JOB001-3f9a1c2e.green が無い

  Scenario: off で起動対象の slot がすべて終了しても保持日数以内の実行は残る(SPEC-014-03)
    Given RAPID_CROSSCHECK_MODE=off で HOUSEKEEP_DB_CONN_REF が無く、facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json の rapid_crosscheck_mode が off で、slots に blue と green がある
    And blue/exitcode.txt の更新時刻が 2026-08-30T11:05:00、green/aborted.txt の更新時刻が 2026-08-30T12:10:00 である
    When housekeep.sh --verbose を実行する
    Then facade/20260830T110000-JOB001-3f9a1c2e/ は残る
    And stderr に "info: unit kept root_run_id=20260830T110000-JOB001-3f9a1c2e reason=within_retention" が出て、"warn: run kept" で始まる行は出ない

  Scenario: off で終了ファイルが無い slot がある実行は残る(SPEC-014-03)
    Given RAPID_CROSSCHECK_MODE=off で HOUSEKEEP_DB_CONN_REF が無く、facade/20260301T100000-JOB005-11223344/ の execution-spec.json の rapid_crosscheck_mode が off で、slots に blue と green があり、blue/exitcode.txt はあるが green/ に exitcode.txt も aborted.txt も無い
    When housekeep.sh --verbose を実行する
    Then facade/20260301T100000-JOB005-11223344/ は残り、stderr に "warn: run kept" で始まる行は出ず、"info: unit kept root_run_id=20260301T100000-JOB005-11223344 reason=unfinished" が出る

  Scenario: mode が off の slot は判定に含めない(SPEC-014-03)
    Given RAPID_CROSSCHECK_MODE=off で HOUSEKEEP_DB_CONN_REF が無く、facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json の rapid_crosscheck_mode が off で、slots に green だけがあり(blue は mode=off)、blue/ ディレクトリが無い
    And green/exitcode.txt の更新時刻が 2026-08-30T11:40:00 である
    When housekeep.sh を実行する
    Then facade/20260830T110000-JOB001-3f9a1c2e/ が無くなる

  Scenario Outline: execution-spec.json か起動対象の slot のディレクトリが無い実行は warn を出して残る(SPEC-014-03)
    Given RAPID_CROSSCHECK_MODE=off で HOUSEKEEP_DB_CONN_REF が無く、facade/20260301T100000-JOB005-11223344/ が <state> である
    When housekeep.sh を実行する
    Then 終了コード 0 で facade/20260301T100000-JOB005-11223344/ は残り、stderr に "<warn>" が出る

    Examples:
      | state                                              | warn |
      | execution-spec.json が無い                          | warn: run kept execution-spec missing run_id=20260301T100000-JOB005-11223344 path: $RELAY_GATE_ARTIFACT_ROOT/facade/20260301T100000-JOB005-11223344/execution-spec.json |
      | execution-spec.json の rapid_crosscheck_mode が off で、slots に green があり green/ が無い | warn: run kept slot artifact missing run_id=20260301T100000-JOB005-11223344 role=green path: $RELAY_GATE_ARTIFACT_ROOT/facade/20260301T100000-JOB005-11223344/green |

  Scenario: 速報比較依頼だけのリランを含む親子が終端して保持日数を過ぎたら無くなる(SPEC-014-03)
    Given RAPID_CROSSCHECK_MODE=background で run_id=20260830T110000-JOB001-3f9a1c2e がすべて終端している
    And background-rerun.sh --role rapid-crosscheck で作られた run_id=20260830T113000-JOB001-77665544 は成果物ディレクトリを持たず、parallel_runs(parent_run_id=20260830T110000-JOB001-3f9a1c2e)が COMPLETED、rapid_crosscheck_requests が FAILED である
    And 親子全体の completed_at の最大が 2026-08-30T11:45:00 である
    When housekeep.sh を実行する
    Then 終了コード 0 で両方の run の管理 DB の行と facade/20260830T110000-JOB001-3f9a1c2e/ が無い
    And stdout に deleted_runs=2 が出る

  Scenario: 速報比較依頼だけのリランの依頼が RUNNING なら親子は残る(SPEC-014-03)
    Given 前のシナリオと同じ親子で、run_id=20260830T113000-JOB001-77665544 の parallel_runs が RUNNING、rapid_crosscheck_requests が RUNNING である
    When housekeep.sh --verbose を実行する
    Then 両方の run の管理 DB の行と facade/20260830T110000-JOB001-3f9a1c2e/ は残り、stderr に "info: unit kept root_run_id=20260830T110000-JOB001-3f9a1c2e reason=unfinished" が出る

  Scenario: 最も遅い終了日時が保持日数以内なら開始日時が古くても残る(SPEC-014-04)
    Given run_id=20260801T090000-JOB006-a1b2c3d4 の parallel_runs.requested_at が 2026-08-01T09:00:00、completed_at が 2026-08-01T09:10:00、slot_executions の blue の completed_at が 2026-08-01T09:10:00、green の completed_at が 2026-08-30T12:30:00 で、すべて終端している
    When housekeep.sh を実行する
    Then 成果物ディレクトリと管理 DB の行は残る

  Scenario: 確報比較依頼は completed_at から保持日数を過ぎたものだけ無くなる(SPEC-014-04)
    Given 管理 DB に接続する設定(RAPID_CROSSCHECK_MODE=background で HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep)で、final_crosscheck_requests に final_crosscheck_id=20260829T210000-final-7b2c9e1f(SUCCEEDED、completed_at=2026-08-29T22:00:00)と 20260830T210000-final-8c3d0f2a(FAILED、completed_at=2026-08-30T22:00:00)がある
    When housekeep.sh を実行する
    Then 終了コード 0 で 20260829T210000-final-7b2c9e1f の行が無く、20260830T210000-final-8c3d0f2a の行は残る
    And stdout に deleted_final_crosscheck_requests=1 が出る

  Scenario Outline: 終わっていない確報比較依頼は登録から日数が経っても残る(SPEC-014-04)
    Given final_crosscheck_requests に final_crosscheck_id=20260501T210000-final-0f1e2d3c(status=<status>、requested_at=2026-05-01T21:00:00、completed_at=NULL)がある
    When housekeep.sh を実行する
    Then 20260501T210000-final-0f1e2d3c の行は残る

    Examples:
      | status    |
      | REQUESTED |
      | CLAIMED   |
      | RUNNING   |

  Scenario: off でも確報クロスチェックを使う設置で接続参照名があれば保持日数を過ぎた確報比較依頼は無くなる(SPEC-014-04)
    Given RAPID_CROSSCHECK_MODE=off で、final-crosscheck.env に FINAL_DB_CONN_REF=relay_gate_final があり(確報クロスチェックを使う設置)、housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep がある
    And final_crosscheck_requests に final_crosscheck_id=20260829T210000-final-7b2c9e1f(SUCCEEDED、completed_at=2026-08-29T22:00:00)と 20260830T210000-final-8c3d0f2a(FAILED、completed_at=2026-08-30T22:00:00)がある
    When housekeep.sh を実行する
    Then 終了コード 0 で 20260829T210000-final-7b2c9e1f の行が無く、20260830T210000-final-8c3d0f2a の行は残る
    And stdout に deleted_final_crosscheck_requests=1 が出て、stderr に "warn: management db is not configured" で始まる行は出ない

  Scenario Outline: off でも確報クロスチェックを使う設置で接続参照名が無い・空なら設定エラーで何も削除しない(SPEC-014-07)
    Given RAPID_CROSSCHECK_MODE=off で、final-crosscheck.env に FINAL_DB_CONN_REF=relay_gate_final があり(確報クロスチェックを使う設置)、housekeep.env に <conn_ref_line>
    And facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json の rapid_crosscheck_mode が off で、起動対象のすべての slot が終了し、終了ファイルの最も遅い更新時刻が 2026-08-30T11:40:00 である
    And final_crosscheck_requests に final_crosscheck_id=20260829T210000-final-7b2c9e1f(SUCCEEDED、completed_at=2026-08-29T22:00:00)がある
    And 前回の実行の残りとして housekeep-pending/20260801T090000-JOB006-a1b2c3d4/ がある
    When housekeep.sh を実行する
    Then 終了コード 2 で stdout は 0 行、stderr に "error: option required option=HOUSEKEEP_DB_CONN_REF path: $RELAY_GATE_CONFIG_DIR/housekeep.env" が出る
    And facade/20260830T110000-JOB001-3f9a1c2e/ と 20260829T210000-final-7b2c9e1f の行と housekeep-pending/20260801T090000-JOB006-a1b2c3d4/ は残り、管理 DB には接続しない

    Examples:
      | conn_ref_line                       |
      | HOUSEKEEP_DB_CONN_REF の行が無い      |
      | `HOUSEKEEP_DB_CONN_REF=` の行がある   |

  Scenario Outline: off 以外で接続参照名が無い・空なら設定エラーで何も削除しない(SPEC-014-07)
    Given RAPID_CROSSCHECK_MODE=<mode> で housekeep.env に <conn_ref_line>(<SP> は半角空白 1 個に置き換えて書き込む)
    And run_id=20260830T110000-JOB001-3f9a1c2e は parallel_runs / slot_executions / rapid_crosscheck_requests の行がすべて終端し、completed_at の最大が 2026-08-30T11:20:00 である
    And final_crosscheck_requests に final_crosscheck_id=20260829T210000-final-7b2c9e1f(SUCCEEDED、completed_at=2026-08-29T22:00:00)がある
    And 前回の実行の残りとして housekeep-pending/20260801T090000-JOB006-a1b2c3d4/ がある
    When housekeep.sh を実行する
    Then 終了コード 2 で stdout は 0 行、stderr に "error: option required option=HOUSEKEEP_DB_CONN_REF path: $RELAY_GATE_CONFIG_DIR/housekeep.env" が出る
    And facade/20260830T110000-JOB001-3f9a1c2e/ と run_id=20260830T110000-JOB001-3f9a1c2e の管理 DB の行と 20260829T210000-final-7b2c9e1f の行と housekeep-pending/20260801T090000-JOB006-a1b2c3d4/ は残る

    Examples:
      | mode       | conn_ref_line                                 |
      | foreground | HOUSEKEEP_DB_CONN_REF の行が無い                |
      | background | HOUSEKEEP_DB_CONN_REF の行が無い                |
      | background | `HOUSEKEEP_DB_CONN_REF=` の行がある             |
      | background | `HOUSEKEEP_DB_CONN_REF=<SP><SP>` の行がある     |

  Scenario: 管理 DB に接続しない設定では警告を 1 行出し確報比較依頼と管理 DB の行を削除しない(SPEC-014-08)
    Given RAPID_CROSSCHECK_MODE=off で final-crosscheck.env が無く(確報クロスチェック worker の設定が無い設置)、housekeep.env に HOUSEKEEP_DB_CONN_REF が無い
    And 管理 DB の final_crosscheck_requests に final_crosscheck_id=20260829T210000-final-7b2c9e1f(SUCCEEDED、completed_at=2026-08-29T22:00:00)がある
    And 管理 DB に run_id=20260601T100000-JOB004-0a0b0c0d の parallel_runs / slot_executions / rapid_runs / rapid_crosscheck_requests の行があり、すべて終端して completed_at の最大が 2026-06-01T10:30:00 で、facade/20260601T100000-JOB004-0a0b0c0d/execution-spec.json の rapid_crosscheck_mode が background である
    When housekeep.sh を実行する
    Then 終了コード 0 で stderr に "warn: management db is not configured; database rows are not deleted (HOUSEKEEP_DB_CONN_REF not set)" が 1 行だけ出る
    And 管理 DB には接続せず、20260829T210000-final-7b2c9e1f の行と run_id=20260601T100000-JOB004-0a0b0c0d の管理 DB の行と成果物ディレクトリは残り、stdout に deleted_final_crosscheck_requests=0 が出る

  Scenario: 管理 DB に接続しない設定では off 以外の期間に作られた実行を warn を出して残す(SPEC-014-08)
    Given RAPID_CROSSCHECK_MODE=off で final-crosscheck.env が無く(確報クロスチェック worker の設定が無い設置)、housekeep.env に HOUSEKEEP_DB_CONN_REF が無い
    And facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json の rapid_crosscheck_mode が background で、slots に blue と green があり、blue/exitcode.txt の更新時刻が 2026-08-30T11:05:00、green/exitcode.txt の更新時刻が 2026-08-30T11:40:00 である
    When housekeep.sh --verbose を実行する
    Then 終了コード 0 で facade/20260830T110000-JOB001-3f9a1c2e/ は残る
    And stderr に "warn: run kept rapid crosscheck mode run_id=20260830T110000-JOB001-3f9a1c2e mode=background" と "info: unit kept root_run_id=20260830T110000-JOB001-3f9a1c2e reason=undeterminable" が出る

  Scenario: 管理 DB に接続しない設定でも off の期間に作られた実行は成果物だけで判定して消す(SPEC-014-08)
    Given RAPID_CROSSCHECK_MODE=off で final-crosscheck.env が無く(確報クロスチェック worker の設定が無い設置)、housekeep.env に HOUSEKEEP_DB_CONN_REF が無い
    And facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json の rapid_crosscheck_mode が off で、slots に blue と green があり、blue/exitcode.txt の更新時刻が 2026-08-30T11:05:00、green/exitcode.txt の更新時刻が 2026-08-30T11:40:00 である
    And hang-detector-notified/20260830T110000-JOB001-3f9a1c2e.green がある
    When housekeep.sh を実行する
    Then 終了コード 0 で facade/20260830T110000-JOB001-3f9a1c2e/ と hang-detector-notified/20260830T110000-JOB001-3f9a1c2e.green が無い
    And 管理 DB には接続せず、stdout に deleted_run_units=1 が出る

  Scenario: 管理 DB に接続しない設定の warn は終了コードを変えない(SPEC-014-08)
    Given RAPID_CROSSCHECK_MODE=off で final-crosscheck.env が無く(確報クロスチェック worker の設定が無い設置)、housekeep.env に HOUSEKEEP_DB_CONN_REF が無い
    And facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json の rapid_crosscheck_mode が off で、起動対象のすべての slot が終了し、終了ファイルの最も遅い更新時刻が 2026-08-30T11:40:00 である
    And facade/20260830T113000-JOB002-9a8b7c6d/execution-spec.json の rapid_crosscheck_mode が foreground で、起動対象のすべての slot が終了し、終了ファイルの最も遅い更新時刻が 2026-08-30T11:50:00 である(cutoff より前でも B-08 で残る)
    And 成果物の移動と削除は失敗しない
    When housekeep.sh を実行する
    Then 終了コード 0 で終わる
    And stderr に "warn: management db is not configured; database rows are not deleted (HOUSEKEEP_DB_CONN_REF not set)" と "warn: run kept rapid crosscheck mode run_id=20260830T113000-JOB002-9a8b7c6d mode=foreground" が出る
    And stdout に deleted_run_units=1 と kept_units=1 が出る
