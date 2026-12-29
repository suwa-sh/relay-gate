# source: docs/specs/latest/実行監視業務/background 実行監視フロー/hang_detect_limit_minutes をジョブごとに調整する/tier-facade.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: hang_detect_limit_minutes をジョブごとに調整する - facade / slot runner ティア

  Scenario: 変更後の run にだけ新しい上限が記録される
    Given green slot ジョブマップ(CSV。ヘッダー job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,map_version)の JOB001 行の hang_detect_limit_minutes が 60 で run_id=20260829T020000-JOB001-9c0d1e2f の execution-spec.json に 60 が記録されている
    And 運用者が同行を 90 に編集し map_version を v2 にして `validate-config.sh --job-map /etc/relay-gate/green-job-map.csv` が終了コード 0 で stdout に `map_version=v2` を出す
    When `facade.sh JOB001` を BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background で実行する
    Then 新しい run の execution-spec.json の green の hang_detect_limit_minutes は 90、map_version は v2 である
    And 20260829T020000-JOB001-9c0d1e2f の execution-spec.json は変更されていない

  Scenario: foreground slot の上限 0 が execution-spec.json に記録される
    Given blue slot ジョブマップの JOB001 行の hang_detect_limit_minutes が 0 である
    When `facade.sh JOB001` を BLUE_MODE=foreground GREEN_MODE=background で実行する
    Then execution-spec.json の blue の hang_detect_limit_minutes は 0 である

  Scenario: 不正な上限値はジョブマップ検証で拒否される
    Given green slot ジョブマップの JOB001 行の hang_detect_limit_minutes を abc に編集した
    When `validate-config.sh --job-map /etc/relay-gate/green-job-map.csv` を実行する
    Then 終了コード 2 で stderr に `error: hang_detect_limit_minutes is not a non-negative integer line=2 job_id=JOB001 value=abc` が出る
