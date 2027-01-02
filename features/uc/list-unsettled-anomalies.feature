# source: docs/specs/latest/実行監視業務/background 実行監視フロー/片付いていない異常を一覧で見る/spec.md#E2E 完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 片付いていない異常を一覧で見る

  Scenario: 本番と検証の異常を 1 つの一覧で見る(SPEC-012-01)
    Given 見回りが、20260830T113000-JOB001-3f9a1c2e の結果不明と、別の実行の green のハング疑いを知らせている
    When list-anomalies.sh を実行する
    Then 1 行目は last_patrol_at= で始まり、続く 2 行は結果不明(level=error)、ハング疑い(level=warning)の順である

  Scenario: 業務処理が動いているかを一覧で見る(SPEC-012-01)
    Given 結果不明の実行が 2 件あり、片方の実装は SSH 先でまだ動いていて、もう片方は止まっている
    When list-anomalies.sh を実行する
    Then 動いている実行の行は process が running で rerun が wait、止まっている実行の行は process が stopped で rerun が check である

  Scenario Outline: 本当の終了コードを一覧で見る(SPEC-012-01)
    Given SSH が切れて結果不明(6)で終わった実行があり、SSH 先の実装は <実装の状態>
    When list-anomalies.sh を実行する
    Then その行の process は <process>、exit_code は <exit_code> である

    Examples:
      | 実装の状態 | process | exit_code |
      | まだ動いている | running | - |
      | 終了コード 0 で終わっている | stopped | 0 |
      | 終了コード 1 で終わっている | stopped | 1 |
      | 記録を残せない接続先で動いた | unknown | unknown |

  Scenario: 終了コードが分かった異常も 7 日は一覧に残る(SPEC-012-01)
    Given 見回りが結果不明の実行の終了コード 0 を確かめて続報を出し、そのあと同じ JOB_ID と引数の次の回の実行が終わっている
    When 続報の 3 日後と 8 日後に list-anomalies.sh を実行する
    Then 3 日後は exit_code が 0 の行があり、8 日後には無い(--all ではある)

  Scenario: 検証側の異常だけの見回りのあとも一覧に残る(SPEC-008-07)
    Given ハング検知ジョブが、ハング疑いだけを見つけて終了コード 0 で終わった
    When list-anomalies.sh を実行する
    Then kind=hang-suspected の行がある

  Scenario: 片付いていない異常が無ければ見回りの日時だけを出す
    Given 見回りが動いていて、片付いていない異常が無い
    When list-anomalies.sh を実行する
    Then last_patrol_at= の行と列名の行だけが出て、終了コード 0 で終わる

  Scenario: 管理 DB が止まっていても一覧を出す
    Given RAPID_CROSSCHECK_MODE=background で管理 DB が止まっている
    When list-anomalies.sh を実行する
    Then 終了コード 0 で一覧が出て、管理 DB への接続は行われない

  Scenario: SSH 先につながらなくても一覧を出す(SPEC-012-01)
    Given 結果不明の実行が 3 件あり、どれも応答しない同じ SSH 先で動かした
    When list-anomalies.sh を実行する
    Then 10 秒ほどで 3 件とも process と exit_code が unknown の行として出て、終了コード 0 で終わる

  Scenario: 見回りが一度も動いていないことが分かる
    Given 見回りが一度も動いていない
    When list-anomalies.sh を実行する
    Then 1 行目は "last_patrol_at=-" で、標準エラーに見回りが動いていないことを示す warn が 1 行出る

  Scenario: 比較の抜けは知らせてから 1 日で一覧から外れる
    Given kind=compare-missing の印が 25 時間前に作られ、kind=result-unknown の印も 25 時間前に作られて、結果は分からず、中止もされていない
    When list-anomalies.sh を実行する
    Then compare-missing の行は無く、result-unknown の行はある(--all では両方ある)

  Scenario: 検証側の異常は、その slot のリランが成功すると一覧から外れる
    Given green の実行エラーを知らせた実行があり、1 回目のリランは失敗し、リランした実行をもう一度リランして成功した
    When それぞれのリランが終わったあとに list-anomalies.sh を実行する
    Then 1 回目のあとは元の実行の行があり、2 回目のあとは無い(--all ではある)
