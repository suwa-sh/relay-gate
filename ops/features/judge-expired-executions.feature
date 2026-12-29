# source: docs/specs/latest/ハウスキープ業務/ハウスキープフロー/保持日数を過ぎた終了済みの実行と確報比較依頼を判定する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 保持日数を過ぎた終了済みの実行と確報比較依頼を判定する - 実行監視・復旧ティア

  Background:
    Given RELAY_GATE_NOW=2026-11-28T12:00:00Z で TZ=UTC である
    And シナリオに記載が無ければ RAPID_CROSSCHECK_MODE=off で housekeep.env に HOUSEKEEP_DB_CONN_REF が無い
    And シナリオに記載が無ければ $RELAY_GATE_CONFIG_DIR/final-crosscheck.env は無い(管理 DB を一切使わない設置)

  Scenario: 保持日数 30 日で cutoff を算出する
    Given housekeep.env に HOUSEKEEP_RETENTION_DAYS=30 があり RAPID_CROSSCHECK_MODE=off で HOUSEKEEP_DB_CONN_REF が無い
    When `housekeep.sh` を実行する
    Then 終了コード 0 で stdout の 1 行目が retention_days=30、2 行目が cutoff=2026-10-29T12:00:00 である

  Scenario: off 以外で接続参照名が無ければ何も削除せず 2
    Given RAPID_CROSSCHECK_MODE=background で housekeep.env に HOUSEKEEP_DB_CONN_REF が無い
    When `housekeep.sh` を実行する
    Then 終了コード 2 で stdout は 0 行、stderr に "error: option required option=HOUSEKEEP_DB_CONN_REF path: $RELAY_GATE_CONFIG_DIR/housekeep.env" が出る
    And housekeep-pending/ の中身と facade/ の中身は変わらない

  Scenario Outline: off で接続参照名が無いとき final-crosscheck.env の FINAL_DB_CONN_REF の有無で要否を決める
    Given 前回の実行の残りとして housekeep-pending/20260801T090000-JOB006-a1b2c3d4/ がある
    And $RELAY_GATE_CONFIG_DIR/final-crosscheck.env が <final_env> である
    When `housekeep.sh` を実行する
    Then 終了コード <code> で、stderr に "<line>" が出る
    And housekeep-pending/20260801T090000-JOB006-a1b2c3d4/ は <pending>

    Examples:
      | final_env                                   | code | line                                                                                                  | pending |
      | 無い                                        | 0    | warn: management db is not configured; database rows are not deleted (HOUSEKEEP_DB_CONN_REF not set) | 無くなる |
      | `FINAL_DB_CONN_REF=` の行だけを持つ          | 0    | warn: management db is not configured; database rows are not deleted (HOUSEKEEP_DB_CONN_REF not set) | 無くなる |
      | `FINAL_POLL_LIMIT_SEC=3600` の行だけを持つ   | 0    | warn: management db is not configured; database rows are not deleted (HOUSEKEEP_DB_CONN_REF not set) | 無くなる |
      | `FINAL_DB_CONN_REF=relay_gate_final` の行を持つ | 2 | error: option required option=HOUSEKEEP_DB_CONN_REF path: $RELAY_GATE_CONFIG_DIR/housekeep.env      | 残る |
      | ある(読み取り権限が無い)                      | 2    | error: config file is not readable path: $RELAY_GATE_CONFIG_DIR/final-crosscheck.env                  | 残る |

  Scenario: 設定エラーが複数あれば最初の段のエラーだけを出す
    Given housekeep.env に HOUSEKEEP_RETENTION_DAYS=0 があり HOUSEKEEP_DB_CONN_REF が無く、$RELAY_GATE_CONFIG_DIR/final-crosscheck.env が読み取り権限の無いファイルである
    When `housekeep.sh` を実行する
    Then 終了コード 2 で stdout は 0 行、stderr は "error: invalid value key=HOUSEKEEP_RETENTION_DAYS value=0 path: $RELAY_GATE_CONFIG_DIR/housekeep.env" と "hint: use a positive integer" の 2 行だけで、"final-crosscheck.env" を含む行は出ない

  Scenario: final-crosscheck.env に同じキーが 2 行あれば使わないキーでも何も削除せず 2
    Given RAPID_CROSSCHECK_MODE=off で housekeep.env に HOUSEKEEP_DB_CONN_REF が無く、前回の実行の残りとして housekeep-pending/20260801T090000-JOB006-a1b2c3d4/ がある
    And $RELAY_GATE_CONFIG_DIR/final-crosscheck.env の 1 行目が FINAL_POLL_INTERVAL_SEC=5、2 行目が FINAL_POLL_INTERVAL_SEC=10 で、FINAL_DB_CONN_REF の行が無い
    When `housekeep.sh` を実行する
    Then 終了コード 2 で stdout は 0 行、stderr の error 行は "error: duplicate key key=FINAL_POLL_INTERVAL_SEC lines=1,2 path: $RELAY_GATE_CONFIG_DIR/final-crosscheck.env" の 1 行だけである(契約 config_input_rules.env_files。読み手が使わないキーの重複も設定エラー)
    And stderr に "warn: management db is not configured" で始まる行は出ず、housekeep-pending/20260801T090000-JOB006-a1b2c3d4/ と facade/ の中身は変わらない

  Scenario: 接続参照名があれば final-crosscheck.env を読まない
    Given RAPID_CROSSCHECK_MODE=off で housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep があり、$RELAY_GATE_CONFIG_DIR/final-crosscheck.env が読み取り権限の無いファイルである
    When `housekeep.sh` を実行する
    Then 終了コード 0 で、stderr に "final-crosscheck.env" を含む行と "warn: management db is not configured" で始まる行は出ない

  Scenario: 確報クロスチェックを使う設置の判定では FINAL_DB_CONN_REF の値を出力しない
    Given $RELAY_GATE_CONFIG_DIR/final-crosscheck.env に `FINAL_DB_CONN_REF=relay_gate_final` と `UNKNOWN_FINAL_KEY=1` の行がある
    When `housekeep.sh` を実行する
    Then 終了コード 2 で、stdout・stderr・housekeep.sh.log のどれにも "relay_gate_final" と "UNKNOWN_FINAL_KEY" は出ない

  Scenario: housekeep.env が無ければ 2
    Given $RELAY_GATE_CONFIG_DIR/housekeep.env が無い
    When `housekeep.sh` を実行する
    Then 終了コード 2 で stderr に "error: config file not found path: $RELAY_GATE_CONFIG_DIR/housekeep.env" が出る

  Scenario: 引用符と空白を外した保持日数を使う
    Given housekeep.env に `HOUSEKEEP_RETENTION_DAYS= "30" ` の行があり RAPID_CROSSCHECK_MODE=off で HOUSEKEEP_DB_CONN_REF が無い
    When `housekeep.sh` を実行する
    Then 終了コード 0 で stdout に retention_days=30 が出る

  Scenario: 未知キーは warn で継続する
    Given housekeep.env に RETENTION=30 の行がある
    When `housekeep.sh` を実行する
    Then stderr に "warn: unknown key key=RETENTION path: $RELAY_GATE_CONFIG_DIR/housekeep.env" が出て、stdout に retention_days=90 が出る

  Scenario: run_id 形式に合わないディレクトリと .tmp は無視する
    Given facade/ に tmp-work/ と 20260830T110000-JOB001-3f9a1c2e.tmp/ がある
    When `housekeep.sh` を実行する
    Then 両方のディレクトリは残り、stderr に両方の名前を含む行は出ない

  Scenario: 親が既に無い兄弟は 1 単位として判定する
    Given RAPID_CROSSCHECK_MODE=off で HOUSEKEEP_DB_CONN_REF が無い
    And facade/20260830T100000-JOB001-aaaa0001/ と facade/20260830T100500-JOB001-aaaa0002/ の execution-spec.json の rapid_crosscheck_mode がどちらも off、parent_run_id がどちらも 20260830T090000-JOB001-aaaa0000 で、facade/20260830T090000-JOB001-aaaa0000/ は無い
    And aaaa0001 は終了ファイルの最大更新時刻が 2026-08-30T10:10:00、aaaa0002 は green/ に終了ファイルが無い
    When `housekeep.sh --verbose` を実行する
    Then 両方のディレクトリが残り、stderr に "info: unit kept root_run_id=20260830T100000-JOB001-aaaa0001 reason=unfinished" が 1 行だけ出る

  Scenario: 判定できない実行を含む単位は reason=undeterminable で残す
    Given RAPID_CROSSCHECK_MODE=off で HOUSEKEEP_DB_CONN_REF が無く、facade/20260301T100000-JOB005-11223344/execution-spec.json が `{` だけの内容である
    When `housekeep.sh --verbose` を実行する
    Then 終了コード 0 で stderr に "warn: run kept execution-spec invalid run_id=20260301T100000-JOB005-11223344 path: $RELAY_GATE_ARTIFACT_ROOT/facade/20260301T100000-JOB005-11223344/execution-spec.json" と "info: unit kept root_run_id=20260301T100000-JOB005-11223344 reason=undeterminable" が出る

  Scenario: 管理 DB の接続に失敗したら単位を判定せず 6
    Given RAPID_CROSSCHECK_MODE=background で HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep が接続できない参照名である
    And facade/20260830T110000-JOB001-3f9a1c2e/ がすべて終了して保持日数を過ぎている
    When `housekeep.sh` を実行する
    Then 終了コード 6 で stderr に "error: management db connection failed conn_ref=relay_gate_housekeep" が出る
    And facade/20260830T110000-JOB001-3f9a1c2e/ は残り、stdout に deleted_run_units=0 と kept_units=0 が出る

  Scenario: off で接続参照名が空でも警告を 1 行出して継続する
    Given RAPID_CROSSCHECK_MODE=off で housekeep.env に `HOUSEKEEP_DB_CONN_REF=` の行がある
    When `housekeep.sh` を実行する
    Then 終了コード 0 で stderr に "warn: management db is not configured; database rows are not deleted (HOUSEKEEP_DB_CONN_REF not set)" が 1 行だけ出て、stdout に deleted_final_crosscheck_requests=0 が出る
    And 管理 DB には接続しない

  Scenario: 管理 DB の判定は slot_executions を成果物より優先する
    Given RAPID_CROSSCHECK_MODE=background で housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep があり、run_id=20260601T100000-JOB004-0a0b0c0d の green/exitcode.txt はあるが slot_executions の green が RUNNING のままである
    When `housekeep.sh --verbose` を実行する
    Then stderr に "info: unit kept root_run_id=20260601T100000-JOB004-0a0b0c0d reason=unfinished" が出る

  Scenario: 管理 DB に接続しないとき off 以外の期間に作られた実行は終了ファイルを見ずに残す
    Given facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json の rapid_crosscheck_mode が background で、slots に green があり、green/ ディレクトリが無い
    When `housekeep.sh --verbose` を実行する
    Then 終了コード 0 で facade/20260830T110000-JOB001-3f9a1c2e/ は残る
    And stderr に "warn: run kept rapid crosscheck mode run_id=20260830T110000-JOB001-3f9a1c2e mode=background" と "info: unit kept root_run_id=20260830T110000-JOB001-3f9a1c2e reason=undeterminable" が出て、"warn: run kept slot artifact missing" で始まる行は出ない

  Scenario: 管理 DB に接続しないとき rapid_crosscheck_mode が無い execution-spec.json は不正として残す
    Given facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json に rapid_crosscheck_mode のキーが無く、slots に green があり、green/exitcode.txt の更新時刻が 2026-08-30T11:40:00 である
    When `housekeep.sh` を実行する
    Then 終了コード 0 で facade/20260830T110000-JOB001-3f9a1c2e/ は残り、stderr に "warn: run kept execution-spec invalid run_id=20260830T110000-JOB001-3f9a1c2e path: $RELAY_GATE_ARTIFACT_ROOT/facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json" が出る

  Scenario: 管理 DB に接続するときは rapid_crosscheck_mode によらず行の無い実行を成果物で判定する
    Given RAPID_CROSSCHECK_MODE=off で housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep があり、管理 DB に run_id=20260830T110000-JOB001-3f9a1c2e の行が無い
    And facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json の rapid_crosscheck_mode が background で、slots に green があり、green/exitcode.txt の更新時刻が 2026-08-30T11:40:00 である
    When `housekeep.sh` を実行する
    Then 終了コード 0 で facade/20260830T110000-JOB001-3f9a1c2e/ が無く、stderr に "warn: run kept rapid crosscheck mode" で始まる行は出ない

  Scenario: 成果物が無く parallel_runs 行だけが残った終了済みの実行は管理 DB の行で判定して削除する
    Given RAPID_CROSSCHECK_MODE=background で housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep がある
    And facade/20260830T110000-JOB001-3f9a1c2e/ も hang-detector-notified/20260830T110000-JOB001-3f9a1c2e.* も無く(前回の実行が成果物を削除したあとで管理 DB の行の削除に失敗した)、管理 DB に run_id=20260830T110000-JOB001-3f9a1c2e の parallel_runs(COMPLETED)・slot_executions(SUCCEEDED)・rapid_crosscheck_requests(SUCCEEDED)の行が残り、completed_at の最大が 2026-08-30T11:20:00 である
    When `housekeep.sh --verbose` を実行する
    Then 終了コード 0 で、管理 DB に run_id=20260830T110000-JOB001-3f9a1c2e の行が無い
    And stderr に "warn: run kept" で始まる行は出ず、"info: unit deleted root_run_id=20260830T110000-JOB001-3f9a1c2e run_ids=1 latest_completed_at=2026-08-30T11:20:00" が出る

  Scenario: parallel_runs 行がある実行は execution-spec.json が壊れていても成果物の warn を出さない
    Given RAPID_CROSSCHECK_MODE=background で housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep がある
    And 管理 DB の run_id=20260830T110000-JOB001-3f9a1c2e の行がすべて終端し completed_at の最大が 2026-08-30T11:20:00 で、facade/20260830T110000-JOB001-3f9a1c2e/execution-spec.json が JSON として解析できず、green/ ディレクトリが無い
    When `housekeep.sh` を実行する
    Then 終了コード 0 で facade/20260830T110000-JOB001-3f9a1c2e/ と管理 DB の行が無い
    And stderr に "warn: run kept execution-spec invalid" / "warn: run kept slot artifact missing" で始まる行は出ない

  Scenario: 成果物ルートがディレクトリでなければ走査前の設定エラーにして何も削除しない
    Given RAPID_CROSSCHECK_MODE=off で housekeep.env に HOUSEKEEP_RETENTION_DAYS=90 だけがあり、final-crosscheck.env が無く、RELAY_GATE_ARTIFACT_ROOT=/var/relay-gate が通常のファイルである
    When `housekeep.sh` を実行する
    Then 終了コード 2 で stderr に "error: artifact root not found path: /var/relay-gate" が出て、何も削除しない

  Scenario: feature-flag.env の未知のキーと FINAL_ で始まるキーは housekeep.sh では検査しない
    Given feature flag 設定に RAPID_CROSSCHECK_MODE=off と "LEGACY_FLAG=1" と "FINAL_CROSSCHECK_MODE=on" があり、housekeep.env に HOUSEKEEP_RETENTION_DAYS=90 だけがあり、final-crosscheck.env が無く、削除対象が無い
    When `housekeep.sh` を実行する
    Then 終了コード 0 で stderr は "warn: management db is not configured; database rows are not deleted (HOUSEKEEP_DB_CONN_REF not set)" の 1 行だけである

  Scenario: 結果不明のまま終わった実行も保持日数を過ぎたら消す
    Given RAPID_CROSSCHECK_MODE=off で管理 DB を使わず、facade/20260601T100000-JOB004-0a0b0c0d/ の foreground は exitcode.txt が 6、outcome.txt が result-unknown で、aborted.txt が無く、更新から保持日数を過ぎている
    When `housekeep.sh` を実行する
    Then run ディレクトリと、hang-detector-notified/ のその run の印が無くなる

  Scenario Outline: 途中で消えた foreground の実行は running.lock の更新から保持日数を過ぎたら消す
    Given RAPID_CROSSCHECK_MODE=background で housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep があり、foreground に exitcode.txt も aborted.txt も無く、管理 DB の foreground の slot_executions と parallel_runs は RUNNING のままで、running.lock は更新から保持日数を過ぎていて <ロック>
    When `housekeep.sh` を実行する
    Then その実行の成果物・管理 DB の行・印は <結果>

    Examples:
      | ロック | 結果 |
      | 外れている | すべて無くなる |
      | 保持されている | すべて残る |
