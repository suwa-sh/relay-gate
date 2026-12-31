# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/spec.md#E2E完了条件(BDD)
# 転写: 正常系・異常系の 2 ブロックを意訳せず結合(S2 test-scaffold 初回生成。uc_id=5ebe8db7)
# 写していない Scenario(仕様にあり、この段では未実装):
#   - 実行中に置き場へ書けなくなっても本番の終了コードを返す(SPEC-003-01)(見回り(hang-detector.sh)と異常の一覧(list-anomalies.sh)を作る段で写す)
Feature: 実装スクリプトを実行して Runner Result を出力する

  Scenario: 実行終了後に 3 ファイルが揃う(SPEC-003-01)
    Given green のジョブマップが host=host-green-01 user=batch script=/opt/app/bin/job001.sh work_dir=/var/app/work を解決する
    And job001.sh は stdout に "done" を出し終了コード 0 で終了する
    When facade が green runner を --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background で起動し実行が終了する
    Then facade/20260830T113000-JOB001-3f9a1c2e/green/ に stdout.log stderr.log exitcode.txt が揃う
    And stdout.log の内容は "done"、exitcode.txt の内容は "0" の 1 行である
    And slot 実行は SUCCEEDED である

  Scenario: runner の終了コードは exitcode.txt と一致する(SPEC-003-01)
    Given job001.sh は終了コード 4 で終了する
    When green runner が実行を終える
    Then exitcode.txt の内容は "4" であり runner プロセスの終了コードも 4 である
    And slot 実行は FAILED である

  Scenario: 起動時に started-at.txt を出力する(SPEC-003-01)
    Given job001.sh は 120 秒かかる
    When green runner を --mode background で起動して 5 秒後に確認する
    Then facade/<run_id>/green/started-at.txt が存在し UTC ISO 8601(例 2026-08-30T11:30:05Z)の 1 行である
    And exitcode.txt はまだ存在しない

  Scenario: background でも同じ 3 ファイルを残す(SPEC-003-04)
    Given feature flag に GREEN_MODE=background がある
    When green の実行が終了する
    Then facade/<run_id>/green/ に stdout.log stderr.log exitcode.txt が残る

  Scenario: 空白を含む引数を 1 引数として実装へ渡す
    Given fixed_params=["p2 p3"] params=["a"] である
    And job001.sh は受け取った引数の個数と各値を stdout に出す
    When green runner が実行を終える
    Then stdout.log に "argc=2" と "p2 p3" と "a" が含まれる

  Scenario: 復元起動はジョブマップを再解決しない(SPEC-009-02)
    Given 元の execution-spec.json の slots.green が host=host-green-01 script=/opt/app/bin/job001.sh を持つ
    And 現在の green-job-map.csv は JOB001 を host=host-green-02 に変更済みである
    When green runner を --execution-spec facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json 付きで起動する
    Then SSH 接続先は host-green-01 であり、実行ログに "job map resolved" は出ない

  Scenario: ローカル実行の slot は SSH せず runner のプロセスユーザーで実行する(SPEC-004-04)
    Given blue-job-map.csv に host と user の列が無く、JOB001 行が work_dir=/var/app/work script=/opt/app/bin/job001.sh である
    When facade が blue runner を --role blue --mode foreground で起動し実行が終了する
    Then ssh コマンドは実行されず、job001.sh は runner と同じ OS ユーザーで /var/app/work を作業ディレクトリとして実行される(stdin は /dev/null)
    And facade/<run_id>/blue/ に stdout.log stderr.log exitcode.txt が揃う
    And 実行ログに "INFO local exec started run_id=<run_id> role=blue work_dir=/var/app/work script=/opt/app/bin/job001.sh" と "INFO local exec finished run_id=<run_id> role=blue exit_code=0" が出る

  Scenario: 標準の slot runner を割り当てた slot でローカル実行の行と SSH 実行の行をそれぞれ実行し 3 ファイルを揃える
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=v1 GREEN_IMPL=v2 BLUE_RUNNER=/opt/relay-gate/runners/standard-runner.sh GREEN_RUNNER=/opt/relay-gate/runners/standard-runner.sh が定義されている
    And blue のジョブマップの JOB001 行は host と user が両方空で work_dir=/var/app/work script=/opt/app/bin/job001.sh である
    And green のジョブマップの JOB001 行は host=host-green-01 user=batch work_dir=/var/app/work script=/opt/app/bin/job001.sh である
    And どちらの job001.sh も終了コード 0 で終了する
    When ジョブスケジューラが relay-gate.sh JOB001 を実行し、両 slot の実行が終了する
    Then blue の job001.sh は ssh を使わず facade と同じホストで実行され、facade/<run_id>/blue/ に stdout.log stderr.log exitcode.txt が揃う
    And execution-spec.json の slots.blue.host と slots.blue.user は null である
    And green の job001.sh は batch@host-green-01 へ契約の起動形(`-n` と `BatchMode=yes` を含む)で SSH 実行され、facade/<run_id>/green/ に stdout.log stderr.log exitcode.txt が揃う
    And execution-spec.json の slots.green.host は "host-green-01"、slots.green.user は "batch" である

  Scenario: RAPID_CROSSCHECK_MODE=off では管理 DB に触れず完了通知も送らない(SPEC-005-04)
    Given feature flag に RAPID_CROSSCHECK_MODE=off があり、管理 DB の接続設定が存在しない
    When green runner が --mode background で実行を終える
    Then 3 ファイルは揃い、管理 DB への接続は発生せず、速報クロスチェック runner は起動されない

  Scenario: RAPID_CROSSCHECK_MODE=foreground でも background と同じく slot_executions を更新し完了通知を送る(SPEC-005-04)
    Given feature flag に RAPID_CROSSCHECK_MODE=foreground RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh がある
    When green runner が --mode background で終了コード 0 で実行を終える
    Then slot_executions の該当行は status=SUCCEEDED であり、/opt/relay-gate/rapid-crosscheck-runner.sh に green-completed が送られる

  Scenario: background slot をリランした run は slot の終端時に parallel_run を COMPLETED にする(SPEC-011-06)
    Given background-rerun.sh --role green が run_id=20260830T150000-JOB001-9b8c7d6e の parallel_run を parent_run_id=20260830T113000-JOB001-3f9a1c2e で作成し RUNNING にした
    And その execution-spec.json の parent_run_id は非 null で slots.green.mode は background、RAPID_CROSSCHECK_MODE=background である
    When green runner が --execution-spec 付きで実行を終え exitcode.txt を公開する
    Then parallel_runs の run_id=20260830T150000-JOB001-9b8c7d6e の行は status=COMPLETED で completed_at が設定されている
    And 実行ログに "parallel_run status changed from=RUNNING to=COMPLETED run_id=20260830T150000-JOB001-9b8c7d6e" が出る

  Scenario: 同じジョブが重なればどちらも動く(SPEC-017-01)
    Given relay-gate.sh JOB001 20260830 の foreground の実装が実行中である
    When relay-gate.sh JOB001 20260830 をもう一度実行する
    Then 2 つ目の実装も起動され、それぞれの run_id の成果物が残り、それぞれの終了コードが返る

  Scenario: SSH 失敗でも 3 ファイルを揃える(SPEC-003-02)
    Given green のジョブマップが host=host-unreachable user=batch を解決する
    When green runner が起動し SSH 接続に失敗する
    Then facade/<run_id>/green/ に stdout.log(空) stderr.log exitcode.txt が揃う
    And exitcode.txt の内容は "6" であり runner の終了コードも 6 である
    And stderr.log に "error: ssh failed host=host-unreachable user=batch exit_code=6" が含まれる
    And slot 実行は FAILED である

  Scenario: 実行中に SSH が切れたら結果不明で終える(SPEC-003-02)
    Given blue は foreground で、SSH 先の実装は 60 秒後に終了コード 0 で終わる
    When 起動の 10 秒後に接続が切れる
    Then runner はつなぎ直さずに終わり、exitcode.txt の内容は "6"、outcome.txt の内容は "result-unknown" で、stderr.log の末尾に "warn: output may be incomplete after ssh disconnect" がある
    And SSH 先で実装は最後まで 1 回だけ動き、接続先の記録の exitcode は 0 である

  Scenario: 置き場に書けないときは出力をそのまま流す(SPEC-003-01)
    Given RELAY_GATE_ARTIFACT_ROOT に書き込めず、blue の実装は標準出力に "done" を書いて終了コード 4 で終わる
    When relay-gate.sh JOB001 を実行する
    Then 標準出力は "done"、終了コードは 4 で、標準エラーに "warn: artifact root is not writable; foreground runs without records" で始まる行が 1 行出る
    And run ディレクトリは作られず、green は起動されない

  Scenario: 書き込み途中の確定名ファイルは存在しない(SPEC-003-03)
    Given job001.sh が stdout へ 10 MB を出力し続けている
    When 実行中に成果物ディレクトリを確認する
    Then stdout.log.tmp は存在してもよいが stdout.log と exitcode.txt は存在しない
    And 実行終了後に .tmp サフィックスのファイルは残らない

  Scenario: 中止後に実装が終了した場合は exitcode.txt を優先して状態を導出する(SPEC-010-01)
    Given green(background)の実行中に abort-green.sh が facade/<run_id>/green/aborted.txt を書いた
    And 実装プロセスはその後も継続し終了コード 0 で終了した
    When green runner が exitcode.txt を公開する
    Then 成果物ディレクトリに aborted.txt と exitcode.txt の両方があり、状態導出規則は exitcode.txt を優先して SUCCEEDED と判定する
    And RAPID_CROSSCHECK_MODE=background のとき slot_executions の条件付き UPDATE(status='RUNNING')は 0 件となり、実行ログに "WARN management db not updated run_id=<run_id> role=green" を残して終了コードは 0 のままである

  Scenario: 中止済み slot で runner が再起動されても実装を再実行しない(SPEC-010-01)
    Given facade/<run_id>/green/ に aborted.txt があり exitcode.txt が無い
    When 同じ run_id / role で green runner が再起動される
    Then 実装は実行されず、exitcode.txt は書かれない
    And 実行ログに "WARN slot already aborted run_id=<run_id> role=green" を残して終了コード 6 で終了する

  Scenario: 結果不明の後の起動を止めない(SPEC-017-01)
    Given JOB001 と引数 20260830 の前の foreground の実行が結果不明で終わり、SSH 先の実装はまだ動いている
    When relay-gate.sh JOB001 20260830 をもう一度実行する
    Then 実装が起動され、終了コードは新しい実装の終了コードである

  Scenario: 通信が黙って途切れても気づいて結果不明で終える
    Given blue は foreground で、SSH 先の実装は 10 分後に終わる
    When 起動の 10 秒後に、切断の知らせが届かないまま通信が途切れる
    Then runner は約 60 秒で切断とみなし、outcome.txt の内容は "result-unknown"、終了コードは 6 である

  Scenario: SSH 先の実装を止めて停止を確かめる
    Given blue は foreground で、SSH 先で実装とその子プロセスが実行中である
    When relay-gate.sh に TERM を送る
    Then SSH 先の実装のプロセスグループが消え、aborted.txt が公開され、終了コードは 6 である
