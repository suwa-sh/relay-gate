# source: docs/specs/latest/実行復旧業務/background 側リランフロー/リラン対象を検証する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: リラン対象を検証する - 実行監視・復旧ティア

  Scenario: background かつ FAILED の green は通過する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の green.mode が background で green/ に started-at.txt と exitcode.txt(中身 6)があり、RAPID_CROSSCHECK_MODE=background である
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 実行ログに `precheck passed ... role=green mode=background status=FAILED` が残り後続処理へ進む(事前検証で slot_executions は読まれない)

  Scenario: off で aborted.txt がある blue は ABORTED として通過する(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=off で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の blue.mode が background、blue/ に started-at.txt と aborted.txt があり exitcode.txt は無い
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role blue` を実行する
    Then 実行ログに `precheck passed ... role=blue mode=background status=ABORTED` が残り、管理 DB へ接続せずに後続処理へ進む

  Scenario: exitcode.txt と aborted.txt が両方ある slot は exitcode.txt を優先する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の green.mode が background で green/ に started-at.txt / aborted.txt / exitcode.txt(中身 0)がある(中止後に実装が終了した)
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 実行ログに `precheck passed ... role=green mode=background status=SUCCEEDED` が残り後続処理へ進む

  Scenario: off の slot は拒否する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に slots.blue 節が無い
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role blue` を実行する
    Then 終了コード 3 で stderr の 1 行目が `error: source run is not rerunnable run_id=20260830T113000-JOB001-3f9a1c2e role=blue mode=off status=-` である

  Scenario: rapid-crosscheck は execution-spec.json が無い run でも依頼レコードだけで通過する
    Given RAPID_CROSSCHECK_MODE=background で facade/20260830T130000-JOB001-a1b2c3d4/ ディレクトリが存在せず rapid_crosscheck_requests に run_id=20260830T130000-JOB001-a1b2c3d4 status=FAILED がある
    When `background-rerun.sh --source-run-id 20260830T130000-JOB001-a1b2c3d4 --role rapid-crosscheck` を実行する
    Then 実行ログに `precheck passed source_run_id=20260830T130000-JOB001-a1b2c3d4 role=rapid-crosscheck` が残り後続処理へ進む

  Scenario: CLAIMED の速報比較依頼は拒否する
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=CLAIMED がある
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を実行する
    Then 終了コード 3 で stderr に `error: source request is not rerunnable run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck status=CLAIMED` と `hint: request is still queued; wait for the worker or abort it with abort-rapid-crosscheck.sh --run-id {run_id} before rerun` が出る

  Scenario: off の rapid-crosscheck は管理 DB 接続前に終了コード 3
    Given RAPID_CROSSCHECK_MODE=off である
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を実行する
    Then 終了コード 3 で stderr の 1 行目が `error: management db is not configured (RAPID_CROSSCHECK_MODE=off) run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck` で、hint 行は無い

  Scenario: feature-flag_env が無いと元の実行の状態を読む前に終了コード 2 で止める
    Given RELAY_GATE_CONFIG_DIR=/etc/relay-gate で /etc/relay-gate/feature-flag.env が存在せず、facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に slots.blue 節が無い(事前検証まで進めば終了コード 3 になる元 run)
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role blue` を実行する
    Then 終了コード 2 で stderr は `error: config file not found path: /etc/relay-gate/feature-flag.env` の 1 行だけである(`error: source run is not rerunnable ...` は出ない。契約 background-rerun.sh の feature_flag_reading.order)

  Scenario: feature-flag_env の検査を通った後に事前検証で拒否する
    Given /etc/relay-gate/feature-flag.env は RAPID_CROSSCHECK_MODE=off と BLUE_RUNNER=/opt/relay-gate/runners/no-such-runner.sh(実体は無い)の 2 行だけで、facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に slots.blue 節が無い
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role blue` を実行する
    Then 終了コード 3 で stderr の 1 行目が `error: source run is not rerunnable run_id=20260830T113000-JOB001-3f9a1c2e role=blue mode=off status=-` である(runner の実体が無いことを理由にした error 行は出ない)

  Scenario: rapid-crosscheck のリランは runner のキーが無い設定でも事前検証へ進む
    Given RELAY_GATE_CONFIG_DIR=/etc/relay-gate で、/etc/relay-gate/feature-flag.env は RAPID_CROSSCHECK_MODE=background の 1 行だけ、/etc/relay-gate/rapid-crosscheck.env は RAPID_DB_CONN_REF=mgmt-db を持ち、rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=CLAIMED がある
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を実行する
    Then 終了コード 3 で stderr の 1 行目が `error: source request is not rerunnable run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck status=CLAIMED` である(`error: option required option=...` は出ない)

  Scenario: rapid-crosscheck_env が無いと元の実行の状態を読む前に終了コード 2 で止める
    Given RELAY_GATE_CONFIG_DIR=/etc/relay-gate で、/etc/relay-gate/feature-flag.env は RAPID_CROSSCHECK_MODE=background、GREEN_RUNNER=/opt/relay-gate/runners/standard-runner.sh、RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh の 3 行で、/etc/relay-gate/rapid-crosscheck.env は存在しない
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の green.mode が background で、green/ に started-at.txt だけがあり exitcode.txt も aborted.txt も無い(事前検証まで進めば終了コード 3 になる RUNNING の元 run)
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 2 で stderr は `error: config file not found path: /etc/relay-gate/rapid-crosscheck.env` の 1 行だけである(`error: source run is not rerunnable ...` は出ない。契約 background-rerun.sh の feature_flag_reading.order)
    And 管理 DB への接続は行われず、新しい run_id は発行されない

  Scenario: rapid-crosscheck_env に RAPID_DB_CONN_REF が無い rapid-crosscheck のリランは依頼を探す前に終了コード 2 で止める
    Given RELAY_GATE_CONFIG_DIR=/etc/relay-gate で、/etc/relay-gate/feature-flag.env は RAPID_CROSSCHECK_MODE=background の 1 行だけ、/etc/relay-gate/rapid-crosscheck.env に RAPID_DB_CONN_REF の行は無い
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role rapid-crosscheck` を実行する
    Then 終了コード 2 で stderr は `error: option required option=RAPID_DB_CONN_REF path: /etc/relay-gate/rapid-crosscheck.env` の 1 行だけである(`error: source request ...` は出ず、管理 DB への接続は行われない)

  Scenario: --role 欠落は終了コード 2
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e` を実行する
    Then 終了コード 2 で stderr に `error: option required option=--role` が出る

  Scenario: execution-spec.json が壊れている場合は終了コード 6
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json が存在するが JSON として不正である
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 6 で stderr に `error: execution-spec is not readable run_id=20260830T113000-JOB001-3f9a1c2e path: /var/relay-gate/facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json` が出る
