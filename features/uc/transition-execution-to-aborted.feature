# source: docs/specs/latest/実行復旧業務/実行中止フロー/実行を ABORTED へ遷移させる/spec.md#E2E完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 実行を ABORTED へ遷移させる

  Scenario: background かつ RUNNING の green を中止する(SPEC-010-01 / SPEC-010-03)
    Given RAPID_CROSSCHECK_MODE=background で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.mode が background、green/ に started-at.txt だけがある(exitcode.txt / aborted.txt なし)
    And slot_executions に run_id=20260830T113000-JOB001-3f9a1c2e slot=green mode=background status=RUNNING pid=12345 があり、parallel_runs の同 run_id の status が RUNNING である
    And テスト専用環境変数 RELAY_GATE_NOW=2026-08-30T12:40:00Z が設定されている
    And 運用者 ops01 が操作し、green の実装は実行中である
    When 運用者が `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行しプロンプトに `yes` と入力する
    Then 終了コード 0 で stdout の末尾 2 行が `status=ABORTED` と `aborted_at=2026-08-30T12:40:00` である
    And facade/20260830T113000-JOB001-3f9a1c2e/green/aborted.txt が存在し中身が `2026-08-30T12:40:00Z` の 1 行で、aborted.txt.tmp は残っていない
    And slot_executions の同行の status が ABORTED、completed_at が 2026-08-30T12:40:00(ローカル時刻。TZ=UTC 前提)である
    And parallel_runs の同 run_id の status が ABORTED である
    And 実行ログ abort-green.sh.log に `INFO status changed from=RUNNING to=ABORTED operator=ops01 answer=yes run_id=20260830T113000-JOB001-3f9a1c2e role=green` が残る
    And green の実装のプロセスグループは残っておらず、blue の実装は動き続けている

  Scenario: REQUESTED の速報比較依頼がある run を中止すると依頼も ABORTED になる(SPEC-010-01)
    # 競合窓の保険: 両系の完了通知で依頼が REQUESTED で作成された直後に slot を中止した競合窓を塞ぐ。dispatcher 側の中止済み run 判定と併用する
    Given RAPID_CROSSCHECK_MODE=background で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.mode が background、green slot が RUNNING(green/ に started-at.txt あり・exitcode.txt なし・aborted.txt なし)である
    And slot_executions に run_id=20260830T113000-JOB001-3f9a1c2e slot=green mode=background status=RUNNING があり、parallel_runs の同 run_id の status が RUNNING である
    And その run に rapid_crosscheck_requests の status=REQUESTED worker_id=NULL の速報比較依頼がある(dispatcher が中止直前に作成した競合ケース。成果物再確認の後に green の exitcode.txt 公開と dispatcher の COMMIT が割り込んだ状態を DB に再現する)
    And テスト専用環境変数 RELAY_GATE_NOW=2026-08-30T12:40:00Z が設定されている
    When 運用者 ops01 が `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行しプロンプトに `yes` と入力する
    Then 終了コード 0 で stdout の末尾 2 行が `status=ABORTED` と `aborted_at=2026-08-30T12:40:00` であり、依頼の状態は stdout に出ない
    And green/aborted.txt が公開され、slot_executions の同行と parallel_runs の同 run_id の status が ABORTED である
    And rapid_crosscheck_requests の同 run_id の status が ABORTED、completed_at が 2026-08-30T12:40:00 である
    And 実行ログ abort-green.sh.log に `INFO rapid request aborted run_id=20260830T113000-JOB001-3f9a1c2e from=REQUESTED to=ABORTED operator=ops01 answer=yes` が残る

  Scenario: 依頼作成直後に slot を中止すると依頼も ABORTED になり完了通知で再作成されない(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=background で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.mode が background、green/ に started-at.txt だけがある
    And slot_executions に run_id=20260830T113000-JOB001-3f9a1c2e slot=green mode=background status=RUNNING があり、parallel_runs の同 run_id の status が COMPLETED である(foreground の blue の中継が完了済み)
    And rapid_runs の同 run_id が completion_status=BOTH_SUCCEEDED で、両系の完了通知により rapid_crosscheck_requests に status=REQUESTED worker_id=NULL の速報比較依頼が作成された直後である(成果物再確認の後に green の exitcode.txt 公開と dispatcher の COMMIT が割り込んだ競合窓を DB に再現する)
    And テスト専用環境変数 RELAY_GATE_NOW=2026-08-30T12:40:00Z が設定されている
    When 運用者 ops01 が `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行しプロンプトに `yes` と入力する
    Then 終了コード 0 で green/aborted.txt が公開され、slot_executions の同行の status が ABORTED である
    And rapid_crosscheck_requests の同 run_id の status が ABORTED、completed_at が 2026-08-30T12:40:00 であり、parallel_runs の同 run_id は COMPLETED のままである
    And その後 green の完了通知(`rapid-crosscheck-runner.sh green-completed --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --exit-code 0`)を再送しても、対象 slot の slot 実行が ABORTED のため速報比較依頼は再作成されず、rapid_crosscheck_requests の同 run_id の行は ABORTED の 1 件のままである(UC「両系成功時に速報比較依頼を作成する」の条件「中止済み run の比較依頼作成除外」)

  Scenario Outline: CLAIMED または RUNNING の速報比較依頼は slot の中止では変更されない(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=background で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.blue.mode が background、blue/ に started-at.txt だけがある
    And slot_executions に run_id=20260830T113000-JOB001-3f9a1c2e slot=blue mode=background status=RUNNING がある
    And rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=<status> worker_id=<worker_id> started_at=<started_at> がある
    When 運用者が `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で blue/aborted.txt が公開され、slot_executions の同行の status が ABORTED である
    And rapid_crosscheck_requests の同 run_id の status が <status> のまま、completed_at は NULL のままである
    And 実行ログ abort-blue.sh.log に `rapid request aborted` を含む行は残らず、依頼の明示中止は abort-rapid-crosscheck.sh で行う

    Examples:
      | status  | worker_id | started_at          |
      | CLAIMED | worker-01 | NULL                |
      | RUNNING | worker-01 | 2026-08-30T11:46:00 |

  Scenario Outline: REQUESTED または CLAIMED の速報比較依頼を中止すると worker は比較を開始しない(SPEC-010-02)
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e job_id=JOB001 status=<status> worker_id=<worker_id> lease_until=<lease_until> started_at=NULL がある
    And parallel_runs の同 run_id の status が COMPLETED である(foreground 中継が完了済みの通常 run)
    And テスト専用環境変数 RELAY_GATE_NOW=2026-08-30T12:40:00Z が設定されている
    When 運用者 ops01 が `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行し、現在状態(status=<status>)の表示後のプロンプトに `yes` と入力する
    Then 終了コード 0 で stdout の末尾 2 行が `status=ABORTED` と `aborted_at=2026-08-30T12:40:00` である
    And rapid_crosscheck_requests の同行の status が ABORTED、completed_at が 2026-08-30T12:40:00 であり、parallel_runs の同 run_id は COMPLETED のままである
    And 実行ログ abort-rapid-crosscheck.sh.log に `INFO status changed from=<status> to=ABORTED operator=ops01 answer=yes run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck` が残る
    And その後 <worker_check> を行っても更新件数は 0 で、比較ツールは起動されず、同 run_id の依頼に比較結果(stdout / stderr / exit_code)は保存されない(UC「比較ツールでジョブ単位比較を実行して結果を登録する」)

    Examples:
      | status    | worker_id | lease_until         | worker_check |
      | REQUESTED | NULL      | NULL                | 別 worker worker-02 が claim の条件付き UPDATE(`SET status='CLAIMED', worker_id='worker-02', lease_until=? WHERE run_id=? AND status='REQUESTED'`) |
      | CLAIMED   | worker-01 | 2026-08-30T12:10:00 | claim 済み worker-01 が RUNNING への条件付き UPDATE(`WHERE run_id=? AND status='CLAIMED' AND worker_id='worker-01'`) |

  Scenario: RAPID_CROSSCHECK_MODE=off でも aborted.txt を書いて中止が成立する(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=off で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.blue.mode が background、blue/ に started-at.txt だけがある(exitcode.txt / aborted.txt なし)
    And テスト専用環境変数 RELAY_GATE_NOW=2026-08-30T12:40:00Z が設定されている
    When 運用者が `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行しプロンプトに `yes` と入力する
    Then 終了コード 0 で stdout の末尾 2 行が `status=ABORTED` と `aborted_at=2026-08-30T12:40:00` である
    And facade/20260830T113000-JOB001-3f9a1c2e/blue/aborted.txt が存在し中身が `2026-08-30T12:40:00Z` の 1 行である
    And 管理 DB への接続は行われず、stderr に `management db` を含む行は出ない
    And その後 `background-rerun.sh --source-run-id 20260830T113000-JOB001-3f9a1c2e --role blue` が事前検証(元状態 ABORTED)を通過する

  Scenario: RUNNING の速報比較依頼を中止する(SPEC-010-02)
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=RUNNING worker_id=worker-01 がある
    And parallel_runs の同 run_id の status が COMPLETED である(foreground 中継が完了済みの通常 run)
    When 運用者が `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で stdout に `status=ABORTED` が出る
    And rapid_crosscheck_requests の同行の status が ABORTED であり、parallel_runs の同 run_id の status は COMPLETED のままである

  Scenario: リランで再作成した速報比較依頼を中止すると parallel_runs も ABORTED になる
    Given `background-rerun.sh --role rapid-crosscheck` で作成された run_id=20260830T130000-JOB001-a1b2c3d4 の rapid_crosscheck_requests が status=RUNNING で、parallel_runs の同 run_id の status が RUNNING である
    When 運用者が `abort-rapid-crosscheck.sh --run-id 20260830T130000-JOB001-a1b2c3d4 --yes` を実行する
    Then 終了コード 0 で rapid_crosscheck_requests の同行の status が ABORTED、parallel_runs の同 run_id の status が ABORTED である

  Scenario: STARTED のまま残った parallel_runs も slot の中止に伴い ABORTED になる(SPEC-011-06)
    Given RAPID_CROSSCHECK_MODE=background で run_id=20260830T124500-JOB001-7b2d9e01 の parallel_runs の status が STARTED(background-rerun が RUNNING 更新前に落ちた)、slot_executions(run_id, green) が mode=background status=RUNNING pid=NULL、facade/20260830T124500-JOB001-7b2d9e01/green/ に started-at.txt だけがある
    When 運用者が `abort-green.sh --run-id 20260830T124500-JOB001-7b2d9e01 --yes` を実行する
    Then 終了コード 0 で green/aborted.txt が作成され、slot_executions の同行が ABORTED、parallel_runs の同 run_id が ABORTED である

  Scenario: aborted.txt があり管理 DB だけ RUNNING のままなら管理 DB だけ再適用する
    Given RAPID_CROSSCHECK_MODE=background で facade/20260830T113000-JOB001-3f9a1c2e/green/ に started-at.txt と aborted.txt(中身 2026-08-30T12:40:00Z)があり exitcode.txt は無い
    And slot_executions(run_id, green) の status が RUNNING のまま(前回の abort-green.sh が管理 DB 更新で 6 終了した)
    When 運用者が `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で stdout の末尾に `status=ABORTED` が出て、stderr に `warn: aborted.txt already published; management db updated` が出る
    And green/aborted.txt の中身は `2026-08-30T12:40:00Z` のまま書き直されず、slot_executions の同行の status が ABORTED である

  Scenario: RUNNING の確報比較依頼を中止する
    Given final_crosscheck_requests に final_crosscheck_id=20260830T020000-final-1a2b3c4d status=RUNNING がある
    When 運用者が `abort-final-crosscheck.sh --run-id 20260830T020000-final-1a2b3c4d --yes` を実行する
    Then 終了コード 0 で final_crosscheck_requests の同行の status が ABORTED である

  Scenario: foreground の blue を中止すると background の green も止まる(SPEC-010-01)
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.blue.mode が foreground、slots.green.mode が background で、両方の実装が実行中である
    When 運用者が `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で、blue と green の実装が止まり、blue/aborted.txt と green/aborted.txt が作成される
    And relay-gate.sh は終了コード 6 で終了し、標準エラーの最後の行が "relay-gate: status=aborted rerun=yes" で始まる

  Scenario: SSH 先の停止を確かめられなければ停止未確認にする(SPEC-010-03)
    Given blue(foreground)の実装が SSH 先で実行中で、SSH 先に接続できない
    When 運用者が `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 6 で終了し、blue/aborted.txt は作成されず、blue/outcome.txt の内容は "stop-unconfirmed" である

  Scenario Outline: 終端状態の速報比較依頼は状態を変更せずエラー終了する(SPEC-010-02)
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=<status> completed_at=2026-08-30T12:00:00 がある
    When 運用者が `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 3 で stderr に `error: request is not abortable run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck status=<status>` が出る
    And rapid_crosscheck_requests の同行の status は <status>、completed_at は 2026-08-30T12:00:00 のままで、parallel_runs も変わらない

    Examples:
      | status    |
      | SUCCEEDED |
      | FAILED    |
      | ABORTED   |

  Scenario Outline: RUNNING でない確報比較依頼は状態を変更せずエラー終了する(SPEC-010-02)
    Given final_crosscheck_requests に final_crosscheck_id=20260830T020000-final-1a2b3c4d status=<status> がある
    When 運用者が `abort-final-crosscheck.sh --run-id 20260830T020000-final-1a2b3c4d --yes` を実行する
    Then 終了コード 3 で stderr に `error: request is not abortable run_id=20260830T020000-final-1a2b3c4d role=final-crosscheck status=<status>` が出る
    And status は <status> のままである(REQUESTED / CLAIMED の確報比較依頼はジョブスケジューラの正規ジョブが同期 polling 中であり、runner 側の polling 上限 FINAL_POLL_LIMIT_SEC で扱う)

    Examples:
      | status    |
      | REQUESTED |
      | CLAIMED   |
      | SUCCEEDED |

  Scenario: 既に ABORTED の slot への再実行は中止不可として拒否する(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=background で facade/20260830T113000-JOB001-3f9a1c2e/green/ に started-at.txt と aborted.txt(中身 2026-08-30T12:40:00Z)があり exitcode.txt は無い
    And slot_executions に run_id=20260830T113000-JOB001-3f9a1c2e slot=green mode=background status=ABORTED completed_at=2026-08-30T12:40:00 がある
    When 運用者が `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を再実行する
    Then 終了コード 3 で stderr に `error: run is not abortable run_id=20260830T113000-JOB001-3f9a1c2e role=green mode=background status=ABORTED` が出る
    And green/aborted.txt の中身と slot_executions の completed_at は変わらない

  Scenario: off で既に aborted.txt がある slot への再実行は中止不可として拒否する
    Given RAPID_CROSSCHECK_MODE=off で facade/20260830T113000-JOB001-3f9a1c2e/blue/ に started-at.txt と aborted.txt があり exitcode.txt は無い
    When `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 3 で stderr に `error: run is not abortable run_id=20260830T113000-JOB001-3f9a1c2e role=blue mode=background status=ABORTED` が出て、aborted.txt は書き直されない

  Scenario: 直前に完了した slot への中止は競合として拒否する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.mode が background で、現在状態の表示時点では green/ に started-at.txt だけがあった
    And 現在状態の表示後、応答入力の前に runner が green/exitcode.txt(中身 0)を公開した
    When 運用者がプロンプトに `yes` と入力する
    Then yes 応答直後の成果物再確認で exitcode.txt を検出し、終了コード 3 で stderr に `error: run is not abortable (state changed concurrently) run_id=20260830T113000-JOB001-3f9a1c2e role=green` が出る
    And green/aborted.txt は作成されず、slot_executions の status は SUCCEEDED のままである

  Scenario: 管理 DB の更新に失敗しても aborted.txt は残し再適用を案内する
    Given RAPID_CROSSCHECK_MODE=background で facade/20260830T113000-JOB001-3f9a1c2e/green/ に started-at.txt だけがあり、管理 DB が接続を拒否する
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 6 で stderr に `error: management db update failed` で始まる 1 行と `hint: rerun abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e to reapply` が出る
    And green/aborted.txt は公開済みのまま残る
