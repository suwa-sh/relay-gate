# source: docs/specs/latest/実行監視業務/background 実行監視フロー/片付いていない異常を一覧で見る/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 片付いていない異常を一覧で見る - 実行監視・復旧ティア

  Scenario: list-anomalies_sh は error を先に古い順で並べる
    Given warning の印(10:00)、error の印(10:10)、error の印(10:05)がある
    When `list-anomalies.sh` を実行する
    Then 3 行目から 10:05 の error、10:10 の error、10:00 の warning の順に出て、終了コード 0 で終わる

  Scenario: list-anomalies_sh は片付いた異常を既定では出さない
    Given result-unknown の印が 8 日前に "SETTLED exit_code=0" へ書き換わっている
    When `list-anomalies.sh` を実行し、続けて `list-anomalies.sh --all` を実行する
    Then 1 回目にその行は無く、2 回目にはある

  Scenario Outline: list-anomalies_sh は業務処理が動いているかと終了コードを出す
    Given SSH 先で動かした run に result-unknown の印があり、接続先の記録は <記録> である
    When `list-anomalies.sh` を実行する
    Then その行の process は <process>、exit_code は <exit_code>、rerun は <rerun> で、接続先の記録、成果物、印は変わらない

    Examples:
      | 記録 | process | exit_code | rerun |
      | pid のプロセスグループにプロセスが残っている | running | - | wait |
      | pid のプロセスグループにプロセスが無く、exitcode も無い | stopped | unknown | check |
      | exitcode が 0 である | stopped | 0 | check |
      | exitcode が 255 である | stopped | 255 | check |
      | pid が無い | unknown | unknown | check |

  Scenario: list-anomalies_sh は接続先ごとに 1 回だけ接続し、時間で打ち切る
    Given 応答しない接続先 A の run が 5 件、つながる接続先 B の動いている run が 1 件あり、どれも result-unknown の印がある
    When `list-anomalies.sh` を実行する
    Then ssh の起動は A と B に 1 回ずつで、10 秒ほどで終わり、A の 5 行の process と exit_code は unknown、B の行は running である
    And stderr に "warn: process not confirmed host=A" で始まる行が 1 行出て、終了コードは 0 である

  Scenario: list-anomalies_sh は終わった記録がある実行には接続しない
    Given green の background-exec-error の印があり、その role に outcome.txt は無く、exitcode.txt が 1 である
    When `list-anomalies.sh` を実行する
    Then その行の process は stopped、exit_code は 1 で、ssh は起動されない

  Scenario: list-anomalies_sh は業務処理の起動に当たらない異常の process と exit_code を - にする
    Given compare-missing の印がある
    When `list-anomalies.sh` を実行する
    Then その行の process と exit_code は "-" である

  Scenario: list-anomalies_sh は管理 DB に接続しない
    Given RAPID_CROSSCHECK_MODE=background で、HANG_DB_CONN_REF の接続先が止まっている
    When `list-anomalies.sh` を実行する
    Then 終了コード 0 で終わり、psql は起動されない

  Scenario: list-anomalies_sh は不正な --limit を受け付けない
    When `list-anomalies.sh --limit 0` を実行する
    Then 終了コード 2 で stderr に "error: invalid value option=--limit value=0" が出る

  Scenario: list-anomalies_sh は成果物の置き場を読めないとき終了コード 6
    Given RELAY_GATE_ARTIFACT_ROOT が存在しない
    When `list-anomalies.sh` を実行する
    Then 終了コード 6 で stderr に "error: artifact root is not readable path:" で始まる行が出る
