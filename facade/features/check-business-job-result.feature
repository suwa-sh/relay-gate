# source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/業務ジョブの実行結果を確認する/tier-facade.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 業務ジョブの実行結果を確認する - facade / slot runner ティア

  Scenario: facade_sh の応答は foreground の 3 ファイル以外を含まない
    Given feature-flag.env に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off がある
    And スタブ runner は blue/stdout.log に "blue ok"、green/stdout.log に "green ok" を書き、両 slot とも stderr.log(空)と exitcode.txt に 0 を書く
    When `facade.sh JOB001` を実行する
    Then stdout は "blue ok" のみで、"green ok" と "run_id" と "info:" を含まない

  Scenario: facade_sh の応答は運用モードを切り替えても同じ 3 チャネルである
    Given feature-flag.env を BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off に変更した
    And スタブ runner は green/stdout.log に "green ok"、stderr.log(空)、exitcode.txt に 0 を書く
    When `facade.sh JOB001` を実行する
    Then stdout は "green ok"、stderr は空、終了コードは 0 である

  Scenario: facade_sh の relay-gate 側エラーは stderr が error: で始まる
    Given feature-flag.env に BLUE_MODE=foreground GREEN_MODE=foreground がある
    When `facade.sh JOB001` を実行する
    Then 終了コード 2 で stderr の 1 行目は "error: " で始まる
