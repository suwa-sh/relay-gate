# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/tier-facade.md#ティア完了条件(BDD)
# 転写: gherkin ブロックを意訳せず転写(S2 test-scaffold 初回生成。uc_id=f0147a84)
Feature: foreground slot の結果をジョブスケジューラへ中継する - facade / slot runner ティア

  Scenario: facade_sh は stdout.log / stderr.log / exitcode.txt をバイト単位で無加工中継する
    Given スタブ runner が blue/stdout.log に "line1\nline2"(末尾改行なし)、stderr.log に "e1\n"、exitcode.txt に "3\n" を書いて終了コード 3 で終了する
    And feature-flag.env に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off がある
    When `facade.sh JOB001` を実行し stdout と stderr をそれぞれファイルに保存する
    Then 終了コード 3 で終了する
    And 保存した stdout は blue/stdout.log と cmp で一致する
    And 保存した stderr は blue/stderr.log と cmp で一致する

  Scenario: facade_sh はバイナリを含む stdout.log を変換しない
    Given スタブ runner が blue/stdout.log に 0x00 と 0xFF を含む 1 MB のデータを書く
    When `facade.sh JOB001` を実行する
    Then 保存した stdout の sha256 は blue/stdout.log と一致する

  Scenario: facade_sh は exitcode.txt が無いと終了コード 6 で終了する
    Given スタブ runner が blue/started-at.txt だけを書いて終了コード 1 で終了する
    When `facade.sh JOB001` を実行する
    Then 終了コード 6 で stderr に "error: foreground runner result incomplete run_id=<run_id> role=blue" が出る

  Scenario: facade_sh は RAPID_CROSSCHECK_MODE=background で中継後に parallel_runs を COMPLETED にする
    Given 管理 DB が起動しており feature-flag.env に RAPID_CROSSCHECK_MODE=background がある
    When `facade.sh JOB001` を実行する
    Then parallel_runs の run_id の行は status=COMPLETED で completed_at が設定されている
    And 実行ログに "parallel_run status changed from=RUNNING to=COMPLETED" が出る

  Scenario: facade_sh は parallel_runs の更新に失敗しても exitcode.txt の値で終了する
    Given RAPID_CROSSCHECK_MODE=background で、中継後に管理 DB が停止している
    And スタブ runner は exitcode.txt に 0 を書く
    When `facade.sh JOB001` を実行する
    Then 終了コード 0 で終了し、実行ログに "ERROR management db update failed table=parallel_runs run_id=<run_id>" が出る
