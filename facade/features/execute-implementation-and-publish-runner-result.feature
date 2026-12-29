# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/tier-facade.md#ティア完了条件(BDD)
# 転写: gherkin ブロックを意訳せず転写(S2 test-scaffold 初回生成。uc_id=5ebe8db7)
# 写していない Scenario(仕様にあり、この段では未実装):
#   - runner は起動後に SSH が切れたらつなぎ直さずに結果不明にする(SSH の接続の記録と切断の見分けを作る段で写す)
#   - 標準の slot runner は SSH 実行の行をその host と user で SSH 実行し 3 ファイルを揃える(仕様の新しい文言: SSH の接続の記録と切断の見分けを作る段で写す。今は変更前の文言のまま)
#   - 標準の slot runner は credential_ref を ssh の引数に使わず execution-spec.json へ転記する(仕様の新しい文言: SSH の接続の記録と切断の見分けを作る段で写す。今は変更前の文言のまま)
#   - 実装の動く環境は直接起動したときと変わらない(SSH の接続の記録と切断の見分けを作る段で写す(ローカル実行の分は bats の implementation_process.bats で確かめる))
#   - 実行中に接続先が再起動したら結果不明とする(SSH の接続の記録と切断の見分けを作る段で写す)
#   - 記録を残せない接続先でも実装を 2 回起動しない(SSH の接続の記録と切断の見分けを作る段で写す)
#   - 記録の置き場を確かめる接続に失敗したら起動前の失敗とする(SSH の接続の記録と切断の見分けを作る段で写す)
#   - 同じ run の再起動で前の実装が動いていれば起動しない(SSH の接続の記録と切断の見分けを作る段で写す(ローカル実行の分は bats の standard_runner_stop.bats で確かめる))
Feature: 実装スクリプトを実行して Runner Result を出力する - facade / slot runner ティア

  Scenario: runner は SSH 経由で実装を実行し 3 ファイルを exitcode.txt を最後に公開する
    Given ローカルの sshd(または ssh をスタブする PATH)で host=localhost user=<現在ユーザー> script=<stdout に "done" を出し終了コード 0 のスクリプト> が実行できる
    And 環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する
    Then 終了コード 0 で終了し、green/ に started-at.txt stdout.log stderr.log exitcode.txt が揃う
    And stdout.log は "done"、exitcode.txt は "0" の 1 行、.tmp ファイルは残っていない
    And 実行ログの "ssh exec finished run_id=20260830T113000-JOB001-3f9a1c2e role=green exit_code=0" は "runner result published" より前に出る

  Scenario: runner は SSH 接続失敗で exitcode.txt=6 と原因入り stderr.log を出す
    Given host=127.0.0.1 user=<user> を解決するジョブマップがあり、その接続先への SSH 接続は失敗する(ssh が 255 で終わる)
    And 環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している
    When `<runner> ... --role green --mode background` を実行する
    Then 終了コード 6 で終了し、exitcode.txt は "6"、stderr.log は "error: ssh failed host=127.0.0.1 user=<user> exit_code=6" を含む

  Scenario: runner は空白を含む引数を 1 引数として SSH コマンドに渡す
    Given fixed_params=["p2 p3"] で PARAM が a である
    And 実装スクリプトは "$#" と "$1" を stdout に出す
    When runner を実行する
    Then stdout.log に "2" と "p2 p3" が含まれる

  Scenario: runner は --execution-spec 指定時にジョブマップを読まない
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv が存在しない
    And facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json の slots.green が host=localhost script=<スクリプト> を持ち run 単位の params が ["x"] である
    When `<runner> --run-id 20260830T150000-JOB001-9b8c7d6e --job-id JOB001 --role green --mode background --execution-spec <そのパス>` を実行する
    Then 終了コード 0 で終了し、実行ログに "job map" を含む行は無い

  Scenario: runner は --execution-spec 指定時に PARAM の併用を終了コード 2 で拒否する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に slots.green と params=["20260830"] がある
    When `$GREEN_RUNNER --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background --execution-spec facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json -- 20260831` を実行する
    Then exitcode.txt は 2 で、stderr.log に "error: params are not allowed with --execution-spec run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出る
    And SSH コマンドは実行されない

  Scenario: runner は RAPID_CROSSCHECK_MODE=background で slot_executions を RUNNING から SUCCEEDED に更新する
    Given 管理 DB の slot_executions に run_id slot=green status=RUNNING の行がある
    And 環境変数 RAPID_CROSSCHECK_MODE=background で runner を起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)
    When 実装が終了コード 0 で終了する
    Then slot_executions の該当行は status=SUCCEEDED exit_code=0 で completed_at が設定されている

  Scenario: runner は slot_executions の更新件数が 0 でも exitcode.txt の値で終了する
    Given 管理 DB の slot_executions に run_id slot=green の行が無い
    And 環境変数 RAPID_CROSSCHECK_MODE=background で runner を起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)
    When 実装が終了コード 0 で終了する
    Then 終了コード 0 で終了し、実行ログに "WARN management db not updated run_id=<run_id> role=green" が出る
    And slot_executions に行は作成されない

  Scenario: runner は RAPID_CROSSCHECK_MODE=background で rapid-crosscheck.env が無ければ exitcode.txt=2 で終了する
    Given RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env が存在しない
    And 環境変数 RAPID_CROSSCHECK_MODE=background で runner を起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する
    Then 終了コード 2 で終了し、exitcode.txt は "2"、stderr.log に "error: config file not found path: <RELAY_GATE_CONFIG_DIR>/rapid-crosscheck.env" が出る
    And SSH コマンドは実行されない

  Scenario: runner は RAPID_CROSSCHECK_MODE=off で RDB クライアントを呼ばない
    Given RDB クライアント CLI を呼び出し記録用スタブに置き換えている
    And 環境変数 RAPID_CROSSCHECK_MODE=off で runner を起動する(RAPID_CROSSCHECK_RUNNER は未設定)
    When 実装が終了する
    Then RDB スタブの呼び出し記録は無く、3 ファイルは揃っており、完了通知は送られない

  Scenario: runner は host / user が null の slot を SSH せずローカル実行する
    Given execution-spec.json の slots.blue が host=null user=null work_dir=<一時ディレクトリ> script=<pwd と id -un を stdout に出すスクリプト> である
    And PATH 上の ssh を呼び出し記録用スタブに置き換えている
    When `<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` を実行する
    Then 終了コード 0 で終了し、ssh スタブの呼び出し記録は無い
    And stdout.log に <一時ディレクトリ> と runner のプロセスユーザー名が含まれ、実行ログに "INFO local exec started run_id=20260830T113000-JOB001-3f9a1c2e role=blue work_dir=<一時ディレクトリ> script=<スクリプト>" と "INFO local exec finished run_id=20260830T113000-JOB001-3f9a1c2e role=blue exit_code=0" が出る

  Scenario: judge_slot_status は結果不明と停止未確認を中止まで RUNNING とする
    Given foreground の outcome.txt=result-unknown と exitcode.txt=6 に、(追加なし) / (aborted.txt) を組み合わせ、background の outcome.txt=stop-unconfirmed と exitcode.txt=6 も用意する
    When 状態導出関数をそれぞれに呼ぶ
    Then 結果は順に RUNNING / ABORTED / RUNNING である

  Scenario: judge_slot_status はファイル正本から状態を導出する
    Given 成果物ディレクトリの組合せ (exitcode.txt=0) / (exitcode.txt=4) / (aborted.txt のみ) / (どちらも無し) / (exitcode.txt=0 と aborted.txt の両方) を用意する
    When 状態導出関数をそれぞれに呼ぶ
    Then 結果は順に SUCCEEDED / FAILED / ABORTED / RUNNING / SUCCEEDED である

  Scenario: runner はリラン由来 run の background slot 終端で parallel_runs を COMPLETED にする
    Given 管理 DB の parallel_runs に run_id=20260830T150000-JOB001-9b8c7d6e parent_run_id=20260830T113000-JOB001-3f9a1c2e status=RUNNING の行と slot_executions の slot=green status=RUNNING の行がある
    And facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json の parent_run_id が非 null で slots.green.mode が background である
    And 環境変数 RAPID_CROSSCHECK_MODE=background で runner を --execution-spec 付きで起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)
    When 実装が終了コード 0 で終了する
    Then slot_executions の該当行は status=SUCCEEDED、parallel_runs の該当行は status=COMPLETED で completed_at が設定されている
    And 実行ログに "parallel_run status changed from=RUNNING to=COMPLETED run_id=20260830T150000-JOB001-9b8c7d6e" が出る

  Scenario: runner は通常起動(parent_run_id=null)では parallel_runs を更新しない
    Given 管理 DB の parallel_runs に run_id parent_run_id=NULL status=RUNNING の行がある
    And 環境変数 RAPID_CROSSCHECK_MODE=background で runner を --mode background で起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)
    When 実装が終了コード 0 で終了する
    Then parallel_runs の該当行は status=RUNNING のままである(COMPLETED は facade の中継 UC が行う)

  Scenario: 標準の slot runner はローカル実行の行を SSH せず実行し 3 ファイルを揃え execution-spec.json の host と user を null にする
    Given RELAY_GATE_CONFIG_DIR/blue-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" で、JOB001 の行は host と user が両方空、work_dir=<一時ディレクトリ> script=<pwd と hostname の結果を stdout に出し終了コード 0 のスクリプト> fixed_params=[] である
    And PATH 上の ssh を呼び出し記録用スタブに置き換え、環境変数 RAPID_CROSSCHECK_MODE=off BLUE_IMPL=v1 を設定している
    When `<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` を実行する
    Then 終了コード 0 で終了し、ssh スタブの呼び出し記録は無い
    And blue/ に started-at.txt stdout.log stderr.log exitcode.txt が揃い、exitcode.txt は "0" の 1 行である
    And stdout.log に <一時ディレクトリ> と、runner を実行したホストのホスト名が含まれる
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.blue.host と slots.blue.user は null である

  Scenario: 標準の slot runner は SSH 実行の行をその host と user で SSH 実行し 3 ファイルを揃える
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" で、行 "JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60" がある
    And PATH 上の ssh を、起動引数を記録し stdout に "done" を出して終了コード 0 で終わるスタブに置き換え、環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している
    When 同じ実体を `<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` で実行する
    Then 終了コード 0 で終了し、ssh スタブは 1 回だけ呼ばれ、記録した起動引数は先頭から順に "-n"、"-o"、"BatchMode=yes"、"batch@host-green-01" で、その次の引数に "cd /var/app/work && /opt/app/bin/job001.sh" が含まれる("-n" と "-o BatchMode=yes" のほかにオプションは無い)
    And green/ に started-at.txt stdout.log stderr.log exitcode.txt が揃い、stdout.log は "done"、exitcode.txt は "0" の 1 行である
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.host は "host-green-01"、slots.green.user は "batch" である

  Scenario: 標準の slot runner は credential_ref を ssh の引数に使わず execution-spec.json へ転記する
    Given RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref" で、行 "JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60,prod-key" がある
    And PATH 上の ssh を、起動引数を記録し終了コード 0 で終わるスタブに置き換え、環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している
    When `<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する
    Then 終了コード 0 で終了し、ssh スタブは 1 回だけ呼ばれ、記録した起動引数の接続先は "batch@host-green-01" である
    And 記録した起動引数のどれにも "prod-key" は含まれず、"-i" の引数も無い
    And facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.credential_ref は "prod-key" である

  Scenario: runner が強制終了されても実装の番号と終了コードが残る
    Given ローカル実行の実装が実行中で、impl-process.txt に番号と開始時刻がある
    When runner へ KILL を送る
    Then 実装は動き続け、終わると impl-exitcode.txt に実装の終了コードが残る

  Scenario: runner だけが消えても、実装が終わるまで running.lock は外れない
    Given foreground のローカル実行の実装が実行中で、runner は running.lock のファイル記述子を引き継いでいる
    When runner へ KILL を送る
    Then 実装が終わるまで別のプロセスは running.lock を取れず、実装が終わると取れる

  Scenario: 実装は running.lock を引き継がない
    Given 実装が、終了後も残る子プロセスを 1 つ起動する
    When runner が終わる
    Then 子プロセスが残っていても、running.lock を別のプロセスが取れる

  Scenario: runner は成果物を公開できなくても実装の終了コードで終わる
    Given foreground の実装の実行中に、成果物の置き場が書き込みできなくなる
    When 実装が標準出力に "done" を書いて終了コード 4 で終わる
    Then runner は終了コード 4 で終わり、確定名の exitcode.txt は無く、ほかの場所に出力のファイルを作らない

  Scenario: runner は記録なしの実行で出力をそのまま流す
    Given 環境変数 RELAY_GATE_RECORD=off があり、実装は標準出力に "done"、標準エラーに "e1" を書いて終了コード 4 で終わる
    When runner を --mode foreground で起動する
    Then runner の標準出力は "done"、標準エラーは "e1"、終了コードは 4 で、facade/ の下に何も作られない

  Scenario: TERM を受けてから時間をかけて終わる実装の停止を待つ
    Given 実装は TERM を受けると 5 秒かけて片付けて終わり、STOP_TIMEOUT_SEC は 30 である
    When runner が停止の要求を受ける
    Then 実装のプロセスグループに 1 つも残らなくなるまで aborted.txt は無く、5 秒後に aborted.txt が公開され、KILL は送られない
