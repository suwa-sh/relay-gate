# source: docs/usdm/latest/requirements.yaml#requirements[REQ-015].specifications[SPEC-015-02].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)。bootstrap P7 生成
Feature: SPEC-015-02 番人は、コンテナの最初のプロセスとして、facade を起動する、終わりを待つ、停止を伝える、終了コードを返す、の 4 つだけを行う。facade が異常終了しても実装の終了を待って、foreground の本当の終了コードを返す。このときの出力は成果物の置き場に残す。検証側の終了は待たない。検証は起動スクリプトが別のコンテナで動かし、1 つのコンテナだけで起動したときは検証を動かさずに異常として知らせる。TERM と INT を受けたら停止処理につなぎ、HUP では実行を続ける。停止の対象は自分が起動した処理だけとする。relay-gate のコマンドを同梱したときは、実装を起動する前に PATH を元の値へ戻す

  REQ-015: relay-gate は、コンテナの中でもコンテナなしでも同じ動きをし、窓口(facade)だけが異常終了しても foreground の実装を最後まで動かして結果を残すこと

  @atdd_SPEC-015-02-1
  Scenario: SPEC-015-02-1
    Given 番人のもとで foreground の実行中
    When facade を強制終了する
    Then 実装は最後まで動き、番人の終了コードは実装の終了コードと一致する

  @atdd_SPEC-015-02-2
  Scenario: SPEC-015-02-2
    Given 同梱したコマンドを使う構成
    When 実装から PATH を見る
    Then 業務処理のイメージの元の値である

  @atdd_SPEC-015-02-3
  Scenario: SPEC-015-02-3
    Given 番人のもとで本番と検証を別のコンテナで動かし、検証が終わらない
    When 本番の実装が終わる
    Then 検証の終了を待たずに本番の終了コードが返る
