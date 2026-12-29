# source: docs/usdm/latest/requirements.yaml#requirements[REQ-010].specifications[SPEC-010-03].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)。bootstrap P7 生成
Feature: SPEC-010-03 各中止スクリプトは現在状態を表示後に対話確認し、yes 以外なら状態を変更せず終了する。abort-blue / abort-green は「対象ジョブを停止しますか？ [yes/no]」と確認し、yes なら処理を止めて停止を確かめる。止まったことを確かめられず「停止未確認」になった slot への再実行と、比較依頼の中止では、これまでどおり「対象ジョブのプロセスは強制終了してありますか？ [yes/no]」と確認し、状態だけを変える。TERM と INT(Ctrl+C)を受けたときも、同じ停止処理を行う。端末の切断(HUP)では実行を続ける

  REQ-010: 運用者が、foreground と background の slot 実行を実際に止め、止まったことを確かめた上で ABORTED にできること。速報比較依頼と確報比較依頼は、プロセス停止を確認した上で明示的に ABORTED へ遷移させられること

  @atdd_SPEC-010-03-1
  Scenario: SPEC-010-03-1
    Given 中止スクリプトを起動
    When 確認に no と答える
    Then 状態は変更されず終了する

  @atdd_SPEC-010-03-2
  Scenario: SPEC-010-03-2
    Given RUNNING の slot に abort-blue または abort-green を起動
    When yes と答える
    Then 処理が止まり、止まったことを確かめてから ABORTED になる

  @atdd_SPEC-010-03-3
  Scenario: SPEC-010-03-3
    Given SSH 先に接続できず停止を確かめられない
    When abort-blue または abort-green で yes と答える
    Then aborted.txt は書かれず、停止未確認として終わる

  @atdd_SPEC-010-03-4
  Scenario: SPEC-010-03-4
    Given foreground の実行中に facade が TERM または INT を受けた
    When 停止処理が終わる
    Then 実装と同じ run の background slot が止まっている

  @atdd_SPEC-010-03-5
  Scenario: SPEC-010-03-5
    Given 端末から起動した foreground の実行中
    When 端末が切断される
    Then 実装は最後まで動き、結果が残る
