# source: docs/specs/latest/ハウスキープ業務/ハウスキープフロー/保持日数を過ぎた終了済みの実行と確報比較依頼を判定する/tier-facade.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 保持日数を過ぎた終了済みの実行と確報比較依頼を判定する - facade ティア

  Scenario: 保持日数のキーが無ければ既定 90 で valid
    Given housekeep.env に HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep の行だけがある
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env` を実行する
    Then 終了コード 0 で stdout が "config=housekeep" / "path: /etc/relay-gate/housekeep.env" / "retention_days=90" / "status=valid" の 4 行である

  Scenario: 9 桁の保持日数は valid
    Given housekeep.env に HOUSEKEEP_RETENTION_DAYS=999999999 がある
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env` を実行する
    Then 終了コード 0 で stdout に retention_days=999999999 と status=valid が出る

  Scenario Outline: 正の整数でない保持日数は invalid
    Given housekeep.env に HOUSEKEEP_RETENTION_DAYS=<value> がある
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env` を実行する
    Then 終了コード 2 で stderr に "error: invalid value key=HOUSEKEEP_RETENTION_DAYS value=<value> path: /etc/relay-gate/housekeep.env" と "hint: use a positive integer" が出る
    And stdout が "config=housekeep" / "path: /etc/relay-gate/housekeep.env" / "retention_days=-" / "status=invalid" / "violations=1" の 5 行である

    Examples:
      | value      |
      | 0          |
      | -1         |
      | 1.5        |
      | 030        |
      | +30        |
      | 1000000000 |

  Scenario: 値が空なら invalid
    Given housekeep.env に `HOUSEKEEP_RETENTION_DAYS=` の行がある
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env` を実行する
    Then 終了コード 2 で stderr に "error: invalid value key=HOUSEKEEP_RETENTION_DAYS value= path: /etc/relay-gate/housekeep.env" が出る

  Scenario: 引用符と空白を外した値で検証する
    Given housekeep.env に `HOUSEKEEP_RETENTION_DAYS= "30" ` の行がある
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env` を実行する
    Then 終了コード 0 で stdout に retention_days=30 と status=valid が出る

  Scenario: HOUSEKEEP_DB_CONN_REF が無くても valid
    Given housekeep.env に HOUSEKEEP_RETENTION_DAYS=90 の行だけがある
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env` を実行する
    Then 終了コード 0 で stdout に status=valid が出る

  Scenario: 検証種別を 2 つ指定したら 2
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env --final-crosscheck /etc/relay-gate/final-crosscheck.env` を実行する
    Then 終了コード 2 で stdout は 0 行である

  Scenario: 同じキーが 2 行あれば 2 で保持日数の値を使わない
    Given housekeep.env の 1 行目が HOUSEKEEP_RETENTION_DAYS=30、2 行目が HOUSEKEEP_RETENTION_DAYS=30 である(値が同じでも重複)
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env` を実行する
    Then 終了コード 2 で stderr の error 行は "error: duplicate key key=HOUSEKEEP_RETENTION_DAYS lines=1,2 path: /etc/relay-gate/housekeep.env" の 1 行だけである(契約 config_input_rules.env_files)
    And stdout が "config=housekeep" / "path: /etc/relay-gate/housekeep.env" / "retention_days=-" / "status=invalid" / "violations=1" の 5 行である

  Scenario: ファイルが無ければ 2
    Given /etc/relay-gate/housekeep.env が無い
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env` を実行する
    Then 終了コード 2 で stderr に "error: config file not found path: /etc/relay-gate/housekeep.env" が出る

  Scenario: --verbose では info 行をすべて出してから未知キーの warn 行、保持日数の error 行と hint の順に出す
    Given housekeep.env の 1 行目が ZZ=x、2 行目が HOUSEKEEP_RETENTION_DAYS=0 である
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env --verbose` を実行する
    Then 終了コード 2 で stderr は次の 5 行がこの順に出る(契約 config_input_rules.env_files)
      | info: key loaded key=ZZ path: /etc/relay-gate/housekeep.env                                    |
      | info: key loaded key=HOUSEKEEP_RETENTION_DAYS path: /etc/relay-gate/housekeep.env              |
      | warn: unknown key key=ZZ path: /etc/relay-gate/housekeep.env                                   |
      | error: invalid value key=HOUSEKEEP_RETENTION_DAYS value=0 path: /etc/relay-gate/housekeep.env  |
      | hint: use a positive integer                                                                   |
    And stdout が "config=housekeep" / "path: /etc/relay-gate/housekeep.env" / "retention_days=-" / "status=invalid" / "violations=1" の 5 行である

  Scenario: 同じキーの重複で止めた回は --verbose でも info 行を出さない
    Given housekeep.env の 1 行目が HOUSEKEEP_RETENTION_DAYS=30、2 行目が HOUSEKEEP_RETENTION_DAYS=30 である
    When `validate-config.sh --housekeep /etc/relay-gate/housekeep.env --verbose` を実行する
    Then 終了コード 2 で stderr は "error: duplicate key key=HOUSEKEEP_RETENTION_DAYS lines=1,2 path: /etc/relay-gate/housekeep.env" の 1 行だけである(info 行は出ない)
    And stdout が "config=housekeep" / "path: /etc/relay-gate/housekeep.env" / "retention_days=-" / "status=invalid" / "violations=1" の 5 行である
