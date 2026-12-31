# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/tier-facade.md#ティア完了条件(BDD)
# 転写: gherkin ブロックを意訳せず転写(S2 test-scaffold 初回生成。uc_id=43850d68。2026-12-15 の仕様の反映後に scoped 再実行で再転写)
Feature: execution-spec.json を確定保存する - facade / slot runner ティア

  Scenario: save_slot_spec_once はファイルが無ければ run 単位キーと自 slot 節で新規作成する
    Given RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB001-3f9a1c2e/ が空である
    And RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB001 の行(hang_detect_limit_minutes=60)がある
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background -- 20260830` を環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=green-1.4.0 で保存フェーズまで実行する
    Then execution-spec.json が存在し、.tmp と .lock は存在しない
    And JSON の run_id は "20260830T113000-JOB001-3f9a1c2e"、parent_run_id は null、params は ["20260830"]、rapid_crosscheck_mode は "off" である
    And slots.green.mode は "background"、slots.green.hang_detect_limit_minutes は 60、slots.green.impl_version は "green-1.4.0" であり、slots.blue は無い

  Scenario: save_slot_spec_once はローカル実行と任意列なしを null で保存する
    Given RELAY_GATE_CONFIG_DIR/blue-job-map.csv のヘッダーが "job_id,work_dir,script,fixed_params,hang_detect_limit_minutes" で JOB001 の行がある
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` を環境変数 RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.9.1 で保存フェーズまで実行する
    Then slots.blue.host / user / credential_ref / map_version は JSON の null であり、slots.blue.impl_version は "blue-2.9.1" である

  Scenario: 保存フェーズは自 slot の *_IMPL が無ければ exitcode.txt=2 で終了する
    Given 正しいジョブマップがある
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を GREEN_IMPL 未設定で保存フェーズまで実行する
    Then 終了コード 2 で終了し、stderr.log に "error: option required option=GREEN_IMPL" が含まれ、execution-spec.json に slots.green は無い

  Scenario: save_slot_spec_once は既存ファイルに自 slot 節を追加し他 slot 節を変更しない
    Given execution-spec.json に slots.blue(host=host-blue-01)だけがある
    When green runner の保存フェーズを実行する
    Then slots.blue.host は host-blue-01 のままで、slots.green が追加されている
    And run_id / job_id / params は変わっていない

  Scenario: save_slot_spec_once は同 run 同 role で再起動しても節を増やさない
    Given execution-spec.json に slots.green(host=host-green-01)があり、green/ に exitcode.txt も aborted.txt もまだ無い
    And ジョブマップの host を host-green-02 に変更した
    When 同じ run_id で green runner の保存フェーズを実行する
    Then 終了コード 0 で、slots.green.host は host-green-01 のままで slots.green は 1 つだけである
    And 実行ログに "INFO execution-spec slot already exists run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出る

  Scenario: save_slot_spec_once は blue と green の同時保存で両節を揃える
    Given 空の run ディレクトリがある
    When blue runner と green runner の保存フェーズを同時に起動する
    Then 両方が終了コード 0 で終了し、execution-spec.json に slots.blue と slots.green が両方あり lock は残っていない

  Scenario: save_slot_spec_once は credential_ref に参照名だけを書く
    Given ジョブマップの credential_ref が ssh-key-green である
    When 保存フェーズを実行する
    Then slots.green.credential_ref は "ssh-key-green" であり、ファイル全体に "/home/" や "BEGIN" を含む文字列は無い

  Scenario: save_slot_spec_once は形式に合わない credential_ref も加工せずに転記する
    Given ジョブマップの credential_ref が /home/batch/.ssh/id_green である(ジョブマップの検証では warn して受理される値)
    And 実行環境に SSH 秘密鍵 /home/batch/.ssh/id_green が存在する
    When 保存フェーズを実行する
    Then slots.green.credential_ref は "/home/batch/.ssh/id_green" であり、鍵ファイルの内容はファイル全体のどこにも含まれない

  Scenario: 保存フェーズは --execution-spec 指定時に何も書かない
    Given execution-spec.json が 2026-08-30T11:30:01(TZ=UTC 前提)の更新日時で存在する
    When `<runner> --run-id 20260830T150000-JOB001-9b8c7d6e --job-id JOB001 --role green --mode background --execution-spec <path>` を保存フェーズまで実行する
    Then execution-spec.json の更新日時は変わらない

  Scenario: save_slot_spec_once は 60 秒より古い lock を強制取得する
    Given run ディレクトリに mtime が 120 秒前の execution-spec.lock がある
    When green runner の保存フェーズを実行する
    Then 終了コード 0 で保存が完了し、実行ログに "WARN stale execution-spec lock reclaimed run_id=<run_id> age_seconds=120" が出る

  Scenario: 保存フェーズは書き込み失敗で終了コード 6 と 3 ファイルを出す
    Given facade/<run_id>/ が読み取り専用である
    When 保存フェーズを実行する
    Then 終了コード 6 で終了し、実行ログに "ERROR execution-spec write failed" が出る

  Scenario Outline: 保存フェーズは RAPID_CROSSCHECK_MODE が届かないとき exitcode.txt=2 で終了し execution-spec.json を作らない
    Given RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB001-3f9a1c2e/ が空で、正しいジョブマップがある
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を GREEN_IMPL=green-1.4.0 と RAPID_CROSSCHECK_MODE <状態> で保存フェーズまで実行する(facade.sh を介さない起動)
    Then 終了コード 2 で終了し、green/ に stdout.log / stderr.log / exitcode.txt が揃い、exitcode.txt は "2" の 1 行である
    And stderr.log は "error: option required option=RAPID_CROSSCHECK_MODE" の 1 行で、"hint:" で始まる行は無い
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json は存在しない

    Examples:
      | 状態 |
      | 未設定 |
      | 空文字 |

  Scenario: 保存フェーズは RAPID_CROSSCHECK_MODE が範囲外なら exitcode.txt=2 で終了し既存のファイルを変えない
    Given execution-spec.json に slots.blue だけがある(rapid_crosscheck_mode=background)
    When green runner の保存フェーズを GREEN_IMPL=green-1.4.0 RAPID_CROSSCHECK_MODE=maybe で実行する(facade.sh を介さない起動)
    Then 終了コード 2 で終了し、exitcode.txt は "2" の 1 行である
    And stderr.log は "error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe" の 1 行で、"hint:" で始まる行は無い
    And execution-spec.json の内容は変わらず、slots.green は無い

  Scenario: 保存フェーズは自 slot の *_IMPL と RAPID_CROSSCHECK_MODE が両方欠けると *_IMPL の行だけを出す
    Given RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB001-3f9a1c2e/ が空で、正しいジョブマップがある
    When green runner の保存フェーズを GREEN_IMPL と RAPID_CROSSCHECK_MODE の両方が未設定で実行する
    Then 終了コード 2 で終了し、stderr.log は "error: option required option=GREEN_IMPL" の 1 行で、"RAPID_CROSSCHECK_MODE" を含む行は無い
    And exitcode.txt は "2" の 1 行で、facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json は存在しない

  Scenario: 保存フェーズは自 slot の節が既にある再起動でも RAPID_CROSSCHECK_MODE が範囲外なら終了コード 2 で終了する
    Given execution-spec.json に slots.green(host=host-green-01)があり、green/ に exitcode.txt も aborted.txt もまだ無い
    When 同じ run_id で green runner の保存フェーズを GREEN_IMPL=green-1.4.0 RAPID_CROSSCHECK_MODE=maybe で実行する
    Then 終了コード 2 で終了し、stderr.log は "error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe" の 1 行である
    And execution-spec.json の内容は変わらず、実行ログに "execution-spec slot already exists" は出ない

  Scenario: 自作の runner は解決と二重起動の判定の後に保存の入口を呼んで保存先を受け取る
    Given RELAY_GATE_CONFIG_DIR / RELAY_GATE_ARTIFACT_ROOT / RELAY_GATE_LOG_DIR と RAPID_CROSSCHECK_MODE=off GREEN_IMPL=green-1.4.0 を設定し、RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB001 の行(hang_detect_limit_minutes=60)がある
    And 自作の runner が EXIT の trap を設定してから lib/runner-resolve.sh を source し、`resolve_execution_target my-runner.sh 20260830T113000-JOB001-3f9a1c2e JOB001 green 20260830` と `runner_resolve_guard_existing_result 20260830T113000-JOB001-3f9a1c2e green` が戻り値 0 を返した
    When 続けて lib/runner-spec.sh を source し、`finalize_execution_spec my-runner.sh 20260830T113000-JOB001-3f9a1c2e JOB001 green background 20260830` を呼ぶ
    Then 戻り値は 0 で、RUNNER_SPEC_URI は <RELAY_GATE_ARTIFACT_ROOT>/facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json である
    And そのファイルの slots.green.mode は "background"、slots.green.hang_detect_limit_minutes は 60、params は ["20260830"] である(source しても EXECUTION_TARGET_* は消えていない)
    And source の前後で set のオプションと EXIT の trap は変わらず、source と関数の呼び出しでプロセスの stdout と stderr には何も出ていない

  Scenario: 保存の入口は保存しなかったとき RUNNER_SPEC_EXIT_CODE で終える値を知らせる
    Given 自作の runner が解決の入口と二重起動の判定を戻り値 0 で終え、GREEN_IMPL が未設定である
    When `finalize_execution_spec my-runner.sh 20260830T113000-JOB001-3f9a1c2e JOB001 green background` を呼ぶ
    Then 戻り値は 0 以外で、RUNNER_SPEC_EXIT_CODE は 2 である
    And green/exitcode.txt は "2" の 1 行で(関数が Runner Result を揃え済み)、execution-spec.json は存在しない

  Scenario: foreground の runner は実際の速報クロスチェックのモードを保存する
    Given 環境変数 RAPID_CROSSCHECK_MODE=off と RELAY_GATE_RECORD_CROSSCHECK_MODE=background が渡されている
    When foreground の runner が execution-spec.json を新しく作る
    Then rapid_crosscheck_mode は "background" である
