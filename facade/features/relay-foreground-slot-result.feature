# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/tier-facade.md#ティア完了条件(BDD)
# 転写: gherkin ブロックを意訳せず転写(uc_id=f0147a84)
# 写していない Scenario:
#   - facade_sh はバイナリを含む stdout.log を変換しない(1 MB の入力を作る。MB 級の入力を作るテストは書かない(CLAUDE.md)。0x00 と 0xFF を含む小さい入力で bats の relay_result.bats が確かめる)
Feature: foreground slot の結果をジョブスケジューラへ中継する - facade / slot runner ティア

  Scenario: facade_sh は stdout.log / stderr.log / exitcode.txt をバイト単位で無加工中継する
    Given スタブ runner が blue/stdout.log に "line1\nline2"(末尾改行なし)、stderr.log に "e1\n"、exitcode.txt に "3\n" を書いて終了コード 3 で終了する
    And feature-flag.env に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off がある
    When `facade.sh JOB001` を実行し stdout と stderr をそれぞれファイルに保存する
    Then 終了コード 3 で終了する
    And 保存した stdout は blue/stdout.log と cmp で一致する
    And 保存した stderr は blue/stderr.log と cmp で一致する

  Scenario: facade_sh は exitcode.txt が無いと終了コード 6 で終了する
    Given スタブ runner が blue/started-at.txt だけを書いて終了コード 1 で終了する
    When `facade.sh JOB001` を実行する
    Then 終了コード 6 で stderr に "error: foreground runner result incomplete run_id=<run_id> role=blue" が出る

  Scenario: facade_sh は exitcode.txt が無く結果を確かめられないと結果不明の 6 で終了する
    Given スタブ runner が blue/started-at.txt だけを書いてシグナルで消える
    When `facade.sh JOB001` を実行する
    Then 終了コード 6 で、stderr の最後の行が "relay-gate: status=result-unknown rerun=check run_id=<run_id>" で始まる

  Scenario: 検証の受け持ちは foreground の終了後に parallel_runs を COMPLETED にする
    Given 管理 DB が起動しており feature-flag.env に RAPID_CROSSCHECK_MODE=background がある
    When `facade.sh JOB001` を実行し、検証の受け持ちの終了を待つ
    Then parallel_runs の run_id の行は status=COMPLETED で completed_at が設定されている
    And 実行ログに "parallel_run status changed from=RUNNING to=COMPLETED" が出る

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

  Scenario: facade_sh は実装が 6 を返しただけなら(outcome.txt が無ければ)状態行を出さない
    Given スタブ runner が blue/stderr.log に "e1\n"、exitcode.txt に 6 を書き、outcome.txt は書かない
    When `facade.sh JOB001` を実行する
    Then 終了コード 6 で終了し、保存した stderr は blue/stderr.log と cmp で一致する

  Scenario: facade_sh は結果を公開できなかったとき、保存できた分と実装の終了コードを返す
    Given 成果物の置き場は、スタブ runner が blue/stdout.log.tmp に "part" を書いたあとで書き込みできなくなり、スタブ runner は exitcode.txt を公開できずに終了コード 4 で終わる
    When `facade.sh JOB001` を実行する
    Then 終了コード 4 で、stdout は "part"、stderr は "warn: runner result is not saved; output may be incomplete path:" で始まる 1 行である

  Scenario Outline: facade_sh は relay-gate の都合のどの終わり方でも終了コード 6 と状態行で知らせる
    Given foreground のスタブ runner が outcome.txt に <状態>、exitcode.txt に 6 を書いて終わる
    When `facade.sh JOB001` を実行する
    Then 終了コード 6 で終了し、stderr の最後の行が "relay-gate: status=<状態> rerun=<再実行>" で始まる
    Examples:
      | 状態 | 再実行 |
      | result-unknown | check |
      | stop-unconfirmed | check |

  Scenario: facade_sh は実装の終了コードを変換せずに返す
    Given スタブ runner が exitcode.txt に 10 を書き、outcome.txt は書かない
    When `facade.sh JOB001` を実行する
    Then 終了コード 10 で終了し、状態行は出ない
