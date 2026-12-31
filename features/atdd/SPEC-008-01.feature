# source: docs/usdm/latest/requirements.yaml#requirements[REQ-008].specifications[SPEC-008-01].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)。bootstrap P7 生成
Feature: SPEC-008-01 ハング検知スクリプトはジョブスケジューラの定期ジョブ(5 分ごとなど)として起動され、未完了の background role について started-at.txt と execution-spec.json の hang_detect_limit_minutes から経過時間を判定する。exitcode.txt があり終了コード 0 なら対象外、非 0 なら background 実行エラーとして通知、exitcode.txt がなく経過時間が上限以内なら継続監視、上限超過ならハング疑いとして通知する。foreground は経過時間では判定せず、受け取り手が消えた実行、途中で消えた実行、結果不明、停止未確認の 4 つを、ロック・exitcode.txt・受け取り済みの印だけで判定する。管理 DB に接続できない回も、ファイルで分かる異常は判定する

  REQ-008: ハング検知(見回り)が background 実行(background slot と速報比較依頼)と、foreground のうち呼び出し元に結果が届かない実行を定期監視し、見つけた異常を、ハング検知ジョブ自身の終了結果と標準エラー、異常の一覧、任意の通知コマンドで運用者へ知らせること

  @atdd_SPEC-008-01-1
  Scenario: SPEC-008-01-1
    Given foreground の実行中に起動スクリプトが強制終了された
    When 見回りが実行される
    Then 受け取り手が消えた実行として知らされ、実行は止められない

  @atdd_SPEC-008-01-2
  Scenario: SPEC-008-01-2
    Given foreground の runner が exitcode.txt を書く前に消えた
    When 見回りが実行される
    Then 途中で消えた実行として知らされる

  @atdd_SPEC-008-01-3
  Scenario: SPEC-008-01-3
    Given 管理 DB が停止している
    When 見回りが実行される
    Then ファイルで分かる異常は知らされる

  @atdd_SPEC-008-01-4
  Scenario: SPEC-008-01-4
    Given background role の exitcode.txt がなく経過時間が hang_detect_limit_minutes を超過
    When 検知ジョブが実行される
    Then ハング疑いとして通知される

  @atdd_SPEC-008-01-5
  Scenario: SPEC-008-01-5
    Given background role の exitcode.txt が非 0
    When 検知ジョブが実行される
    Then background 実行エラーとして通知される

  @atdd_SPEC-008-01-6
  Scenario: SPEC-008-01-6
    Given exitcode.txt が 0
    When 検知ジョブが実行される
    Then 通知されない

  @atdd_SPEC-008-01-7
  Scenario: SPEC-008-01-7
    Given 結果不明を知らせたあとに、運用者が中止を記録した
    When 見回りが繰り返し実行される
    Then その結果不明は再び知らされず、異常の一覧からも外れる
