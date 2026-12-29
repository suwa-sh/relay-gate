# source: docs/usdm/latest/requirements.yaml#requirements[REQ-003].specifications[SPEC-003-02].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)。bootstrap P7 生成
Feature: SPEC-003-02 起動失敗、ジョブマップ未定義、SSH 失敗などの異常でも、runner は可能な限り 3 ファイルを出力する。SSH 先の実装を起動した後に接続が切れたときは、つなぎ直さずに「結果不明」で終え、終了コード 6 と標準エラーの 1 行で確認を促す。実装が成功していても 6 が返る。自動で起動し直さない。本当の終了コードは接続先の記録に残し、異常の一覧で見られるようにする

  REQ-003: blue / green runner は foreground / background のどちらでも、実装の終了結果を Runner Result Contract(stdout.log / stderr.log / exitcode.txt)として出力すること

  @atdd_SPEC-003-02-1
  Scenario: SPEC-003-02-1
    Given JOB_ID がジョブマップに未定義
    When runner を起動する
    Then 非 0 の exitcode.txt と原因を含む stderr.log が出力される

  @atdd_SPEC-003-02-2
  Scenario: SPEC-003-02-2
    Given SSH 先で実装の実行中に接続が切れた
    When runner が切断に気づく
    Then つなぎ直さずに、終了コード 6 と結果不明を表す標準エラーの 1 行で終わり、実装は起動し直されていない

  @atdd_SPEC-003-02-3
  Scenario: SPEC-003-02-3
    Given 接続が切れたあと、SSH 先の実装が終了コード 0 で終わった
    When 異常の一覧を見る
    Then その行の終了コードに 0 が出る

  @atdd_SPEC-003-02-4
  Scenario: SPEC-003-02-4
    Given 実装の実行中に runner が強制終了され、実装は終了コード 0 で終わった
    When facade が結果を確かめる
    Then 終了コード 0 と実装の出力が返る

  @atdd_SPEC-003-02-5
  Scenario: SPEC-003-02-5
    Given SSH の通信が黙って途切れた
    When 一定の時間が過ぎる
    Then 切断とみなして結果不明で終わる
