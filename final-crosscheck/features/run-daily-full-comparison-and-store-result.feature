# source: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/比較ツールで日次全量比較を実行して結果を保存する/tier-final-crosscheck.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 比較ツールで日次全量比較を実行して結果を保存する - 確報クロスチェックティア

  Scenario: 比較 OK を SUCCEEDED として保存する
    Given final_crosscheck_requests に final_crosscheck_id=20260830T210000-final-7b2c9e1f status=REQUESTED requested_at=2026-08-30T21:00:00 がある(1 プロセスで claim → RUNNING → 終端まで検証する)
    And final-crosscheck.env の FINAL_COMPARE_COMMAND が /opt/compare/stub-ok.sh(終了コード 0、stdout "all 42 targets matched\n")を指す
    When `final-crosscheck-worker.sh --once --worker-id final-worker-01` を実行する
    Then 終了コード 0 で該当行は status=SUCCEEDED worker_id=final-worker-01 exit_code=0 stdout="all 42 targets matched\n" になり、started_at と completed_at が設定される
    And 成果物ディレクトリ(facade/<final_crosscheck_id>/)は作成されない

  Scenario: 比較 NG(3)を FAILED として保存し worker は 0 で終了する
    Given 同じ依頼が status=REQUESTED で、FINAL_COMPARE_COMMAND が終了コード 3 を返す
    When `final-crosscheck-worker.sh --once --worker-id final-worker-01` を実行する
    Then worker の終了コードは 0 で、該当行は status=FAILED exit_code=3 である

  Scenario: 比較ツールが実行できない
    Given 同じ依頼が status=REQUESTED で、FINAL_COMPARE_COMMAND が /opt/compare/missing.sh(存在しない)を指す
    When `final-crosscheck-worker.sh --once --worker-id final-worker-01` を実行する
    Then 終了コード 6 で stderr に "error: compare tool launch failed final_crosscheck_id=20260830T210000-final-7b2c9e1f command=/opt/compare/missing.sh" が出る
    And 該当行は status=FAILED exit_code=6 error_summary="launch failed" である(速報 worker と同じ値。契約 final-crosscheck-worker.sh stderr と同文)

  Scenario: 依頼レコードと設定以外の入力を読まない
    Given 同じ依頼が status=REQUESTED で、FINAL_COMPARE_COMMAND が起動時の引数を記録して終了コード 0 で終わる比較ツールを指す
    When `final-crosscheck-worker.sh --once --worker-id final-worker-01` を実行する
    Then 比較ツールは FINAL_COMPARE_COMMAND の文字列と完全一致する引数だけで起動され、ファイルパスは追加されない
    And worker は final_crosscheck_requests の該当行と final-crosscheck.env 以外のファイルを開かない

  Scenario: 比較中に ABORTED された依頼は終端 UPDATE 0 件で終了コード 0
    Given 同じ依頼が status=REQUESTED で、FINAL_COMPARE_COMMAND が停止シグナルを受けるまで待機するスタブを指す
    And `final-crosscheck-worker.sh --once --worker-id final-worker-01` を起動し、該当行が status=RUNNING になった後に `abort-final-crosscheck.sh --run-id 20260830T210000-final-7b2c9e1f --yes` で ABORTED にする
    When スタブに停止シグナルを送る
    Then worker は終了コード 0 で終了し、該当行は status=ABORTED exit_code=NULL のままである
    And 実行ログに "WARN request already terminal final_crosscheck_id=20260830T210000-final-7b2c9e1f status=ABORTED" が残る

  Scenario: 起動コマンドを引数の並びに分けてそのまま渡し、シェルに解釈させない
    Given 同じ依頼が status=REQUESTED で、FINAL_COMPARE_COMMAND が `/opt/compare/final.sh --note a;b --glob *` を指し、/opt/compare/final.sh は受け取った引数を 1 行 1 引数で stdout に出して終了コード 0 を返す
    When `final-crosscheck-worker.sh --once --worker-id final-worker-01` を実行する
    Then 比較ツールは `/opt/compare/final.sh`、`--note`、`a;b`、`--glob`、`*` をそれぞれ 1 引数として受け取り、`;` はコマンド区切りに解釈されず `*` はファイル名展開されない(argv 配列で起動し eval / bash -c / sh -c を使わない)
    And 該当行は status=SUCCEEDED exit_code=0 になる

  Scenario: 確報の起動コマンドが絶対パスで実行可能なら valid になる
    Given final-crosscheck.env の FINAL_COMPARE_COMMAND が "/opt/compare/final.sh --full" で、/opt/compare/final.sh が存在し実行可能である
    When `validate-config.sh --final-crosscheck /etc/relay-gate/final-crosscheck.env` を実行する
    Then 終了コード 0 で stdout に "config=final-crosscheck"、"command_path: /opt/compare/final.sh"、"status=valid" が出る

  Scenario: 絶対パスでない起動コマンドは invalid になる
    Given final-crosscheck.env の FINAL_COMPARE_COMMAND が "compare-final.sh --full"(相対パス)である
    When `validate-config.sh --final-crosscheck /etc/relay-gate/final-crosscheck.env` を実行する
    Then 終了コード 2 で stderr に "error: path is not absolute key=FINAL_COMPARE_COMMAND path=compare-final.sh" が出る
    And stdout に "config=final-crosscheck"、"status=invalid"、"violations=1" が出る

  Scenario: --verbose では info 行をすべて出してから未知キーの warn 行、起動コマンドの error 行の順に出す
    Given final-crosscheck.env の 1 行目が ZZ=x、2 行目が FINAL_DB_CONN_REF=mgmt、3 行目が FINAL_COMPARE_COMMAND=compare-final.sh --full(相対パス)である
    When `validate-config.sh --final-crosscheck /etc/relay-gate/final-crosscheck.env --verbose` を実行する
    Then 終了コード 2 で stderr は次の 5 行がこの順に出る(契約 config_input_rules.env_files)
      | info: key loaded key=ZZ path: /etc/relay-gate/final-crosscheck.env                    |
      | info: key loaded key=FINAL_DB_CONN_REF path: /etc/relay-gate/final-crosscheck.env     |
      | info: key loaded key=FINAL_COMPARE_COMMAND path: /etc/relay-gate/final-crosscheck.env |
      | warn: unknown key key=ZZ path: /etc/relay-gate/final-crosscheck.env                   |
      | error: path is not absolute key=FINAL_COMPARE_COMMAND path=compare-final.sh           |
    And stdout に "config=final-crosscheck"、"status=invalid"、"violations=1" が出る

  Scenario: 行の構造の検査で止めた回は --verbose でも info 行を出さない
    Given final-crosscheck.env の 1 行目が ZZ=x、2 行目が broken、3 行目が FINAL_COMPARE_COMMAND=/opt/compare/final.sh --full である(/opt/compare/final.sh は実行可能)
    When `validate-config.sh --final-crosscheck /etc/relay-gate/final-crosscheck.env --verbose` を実行する
    Then 終了コード 2 で stderr は "error: invalid line line=2 path: /etc/relay-gate/final-crosscheck.env" の 1 行だけである(info 行と未知キーの warn 行は出ない。契約 config_input_rules.env_files)
    And stdout が "config=final-crosscheck" / "path: /etc/relay-gate/final-crosscheck.env" / "command_path: -" / "status=invalid" / "violations=1" の 5 行である
