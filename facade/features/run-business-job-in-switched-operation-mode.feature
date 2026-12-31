# source: docs/specs/latest/適用構成業務/適用構成定義フロー/切り替えた運用モードで業務ジョブを実行する/tier-facade.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 切り替えた運用モードで業務ジョブを実行する - facade / slot runner ティア

  Scenario: facade_sh は同じ引数で feature flag だけを変えると応答元 slot が変わる
    Given スタブ runner が blue/stdout.log に "blue"、green/stdout.log に "green" を書き exitcode.txt に 0 を書く
    And feature-flag.env が BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.3.1 GREEN_IMPL=green-1.4.0(両 RUNNER はスタブ)である
    When `facade.sh JOB001` を実行する
    Then stdout は "blue" である
    When feature-flag.env を BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off に書き換えて `facade.sh JOB001` を実行する
    Then stdout は "green" であり、blue のスタブは起動されない

  Scenario: facade_sh は実行ログに operation_mode を記録する
    Given feature-flag.env が BLUE_MODE=background GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off である
    When `facade.sh JOB001` を実行する
    Then RELAY_GATE_LOG_DIR/facade.sh.log に "operation_mode=custom" と "blue_impl=" "green_impl=" を含む行が出る
    And feature-flag.env を RAPID_CROSSCHECK_MODE=background(管理 DB あり。RAPID_CROSSCHECK_RUNNER / RAPID_CROSSCHECK_WORKER を設定)にして実行すると "operation_mode=next_gen_parallel" が出る

  Scenario: facade_sh は誤った運用モード設定で業務ジョブを起動しない
    Given feature-flag.env が BLUE_MODE=foreground GREEN_MODE=foreground である
    When `facade.sh JOB001` を実行する
    Then 終了コード 2 で、blue / green のスタブはどちらも起動されない

  Scenario: relay-gate_sh は本番と検証を同じ run_id で別々に起動し、本番の終了コードをすぐに返す
    Given relay-gate.env に VERIFICATION=on があり、green のスタブは終わらない
    When `relay-gate.sh JOB001 20260830` を実行し、blue のスタブが 5 で終わる
    Then 終了コード 5 で 10 秒以内に終わり、blue と green の起動記録の --run-id は同じ値で、received.txt がある

  Scenario: relay-gate_sh は facade が強制終了されても本番の終わりを待つ
    Given relay-gate.env に LAUNCH_WITH=host があり、blue の実装は 30 秒後に 5 で終わる
    When `relay-gate.sh JOB001` を実行し、実装の実行中に facade.sh だけへ KILL を送る
    Then relay-gate.sh は実装が終わるまで待ち、終了コード 5 で終わる
    And 標準エラーに "error: relay interrupted; output is kept" を含む 1 行があり、received.txt がある

  Scenario: relay-gate_sh は待っても終了コードが分からなければ 6 で終わる
    Given relay-gate.env に LAUNCH_WITH=host があり、blue の実装が実行中である
    When facade.sh と runner と実装のすべてへ KILL を送る
    Then relay-gate.sh は終了コード 6 で終わり、標準エラーの最後の行は "relay-gate: status=error" で始まる

  Scenario: relay-gate_sh は LAUNCH_WITH が変わっても同じ引数で本体を呼ぶ
    Given relay-gate.env の LAUNCH_WITH を podman にし、podman をコンテナの引数を記録するスタブに置き換えた
    When `relay-gate.sh JOB001 20260830` を実行する
    Then コンテナの最初のプロセスは entrypoint.sh で、その引数の JOB_ID と PARAM は、LAUNCH_WITH=host のときに facade.sh へ渡る値と同一である
    And CONTAINER_ARGS_FILE の各行は、コンテナを作るコマンドの引数に 1 つずつ入っている

  Scenario: relay-gate_sh は検証を起動できなくても本番の結果を返す
    Given 検証の起動(コンテナでは、検証用のコンテナを作るコマンド)が失敗する
    When `relay-gate.sh JOB001` を実行し、blue のスタブが 0 で終わる
    Then 終了コード 0 で終わり、標準出力は blue のスタブの出力と同一である
