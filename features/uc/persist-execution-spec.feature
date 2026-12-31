# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/spec.md#E2E完了条件(BDD)
# 転写: 正常系・異常系の 2 ブロックを意訳せず結合(S2 test-scaffold 初回生成。uc_id=43850d68)
Feature: execution-spec.json を確定保存する

  Scenario: run 開始時に自 slot の節を保存する(SPEC-004-03)
    Given green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version" で、JOB001 行が host=host-green-01 user=batch work_dir=/var/app/work script=/opt/app/bin/job001.sh fixed_params="[""--mode"",""full""]" hang_detect_limit_minutes=60 credential_ref=ssh-key-green map_version=map-v3 である
    And feature flag に BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off GREEN_IMPL=green-1.4.0 がある
    When ジョブスケジューラが relay-gate.sh JOB001 20260830 を実行する
    Then facade/<run_id>/execution-spec.json が存在する
    And run 単位キーは run_id=<run_id> parent_run_id=null job_id=JOB001 params=["20260830"] rapid_crosscheck_mode=off である
    And slots.green は mode=foreground host=host-green-01 user=batch script=/opt/app/bin/job001.sh work_dir=/var/app/work fixed_params=["--mode","full"] hang_detect_limit_minutes=60 credential_ref=ssh-key-green map_version=map-v3 impl_version=green-1.4.0 を含む(impl_version は GREEN_IMPL の値)
    And slots.blue は存在しない
    And 実装スクリプトの起動より前に確定保存されている

  Scenario: ローカル実行と任意列なしのジョブマップでは host / user / credential_ref / map_version を null で保存する(SPEC-004-04)
    Given blue-job-map.csv のヘッダーが "job_id,work_dir,script,fixed_params,hang_detect_limit_minutes" で JOB001 行がある
    And feature flag に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.9.1 がある
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then slots.blue は host=null user=null credential_ref=null map_version=null impl_version=blue-2.9.1 を含む

  Scenario: execution-spec.json の run_id は成果物ディレクトリ名と管理 DB の run_id と同じ値である(SPEC-011-04)
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background がある
    When ジョブスケジューラが relay-gate.sh JOB001 を実行する
    Then facade/<run_id>/execution-spec.json の run_id は <run_id> と等しく、parallel_runs.run_id とも等しい
    And <run_id> は ^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$ に一致する

  Scenario: blue と green の両方が保存すると両節が揃う
    Given feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background があり両ジョブマップに JOB001 の行(blue は hang_detect_limit_minutes=0、green は 60)がある
    When ジョブスケジューラが relay-gate.sh JOB001 を実行し両 runner が保存を終える
    Then execution-spec.json に slots.blue(mode=foreground hang_detect_limit_minutes=0)と slots.green(mode=background hang_detect_limit_minutes=60)の両方がある
    And run 単位キーは 1 組だけで、rapid_crosscheck_mode=background である
    And facade/<run_id>/execution-spec.lock は残っていない

  Scenario: 既存の節は上書きしない(SPEC-004-03)
    Given run_id=20260830T113000-JOB001-3f9a1c2e の execution-spec.json に slots.green が host=host-green-01 map_version=map-v3 で保存済みである
    And Runner Result はまだ公開されていない(前回の runner が保存の後・公開の前に停止した。green/ に exitcode.txt も aborted.txt もまだ無い)
    And その後 green-job-map.csv の JOB001 行を host=host-green-02 map_version=map-v4 に変更した
    When 同じ run_id で green runner を再度起動する
    Then slots.green は host=host-green-01 map_version=map-v3 のままで、slots.green は 1 つだけである
    And 実行ログに "execution-spec slot already exists run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出る

  Scenario: 一時ファイル経由で確定保存する(SPEC-003-03)
    Given green runner が execution-spec.json を保存しようとしている
    When 保存処理が完了する
    Then facade/<run_id>/execution-spec.json.tmp と execution-spec.lock は存在しない
    And facade/<run_id>/execution-spec.json は完全な JSON である

  Scenario: 復元起動では保存しない(SPEC-009-02)
    Given background-rerun.sh が新 run_id=20260830T150000-JOB001-9b8c7d6e のディレクトリに元の execution-spec.json をコピーしている
    When green runner を --execution-spec facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json 付きで起動する
    Then runner はジョブマップを読まず、execution-spec.json の更新日時は変わらない

  Scenario: 認証情報の値を保存しない(SPEC-004-03)
    Given ジョブマップの credential_ref 列が ssh-key-green である
    And 実行環境に SSH 秘密鍵 /home/batch/.ssh/id_green が存在する
    When run を開始する
    Then execution-spec.json に "ssh-key-green" は含まれるが "/home/batch/.ssh/id_green" と鍵の内容は含まれない(credential_ref が参照名なので、relay-gate が鍵パスや鍵の内容を書く経路は無い)

  Scenario: 成果物ディレクトリへ書き込めない場合は終了コード 6 で終了する
    Given facade/<run_id>/ が読み取り専用である
    When green runner が execution-spec.json を保存しようとする
    Then runner は終了コード 6 で終了する
    And 実行ログに "ERROR execution-spec write failed run_id=<run_id> role=green path=<path>" が出る
    And 実装スクリプトは起動されない

  Scenario: 残留した古い lock は強制取得する
    Given facade/<run_id>/execution-spec.lock が 120 秒前の mtime で残っている(前回の runner がクラッシュ)
    When green runner が保存しようとする
    Then lock を強制取得して保存を完了し、実行ログに "WARN stale execution-spec lock reclaimed run_id=<run_id> age_seconds=120" が出る
