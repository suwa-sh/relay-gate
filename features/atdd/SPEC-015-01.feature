# source: docs/usdm/latest/requirements.yaml#requirements[REQ-015].specifications[SPEC-015-01].acceptance_criteria
# 転写: 1 criterion = 1 Scenario。文言は原文のまま(Given / When / Then の区切りで行分割のみ)。bootstrap P7 生成
Feature: SPEC-015-01 relay-gate の本体は、コンテナの中かどうかで動きを変えない。コンテナの操作コマンドを呼ぶのは、ホストで動く起動スクリプトと、検証側の再実行(background-rerun.sh)だけとする。検証側の再実行は、起動スクリプトと同じ設定を読み、コンテナを使う設定では、検証用のコンテナを作ってその中で runner を起動する。起動スクリプトは、facade だけが先に消えたときも本番の終わりを待ち、本番の本当の終了コードを返す。relay-gate は、プログラム本体・番人・使うコマンドの一覧・起動とマウントの決まり・Containerfile のテンプレート・起動スクリプト・作成ガイドを持つ。起動スクリプトは正式な提供物とし、環境の差は設定で合わせる。イメージ・土台・タグ・保管は利用側が持つ。コマンドをイメージに同梱するかどうかは、利用側がイメージを作るときに任意で選ぶ

  REQ-015: relay-gate は、コンテナの中でもコンテナなしでも同じ動きをし、窓口(facade)だけが異常終了しても foreground の実装を最後まで動かして結果を残すこと

  @atdd_SPEC-015-01-1
  Scenario: SPEC-015-01-1
    Given コンテナを使わない環境
    When 業務ジョブを起動する
    Then 番人なしで、これまでと同じ結果が返る

  @atdd_SPEC-015-01-2
  Scenario: SPEC-015-01-2
    Given コンテナを使わず起動スクリプトから起動した本番の実行中
    When facade だけを強制終了する
    Then 本番の終わりを待って、本番の本当の終了コードが返る

  @atdd_SPEC-015-01-3
  Scenario: SPEC-015-01-3
    Given コンテナなしで動いている業務ジョブ
    When 起動スクリプトの設定だけをコンテナに変える
    Then ジョブ定義を変えずにコンテナで動き、同じ形の結果が返る

  @atdd_SPEC-015-01-4
  Scenario: SPEC-015-01-4
    Given 業務処理のイメージに relay-gate のイメージを読み取り専用で重ねたコンテナ
    When 業務ジョブを起動する
    Then コンテナなしと同じ形の成果物が、マウントした置き場に残る

  @atdd_SPEC-015-01-5
  Scenario: SPEC-015-01-5
    Given コンテナを使う設定で、検証側の実行が失敗して終わった run
    When 検証側の再実行を起動する
    Then 検証用のコンテナの中で runner が起動し、新しい run_id の成果物がマウントした置き場に残る
