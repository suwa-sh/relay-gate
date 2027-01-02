# source: docs/usdm/latest/requirements.yaml#requirements[REQ-008].specifications[SPEC-008-07].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)。bootstrap P7 生成
Feature: SPEC-008-07 ハング検知は、その回の見回りで新たに見つけた background 異常を、ハング検知ジョブ自身の終了結果で知らせる。運用者にはジョブスケジューラの既存のジョブ監視・障害通知で届く。見回り・判定・監視記録の保存は SPEC-008-01〜03 のまま続け、自動中止・自動再実行をしない(SPEC-008-04)。新たな異常が無ければ終了コード 0 で終わる。本番に関わる異常(SPEC-008-01 の foreground の 5 つ)と見回り自体の不具合は、失敗で終わる。検証側の異常(ハング疑い・background 実行エラー・速報クロスチェック異常・比較の抜け・検証が始まらない・管理 DB の停止)だけなら警告終了で終わり、異常の一覧に残す。検証側の異常だけの回を終了コード 0 にする設定も選べる。警告終了の値は確報の比較 NG と同じ考え方(ジョブステータスが警告終了になる値)とし、具体的な値は CLI 契約で確定する。見つけた異常は標準エラーに 1 件 1 行で出し、行には対象(run_id と role、または速報比較依頼)、段階(warning / error)、経過時間を含める。通知済みの異常は次回以降の見回りで再び知らせない。通知済みかどうかは、管理 DB の有無によらず、ハング検知が成果物ルート配下へ残す通知済みの印のファイルで判定する。監視記録は傾向の確認に使う。印は Runner Result の契約ファイル(stdout.log / stderr.log / exitcode.txt / execution-spec.json / started-at.txt / aborted.txt)とは別のファイルにし、一時ファイルからのリネームで書く。印の置き場所とファイル名は仕様で確定する。通知の判定が終わったあとで印の保存に失敗した場合は、その異常を次回も知らせる(知らせ漏れより重複を選ぶ)。監視記録だけの保存に失敗した場合は知らせ直さず、次に保存できる見回りで保存する。経過時間の傾向の確認は、ハング検知ジョブの出力と監視記録で行う

  REQ-008: ハング検知(見回り)が background 実行(background slot と速報比較依頼)と、foreground のうち呼び出し元に結果が届かない実行を定期監視し、見つけた異常を、ハング検知ジョブ自身の終了結果と標準エラー、異常の一覧、任意の通知コマンドで運用者へ知らせること

  @atdd_SPEC-008-07-1
  Scenario: SPEC-008-07-1
    Given 新たな background 異常が無い
    When ハング検知ジョブが実行される
    Then 終了コード 0 で終わり、標準エラーに異常の行は出ない

  @atdd_SPEC-008-07-2
  Scenario: SPEC-008-07-2
    Given 新たに見つけた異常がハング疑いだけである
    When ハング検知ジョブが既定の設定で実行される
    Then 警告終了(終了コード 3)で終わり、異常の一覧に残り、標準エラーにハング疑いの対象ごとに warning の行が 1 行ずつ出る

  @atdd_SPEC-008-07-3
  Scenario: SPEC-008-07-3
    Given background 実行エラーまたは速報クロスチェック異常だけを新たに見つけた
    When ハング検知ジョブが既定の設定で実行される
    Then 警告終了(終了コード 3)で終わり、異常の一覧に残り、標準エラーに異常の対象ごとに warning の行が 1 行ずつ出る

  @atdd_SPEC-008-07-4
  Scenario: SPEC-008-07-4
    Given 同じ見回りでハング疑いと、受け取り手が消えた foreground の実行を新たに見つけた
    When ハング検知ジョブが実行される
    Then 失敗を表す終了コードで終わり、標準エラーにそれぞれ 1 件 1 行で出る

  @atdd_SPEC-008-07-5
  Scenario: SPEC-008-07-5
    Given ハング検知ジョブが標準エラーに出した異常の行
    When 行の内容を確認する
    Then 対象(run_id と role、または速報比較依頼)、段階(warning / error)、経過時間が含まれる

  @atdd_SPEC-008-07-6
  Scenario: SPEC-008-07-6
    Given 管理 DB を使う設定(RAPID_CROSSCHECK_MODE が off 以外)で、前回の見回りで通知した異常の状態がその後変わっていない
    When 2 回目の見回りでハング検知ジョブが実行される
    Then 同じ異常の行は標準エラーに出ず、ほかに新たな異常が無ければ終了コード 0 で終わる

  @atdd_SPEC-008-07-7
  Scenario: SPEC-008-07-7
    Given RAPID_CROSSCHECK_MODE=off で、前回の見回りで通知した異常の状態がその後変わっていない
    When 2 回目の見回りでハング検知ジョブが実行される
    Then 同じ異常の行は標準エラーに出ず、ほかに新たな異常が無ければ終了コード 0 で終わる

  @atdd_SPEC-008-07-8
  Scenario: SPEC-008-07-8
    Given RAPID_CROSSCHECK_MODE=off で異常を通知した
    When 成果物ルート配下を確認する
    Then 通知済みの印が残っており、Runner Result の契約ファイル(stdout.log / stderr.log / exitcode.txt / execution-spec.json / started-at.txt / aborted.txt)の内容は変わっていない

  @atdd_SPEC-008-07-9
  Scenario: SPEC-008-07-9
    Given 異常を通知したが、その回の通知済みの印の保存に失敗した
    When 次の見回りでハング検知ジョブが実行される
    Then 同じ異常の行が再び標準エラーに出て、その段階に応じた終了コードで終わる
