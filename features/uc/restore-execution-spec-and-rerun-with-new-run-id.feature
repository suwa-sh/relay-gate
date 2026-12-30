# source: docs/specs/latest/実行復旧業務/background 側リランフロー/元の execution-spec.json から復元して新しい run_id で起動する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 元の execution-spec.json から復元して新しい run_id で起動する

  Scenario: 完了済みの green をリランして新 run_id を得る(SPEC-009-01)
    Given RAPID_CROSSCHECK_MODE=background で run_id=20260830T113000-JOB001-3f9a1c2e(R1)の green が background で ABORTED(green/aborted.txt あり)であり facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json が存在する
    And feature-flag.env の GREEN_RUNNER=/opt/relay-gate/runners/green-runner.sh、RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh である
    When ジョブスケジューラが `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 終了コード 0 で stdout の最終 2 行が `run_id={新 run_id}` と `parent_run_id=20260830T113000-JOB001-3f9a1c2e` であり、{新 run_id} は正規表現 `^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$` に一致し 20260830T113000-JOB001-3f9a1c2e とは異なる
    And parallel_runs に run_id={新 run_id} parent_run_id=20260830T113000-JOB001-3f9a1c2e job_id=JOB001 status=RUNNING がある
    And slot_executions に run_id={新 run_id} slot=green mode=background status=RUNNING がある
    And facade/{新 run_id}/execution-spec.json の run_id が {新 run_id}、parent_run_id が 20260830T113000-JOB001-3f9a1c2e で、run_id / parent_run_id / restored_at 以外(job_id / params / slots.green.host / user / script / work_dir / fixed_params / map_version / impl_version / hang_detect_limit_minutes)が R1 の spec と同一である
    And green runner が `--execution-spec /var/relay-gate/facade/{新 run_id}/execution-spec.json --mode background` 付きで、環境変数 RAPID_CROSSCHECK_MODE=background と RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh を受け取って起動され(GREEN_IMPL は渡されない)、background-rerun.sh はその完了を待たずに終了している
    And その後 green runner が exitcode.txt を公開すると parallel_runs の run_id={新 run_id} の status が COMPLETED になる(他 UC「実装スクリプトを実行して Runner Result を出力する」)

  Scenario: リランした green が成功すると blue の成功と合わせて速報比較依頼が作られる(SPEC-005-02)
    Given RAPID_CROSSCHECK_MODE=background で、R1 の blue は成功(rapid_runs の blue_status が SUCCEEDED)、green は失敗(exitcode.txt が 1)で終わっている
    When R1 の green をリランし、新しい run の green が成功する
    Then 新しい run の rapid_runs は、リランした時点で blue_status が SUCCEEDED、completion_status が ONE_COMPLETED である
    And 新しい run_id の速報比較依頼が REQUESTED で 1 件作られ、R1 の依頼は作られない

  Scenario: ジョブマップ変更後でも元の設定で起動する(SPEC-009-02)
    Given R1 の execution-spec.json の green の script が /opt/app/v1/batch.sh、map_version が v1 である
    And R1 の実行後に green slot ジョブマップの JOB001 行の script を /opt/app/v2/batch.sh、map_version を v2 に変更した
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 新 run の execution-spec.json の green の script は /opt/app/v1/batch.sh、map_version は v1 である
    And リモート実行ホストで /opt/app/v1/batch.sh が実行される

  Scenario: RAPID_CROSSCHECK_MODE=off では成果物だけで起動する
    Given RAPID_CROSSCHECK_MODE=off で R1 の execution-spec.json の green.mode が background、facade/R1/green/started-at.txt が存在し exitcode.txt が 6 である
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 終了コード 0 で新 run の execution-spec.json が作成され green runner が起動し、管理 DB への接続は行われない
    And 新 run の execution-spec.json の parent_run_id が 20260830T113000-JOB001-3f9a1c2e である
    And green runner に環境変数 RAPID_CROSSCHECK_MODE=off が渡され、RAPID_CROSSCHECK_RUNNER は渡されない

  Scenario: off で abort-blue により中止した run を成果物だけでリランできる(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=off で R1 の execution-spec.json の blue.mode が background、facade/R1/blue/ に started-at.txt と aborted.txt があり exitcode.txt は無い
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role blue` を起動する
    Then 終了コード 0 で stdout の最終 2 行が `run_id={新 run_id}` と `parent_run_id=20260830T113000-JOB001-3f9a1c2e` であり、blue runner が新 run の execution-spec.json で起動する
    And 管理 DB への接続は行われず、facade/{新 run_id}/blue/ に aborted.txt は無い

  Scenario: コンテナを使う設定では検証用のコンテナの中で runner を起動する(SPEC-015-01)
    Given background-rerun.sh と同じディレクトリの relay-gate.env が LAUNCH_WITH=podman、RELAY_GATE_IMAGE=registry.example/relay-gate:1.0、JOB_IMAGE=registry.example/job:1.0 で、RAPID_CROSSCHECK_MODE=off、R1 の green は exitcode.txt が 1 で終わっている
    When ホストで `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 終了コード 0 で stdout の最終 2 行が `run_id={新 run_id}` と `parent_run_id=20260830T113000-JOB001-3f9a1c2e` である
    And green runner は、業務処理のイメージに relay-gate のイメージを /opt/relay-gate へ読み取り専用で重ねたコンテナの中で、新 run の execution-spec.json を `--execution-spec` に受けて起動している
    And ホストの facade/{新 run_id}/green/ に started-at.txt / stdout.log / stderr.log / exitcode.txt が残り、runner が終わるとコンテナは消えている

  Scenario: runner 起動失敗時も成果物を残す
    Given RAPID_CROSSCHECK_MODE=background で GREEN_RUNNER が指すファイルに実行権限が無い
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 終了コード 6 で stderr に `error: runner failed to start run_id={新 run_id} role=green runner=/opt/relay-gate/runners/green-runner.sh` が出る({新 run_id} は `^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$` に一致)
    And facade/{新 run_id}/green/ に background-rerun の gateway が書いた started-at.txt / 空の stdout.log / 失敗理由の stderr.log があり、exitcode.txt の中身が 6 である
    And parallel_runs の run_id={新 run_id} は STARTED のまま、slot_executions の run_id={新 run_id} slot=green の行は pid が NULL で status=FAILED(ベストエフォート更新)である

  Scenario: runner の実体が無い設定は起動の前に止めず起動失敗として終了コード 6 で成果物を残す
    Given RAPID_CROSSCHECK_MODE=background で、/etc/relay-gate/feature-flag.env の GREEN_RUNNER=/opt/relay-gate/runners/missing-runner.sh が指すファイルは存在せず、RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh で、BLUE_RUNNER と RAPID_CROSSCHECK_WORKER のキーは無い
    And /etc/relay-gate/rapid-crosscheck.env は RAPID_DB_CONN_REF=mgmt-db を持ち、管理 DB が起動している
    And run_id=20260830T113000-JOB001-3f9a1c2e の green は background で FAILED(exitcode.txt あり)であり、リランの事前検証を通過する
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 終了コードは 6 で(feature flag の設定の誤りを表す 2 ではない)、stderr に `error: runner failed to start run_id={新 run_id} role=green runner=/opt/relay-gate/runners/missing-runner.sh` が出る({新 run_id} は `^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$` に一致)
    And /var/relay-gate/facade/{新 run_id}/execution-spec.json があり、/var/relay-gate/facade/{新 run_id}/green/ に started-at.txt / 空の stdout.log / stderr と同じ error 行の stderr.log があり、exitcode.txt の中身が 6 である
    And parallel_runs の run_id={新 run_id} は STARTED のまま、slot_executions の run_id={新 run_id} slot=green の行は pid が NULL で status=FAILED である

  Scenario: 成果物ルートに書き込めない
    Given RELAY_GATE_ARTIFACT_ROOT が書き込み不可である
    When `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role green` を起動する
    Then 終了コード 6 で stderr に `error: artifact dir is not writable path: /var/relay-gate/facade/{新 run_id}` が出る({新 run_id} は `^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$` に一致)
    And runner は起動されない

  Scenario: 前の検証側が失敗したときは前から順にリランする(SPEC-018-03)
    Given 前のジョブの検証側が失敗し、次のジョブの検証側がそのまま動いた
    When 前のジョブから順に検証側をリランする
    Then どちらの検証側も正常に終わる
