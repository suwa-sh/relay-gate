# source: docs/usdm/latest/requirements.yaml#requirements[REQ-015].specifications[SPEC-015-03].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)。bootstrap P7 生成
Feature: SPEC-015-03 作成ガイドは、relay-gate が使うコマンドの一覧(必ず要るもの、SSH 先を使うときの ssh、管理 DB を使うときの psql)と、足りないものの名前を出して 0 以外で終わる確認の行を載せる。Containerfile のテンプレートは同じ確認の行を持ち、足りなければイメージの作成を失敗させる。コンテナを使わない導入でも、同じ一覧と行で確かめられる。調べるための専用のコマンドは提供しない。作成ガイドと構築手順には、版を入れ替えたらスモークテストとして業務ジョブを 1 つ動かすことと、設定やジョブマップを変えるたびに validate-config.sh を通すことを明記する

  REQ-015: relay-gate は、コンテナの中でもコンテナなしでも同じ動きをし、窓口(facade)だけが異常終了しても foreground の実装を最後まで動かして結果を残すこと

  @atdd_SPEC-015-03-1
  Scenario: SPEC-015-03-1
    Given 土台のイメージに flock が無い
    When Containerfile のテンプレートでイメージを作る
    Then flock の名前が出て、イメージの作成が失敗する

  @atdd_SPEC-015-03-2
  Scenario: SPEC-015-03-2
    Given コンテナを使わないサーバーに flock が無い
    When 作成ガイドの確認の行を実行する
    Then flock の名前が出て、0 以外で終わる
