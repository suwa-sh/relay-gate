# source: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/比較ツールで日次全量比較を実行して結果を保存する/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 比較ツールで日次全量比較を実行して結果を保存する

  Scenario: exit_code=0 で SUCCEEDED になる(SPEC-006-02)
    Given final_crosscheck_requests に final_crosscheck_id=20260830T210000-final-7b2c9e1f status=REQUESTED requested_at=2026-08-30T21:00:00 の行がある(worker は自分がそのサイクルで claim した依頼だけを比較実行に進めるため、Given は REQUESTED に置き、claim → RUNNING → 終端までを 1 プロセスで検証する)
    And final-crosscheck.env の FINAL_COMPARE_COMMAND が終了コード 0、stdout "all 42 targets matched\n" を返す比較ツールを指す
    When final-crosscheck-worker.sh --once --worker-id final-worker-01 を実行する
    Then 該当行は status=SUCCEEDED worker_id=final-worker-01 exit_code=0 stdout="all 42 targets matched\n" stderr="" になり started_at と completed_at が設定される
    And worker は終了コード 0 で終了する

  Scenario: exit_code=3 で FAILED になる(SPEC-006-02)
    Given 同じ依頼が status=REQUESTED である
    And FINAL_COMPARE_COMMAND が終了コード 3、stdout "diff found: 12 rows\n"、stderr "warn: table T_ORDER differs\n" を返す比較ツールを指す
    When final-crosscheck-worker.sh --once --worker-id final-worker-01 を実行する
    Then 該当行は status=FAILED exit_code=3 stdout="diff found: 12 rows\n" stderr="warn: table T_ORDER differs\n" になる
    And worker は終了コード 0 で終了する

  Scenario: 依頼レコードと設定以外の入力を読まない(SPEC-006-02)
    Given 同じ依頼が status=REQUESTED である
    And final-crosscheck.env の FINAL_COMPARE_COMMAND が、起動時の引数を記録してから終了コード 0 で終わる比較ツールを指す
    When final-crosscheck-worker.sh --once --worker-id final-worker-01 を実行する
    Then 比較ツールは FINAL_COMPARE_COMMAND の文字列と完全一致する引数だけで起動され、ファイルパス(対象カタログのパスなど)は追加されない
    And worker は比較実行中に final_crosscheck_requests の該当行と final-crosscheck.env 以外のファイルを開かない

  Scenario: 起動コマンドは引数の並びに分けてそのまま渡し、シェルに解釈させない
    Given final-crosscheck.env の FINAL_COMPARE_COMMAND が `/opt/compare/final.sh --note a;b --glob *` で、/opt/compare/final.sh は受け取った引数を 1 行 1 引数で stdout に出して終了コード 0 を返す
    And 同じ依頼が status=REQUESTED である
    When final-crosscheck-worker.sh --once --worker-id final-worker-01 を実行する
    Then 比較ツールは `/opt/compare/final.sh`、`--note`、`a;b`、`--glob`、`*` をそれぞれ 1 引数として受け取る(空白区切りで引数の並びに分けただけで、`;` はコマンド区切りに解釈されず `*` はファイル名展開されない。argv 配列で起動し eval / bash -c / sh -c を使わない)
    And 依頼は status=SUCCEEDED exit_code=0 になる

  Scenario: 確報の起動コマンドが絶対パスで実行可能なら valid になる
    Given final-crosscheck.env の FINAL_COMPARE_COMMAND が "/opt/compare/final.sh --full" で、/opt/compare/final.sh が存在し実行可能である
    When validate-config.sh --final-crosscheck /etc/relay-gate/final-crosscheck.env を実行する
    Then 終了コード 0 で stdout に "config=final-crosscheck"、"command_path: /opt/compare/final.sh"、"status=valid" が出る
    And stderr に error 行は出ない(プレースホルダが 1 つも無くても違反にならない)

  Scenario: 起動失敗でも依頼を FAILED にする(SPEC-003-03)
    Given 同じ依頼が status=REQUESTED である
    And final-crosscheck.env の FINAL_COMPARE_COMMAND が存在しないパス /opt/compare/missing.sh を指す
    When final-crosscheck-worker.sh --once --worker-id final-worker-01 を実行する
    Then 該当行は status=FAILED exit_code=6 error_summary="launch failed" になる
    And stderr に "error: compare tool launch failed final_crosscheck_id=20260830T210000-final-7b2c9e1f command=/opt/compare/missing.sh" が含まれる
    And worker は終了コード 6 で終了する

  Scenario: 絶対パスでない起動コマンドは invalid になる
    Given final-crosscheck.env の FINAL_COMPARE_COMMAND が "compare-final.sh --full"(相対パス)である
    When validate-config.sh --final-crosscheck /etc/relay-gate/final-crosscheck.env を実行する
    Then 終了コード 2 で stderr に "error: path is not absolute key=FINAL_COMPARE_COMMAND path=compare-final.sh" が出る
    And stdout に "config=final-crosscheck"、"status=invalid"、"violations=1" が出る

  Scenario: lease 失効で別 worker に回収された依頼は RUNNING にしない
    Given final-worker-01 が該当依頼を claim した後、RUNNING 遷移前に lease が失効し、final-worker-02 の poll で該当行が status=CLAIMED worker_id=final-worker-02 に回収されている(usecase 単位で検証する: claim と RUNNING 遷移の間に回収 UPDATE を発行した DB 状態を用意する。abort-final-crosscheck.sh は RUNNING のみ中止できるため、CLAIMED の依頼が ABORTED になる経路は無い)
    When final-worker-01 が RUNNING への条件付き UPDATE(WHERE status='CLAIMED' AND worker_id='final-worker-01')を発行する
    Then 更新件数 0 のため比較ツールを起動せず、実行ログに "WARN request not claimable status changed final_crosscheck_id=20260830T210000-final-7b2c9e1f" を残す
    And 該当行は status=CLAIMED worker_id=final-worker-02 のままで、final-worker-01 は終了コード 0 で終了する

  Scenario: 比較中に ABORTED された依頼の終端 UPDATE は 0 件になる
    Given 同じ依頼が status=REQUESTED である
    And FINAL_COMPARE_COMMAND が起動後に停止シグナルを受けるまで待機するスタブを指す
    And final-crosscheck-worker.sh --once --worker-id final-worker-01 を起動し、該当行が status=RUNNING になった後に abort-final-crosscheck.sh --run-id 20260830T210000-final-7b2c9e1f --yes で status=ABORTED にする
    When スタブに停止シグナルを送り比較ツールが終了する
    Then 終端の条件付き UPDATE(WHERE status='RUNNING')は 0 件で、該当行は status=ABORTED exit_code=NULL のままである
    And 実行ログに "WARN request already terminal final_crosscheck_id=20260830T210000-final-7b2c9e1f status=ABORTED" が残り、worker は終了コード 0 で終了する
