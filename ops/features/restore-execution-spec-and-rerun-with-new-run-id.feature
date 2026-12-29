# source: docs/specs/latest/実行復旧業務/background 側リランフロー/元の execution-spec.json から復元して新しい run_id で起動する/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 元の execution-spec.json から復元して新しい run_id で起動する - 実行監視・復旧ティア

  Scenario: 復元した spec で runner を起動し管理レコードを RUNNING にする
    Given 事前検証を通過した source_run_id=20260830T113000-JOB001-3f9a1c2e role=green(RAPID_CROSSCHECK_MODE=background)がある
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 0 で stdout の 6 行目が `run_id=` で始まり 7 行目が `parent_run_id=20260830T113000-JOB001-3f9a1c2e` である
    And parallel_runs(新 run_id).status=RUNNING かつ parent_run_id=20260830T113000-JOB001-3f9a1c2e、slot_executions(新 run_id, green).status=RUNNING mode=background で pid が stdout の `pid=` の値と一致する
    And 実行ログ上で slot_executions INSERT が runner 起動より前に記録されている
    And green runner のコマンドラインに `--mode background --execution-spec /var/relay-gate/facade/{新 run_id}/execution-spec.json` が含まれ `--` 以降の引数は無い
    And green runner の環境変数に RELAY_GATE_CONFIG_DIR / RELAY_GATE_ARTIFACT_ROOT / RELAY_GATE_LOG_DIR / RAPID_CROSSCHECK_MODE=background / RAPID_CROSSCHECK_RUNNER(feature-flag.env の値)があり、GREEN_IMPL は無い

  Scenario: RAPID_CROSSCHECK_MODE=off では runner に RAPID_CROSSCHECK_RUNNER を渡さず管理 DB にも触れない
    Given RAPID_CROSSCHECK_MODE=off で事前検証を通過した source_run_id=20260830T113000-JOB001-3f9a1c2e role=green がある
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 0 で green runner の環境変数に RAPID_CROSSCHECK_MODE=off があり RAPID_CROSSCHECK_RUNNER / GREEN_IMPL は無く、管理 DB への接続は行われない

  Scenario: 新 execution-spec.json は run_id / parent_run_id / restored_at 以外が元と同一
    Given 元 spec の job_id=JOB001 params=["20260830"] slots.green.host=app-host-01 user=batch work_dir=/opt/app fixed_params=["--mode","daily"] hang_detect_limit_minutes=60 map_version=v1 impl_version=v1.2.0 である
    When リランを実行する
    Then 新 spec の job_id=JOB001 params=["20260830"] slots.green.host=app-host-01 user=batch work_dir=/opt/app fixed_params=["--mode","daily"] hang_detect_limit_minutes=60 map_version=v1 impl_version=v1.2.0 かつ run_id が新 run_id、parent_run_id が元 run_id、restored_at が復元日時である(feature-flag.env の GREEN_IMPL が変わっていても新 spec の impl_version は元の値のまま)

  Scenario: 同じ元 run を 2 回リランすると別の run_id で 2 つの run ができる
    Given source_run_id=20260830T113000-JOB001-3f9a1c2e role=green のリランを 1 回実行し新 run_id R2 を得た(R2 は完了済み)
    When 再度 `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then R2 と異なる run_id R3 が発行され parallel_runs(R3).parent_run_id=20260830T113000-JOB001-3f9a1c2e である

  Scenario: background-rerun_sh は相対パスの runner を設定ファイルのあるディレクトリ基準で起動する
    Given 事前検証を通過した source_run_id=20260830T113000-JOB001-3f9a1c2e role=green(RAPID_CROSSCHECK_MODE=background)がある
    And RELAY_GATE_CONFIG_DIR は末尾に `/` の無い絶対パスで、feature-flag.env の GREEN_RUNNER=./green-runner.sh、RAPID_CROSSCHECK_RUNNER=./rapid-crosscheck-runner.sh、RAPID_CROSSCHECK_WORKER=./rapid-crosscheck-worker.sh である
    And RELAY_GATE_CONFIG_DIR のディレクトリに、起動引数と環境変数を記録する実行可能なスタブ green-runner.sh と、実行可能な rapid-crosscheck-runner.sh / rapid-crosscheck-worker.sh がある(feature flag の検証も通る設定の例。background-rerun.sh は検証を通る状態を要求しない)
    And 作業ディレクトリにするディレクトリ work(RELAY_GATE_CONFIG_DIR とは別)に、起動されたら記録を残す別の実行可能な green-runner.sh がある
    When work を作業ディレクトリにして `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 0 で、RELAY_GATE_CONFIG_DIR のスタブ green-runner.sh が 1 回起動され、work の green-runner.sh は起動されていない
    And スタブが記録した環境変数 RAPID_CROSSCHECK_RUNNER は "<RELAY_GATE_CONFIG_DIR>/./rapid-crosscheck-runner.sh" である(契約 config_files.feature-flag.env.runner_path_resolution)

  Scenario: runner 起動失敗時は起動前に INSERT した slot_executions を FAILED に閉じる
    Given RAPID_CROSSCHECK_MODE=background で GREEN_RUNNER が指すファイルに実行権限が無い
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 6 で stderr に `error: runner failed to start run_id=` で始まる 1 行が出る
    And slot_executions(新 run_id, green) は pid=NULL status=FAILED で completed_at が設定され、parallel_runs(新 run_id).status=STARTED のままである

  Scenario: 実体が無い runner は起動の前に検査せず起動を試みて終了コード 6 になる
    Given RELAY_GATE_CONFIG_DIR=/etc/relay-gate、RELAY_GATE_ARTIFACT_ROOT=/var/relay-gate で、事前検証を通過する source_run_id=20260830T113000-JOB001-3f9a1c2e role=green がある
    And /etc/relay-gate/feature-flag.env は RAPID_CROSSCHECK_MODE=background、GREEN_RUNNER=./missing-runner.sh、RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh で、/etc/relay-gate/missing-runner.sh は存在しない
    And /etc/relay-gate/rapid-crosscheck.env は RAPID_DB_CONN_REF=mgmt-db を持ち、管理 DB が起動している
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コードは 6 で(2 ではない)、stderr は `error: runner failed to start run_id={新 run_id} role=green runner=/etc/relay-gate/./missing-runner.sh` の 1 行だけである({新 run_id} は `^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$` に一致)
    And /var/relay-gate/facade/{新 run_id}/execution-spec.json があり、/var/relay-gate/facade/{新 run_id}/green/ に started-at.txt、0 バイトの stdout.log、stderr と同じ error 行の stderr.log、中身が 6 の exitcode.txt がある
    And slot_executions(新 run_id, green) は pid=NULL status=FAILED、parallel_runs(新 run_id).status=STARTED のままである

  Scenario: 解決後のパスがディレクトリの runner は起動の失敗として終了コード 6 になる
    Given RELAY_GATE_CONFIG_DIR=/etc/relay-gate、RELAY_GATE_ARTIFACT_ROOT=/var/relay-gate で、事前検証を通過する source_run_id=20260830T113000-JOB001-3f9a1c2e role=green がある
    And /etc/relay-gate/feature-flag.env は RAPID_CROSSCHECK_MODE=off と GREEN_RUNNER=/opt/relay-gate/runners の 2 行で、/opt/relay-gate/runners はディレクトリである
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コードは 6 で、stderr は `error: runner failed to start run_id={新 run_id} role=green runner=/opt/relay-gate/runners` の 1 行だけである({新 run_id} は `^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$` に一致)
    And stdout は 0 行である(`pid=` の行は出ない)
    And /var/relay-gate/facade/{新 run_id}/execution-spec.json があり、/var/relay-gate/facade/{新 run_id}/green/ に started-at.txt、0 バイトの stdout.log、stderr と同じ error 行の stderr.log、中身が 6 の exitcode.txt がある

  Scenario: 動き出した runner がすぐ非 0 で終わっても起動の失敗に数えず終了コード 0 で終わる
    Given RELAY_GATE_CONFIG_DIR=/etc/relay-gate、RELAY_GATE_ARTIFACT_ROOT=/var/relay-gate で、事前検証を通過する source_run_id=20260830T113000-JOB001-3f9a1c2e role=green がある
    And /etc/relay-gate/feature-flag.env は RAPID_CROSSCHECK_MODE=off と GREEN_RUNNER=<スタブ runner> の 2 行である
    And スタブ runner は実行可能で、起動されるとすぐに /var/relay-gate/facade/<渡された --run-id>/green/ へ started-at.txt、0 バイトの stdout.log、"stub failed" の 1 行の stderr.log、中身が 2 の exitcode.txt を書いて終了コード 2 で終了する
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 0 で、stderr に `error: runner failed to start` で始まる行は出ず、stdout の 3 行目が `pid=` で始まり 6 行目が `run_id=` で始まる
    And スタブ runner の終了後、/var/relay-gate/facade/{新 run_id}/green/exitcode.txt の中身は 2、stderr.log は "stub failed" の 1 行のままである(background-rerun.sh は runner の書いた Runner Result を上書きしない)

  Scenario: リラン対象でない slot の runner と速報クロスチェック worker に不備があっても green のリランは成功する
    Given RELAY_GATE_CONFIG_DIR=/etc/relay-gate で、事前検証を通過する source_run_id=20260830T113000-JOB001-3f9a1c2e role=green がある
    And /etc/relay-gate/feature-flag.env の行は次の 6 行だけである: RAPID_CROSSCHECK_MODE=background、GREEN_RUNNER=/opt/relay-gate/runners/green-runner.sh(起動引数と環境変数を記録する実行可能なスタブ)、RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh、BLUE_RUNNER=/opt/relay-gate/runners/no-such-runner.sh(実体は無い)、UNKNOWN_KEY=1、FINAL_POLL_LIMIT_SEC=60
    And RAPID_CROSSCHECK_WORKER / BLUE_MODE / GREEN_MODE / BLUE_IMPL / GREEN_IMPL のキーは無い
    And /etc/relay-gate/rapid-crosscheck.env は RAPID_DB_CONN_REF=mgmt-db を持ち、管理 DB が起動している
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 0 で stdout の 6 行目が `run_id=` で始まり、スタブ green-runner.sh が 1 回起動されている
    And stderr は 0 行である(`warn: unknown key` も `error: final crosscheck key is not allowed` も `error: file not executable` も `error: option required` も出ない)
    And スタブが記録した環境変数に BLUE_RUNNER / UNKNOWN_KEY / FINAL_POLL_LIMIT_SEC / GREEN_JOB_MAP_CSV は無い

  Scenario Outline: リラン対象 role の runner のキーが無い設定は元の実行の状態を読む前に終了コード 2 で止める
    Given RELAY_GATE_CONFIG_DIR=/etc/relay-gate、RELAY_GATE_ARTIFACT_ROOT=/var/relay-gate で、/var/relay-gate/facade/20260830T113000-JOB001-3f9a1c2e/ ディレクトリは存在しない
    And /etc/relay-gate/feature-flag.env は、RAPID_CROSSCHECK_MODE=off と BLUE_RUNNER=/opt/relay-gate/runners/blue-runner.sh の 2 行に、<line> を加えた内容である(「(行なし)」は何も加えない)
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 2 で stderr は `error: option required option=GREEN_RUNNER path: /etc/relay-gate/feature-flag.env` の 1 行だけである(`error: execution-spec not found` は出ない)
    And /var/relay-gate/facade/ の下に新しいディレクトリは作られず、runner は起動されない

    Examples:
      | line           | note         |
      | (行なし)     | キーが無い   |
      | GREEN_RUNNER=  | 値が空       |

  Scenario: 違反が 2 つある設定では RAPID_CROSSCHECK_MODE の違反だけを出す
    Given RELAY_GATE_CONFIG_DIR=/etc/relay-gate で、/etc/relay-gate/feature-flag.env は RAPID_CROSSCHECK_MODE=maybe を持ち、GREEN_RUNNER と RAPID_CROSSCHECK_RUNNER のキーが無い
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 2 で stderr は `error: invalid value key=RAPID_CROSSCHECK_MODE value=maybe` と `hint: use foreground, background or off` の 2 行だけである(`error: option required option=GREEN_RUNNER ...` は出ない。契約 background-rerun.sh の feature_flag_reading.first_violation)

  Scenario: 管理 DB INSERT 失敗は終了コード 6 で runner を起動しない
    Given RAPID_CROSSCHECK_MODE=background で管理 DB が接続を拒否する
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を実行する
    Then 終了コード 6 で stderr に `error: management db insert failed` で始まる 1 行が出て、新しい成果物ディレクトリは作成されず runner も起動されない
