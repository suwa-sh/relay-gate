# source: docs/usdm/latest/requirements.yaml#requirements[REQ-002].specifications[SPEC-002-03].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)。bootstrap P7 生成
Feature: SPEC-002-03 業務ジョブの入口は起動スクリプト(relay-gate.sh)の 1 つとする(2026-12-29 利用者決定)。ジョブスケジューラや運用者は、起動スクリプトに JOB_ID [PARAM...] だけを渡し、facade を直接呼ばない。ジョブ定義は、コンテナのあるなしによらず同じにする。facade は起動スクリプト(コンテナでは番人)から呼ばれる内部の部品とし、起動スクリプトは facade に、run_id と受け持ち(本番だけ・検証だけ)を追加のオプションで渡せる。facade は比較対象や実装固有の起動方式を判断せず、slot と mode の選択と foreground 結果の応答だけを行う

  REQ-002: facade は foreground slot を先に起動し、background slot と速報クロスチェックの不備や遅れに影響されずに、foreground の結果だけを待機して呼び出し元へ返すこと

  @atdd_SPEC-002-03-1
  Scenario: SPEC-002-03-1
    Given ジョブスケジューラのジョブ定義が起動スクリプトの呼び出しと JOB_ID・PARAM だけを持つ
    When ジョブを起動する
    Then 起動スクリプトから呼ばれた facade は JOB_ID を runner に渡し、runner がジョブマップで実行先を解決する
