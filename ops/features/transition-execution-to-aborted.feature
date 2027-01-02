# source: docs/specs/latest/実行復旧業務/実行中止フロー/実行を ABORTED へ遷移させる/tier-ops.md#ティア完了条件(BDD)
# 転写: 仕様の gherkin のブロックを意訳せず結合
Feature: 実行を ABORTED へ遷移させる - 実行監視・復旧ティア

  Scenario: abort-green.sh が aborted.txt を公開してから slot と parallel_run を ABORTED にする
    Given RAPID_CROSSCHECK_MODE=background で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.mode が background、green/ に started-at.txt だけがある
    And slot_executions に run_id=20260830T113000-JOB001-3f9a1c2e slot=green mode=background status=RUNNING があり parallel_runs の同 run_id が RUNNING である
    And テスト専用環境変数 RELAY_GATE_NOW=2026-08-30T12:40:00Z が設定されている
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で stdout の末尾が `status=ABORTED` と `aborted_at=2026-08-30T12:40:00` の 2 行である
    And green/aborted.txt の中身が `2026-08-30T12:40:00Z` の 1 行で aborted.txt.tmp は無く、実行ログ上で aborted.txt の mv が管理 DB の UPDATE より前に記録されている
    And slot_executions(run_id, green).status=ABORTED, completed_at=2026-08-30T12:40:00 かつ parallel_runs(run_id).status=ABORTED である

  Scenario: abort-green.sh は REQUESTED の速報比較依頼を同一トランザクションで ABORTED にする(SPEC-010-01)
    # 競合窓の保険: 両系の完了通知で依頼が REQUESTED で作成された直後に slot を中止した競合窓を塞ぐ。dispatcher 側の中止済み run 判定と併用する
    Given RAPID_CROSSCHECK_MODE=background で green slot が RUNNING(green/ に started-at.txt あり・exitcode.txt なし)、slot_executions(run_id, green).status=RUNNING、parallel_runs(run_id).status=RUNNING である
    And その run に rapid_crosscheck_requests(run_id).status=REQUESTED worker_id=NULL の速報比較依頼がある(dispatcher が中止直前に作成した競合ケース)
    And テスト専用環境変数 RELAY_GATE_NOW=2026-08-30T12:40:00Z が設定されている
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes --verbose` を実行する
    Then 終了コード 0 で rapid_crosscheck_requests(run_id).status=ABORTED, completed_at=2026-08-30T12:40:00 であり、slot_executions / parallel_runs / rapid_crosscheck_requests の UPDATE は 1 つのトランザクションで COMMIT されている
    And 実行ログに `INFO rapid request aborted run_id=20260830T113000-JOB001-3f9a1c2e from=REQUESTED to=ABORTED operator=ops01 answer=yes(--yes)` を含む行が残り、stderr に `info: rapid request aborted run_id=20260830T113000-JOB001-3f9a1c2e` が出る
    And stdout の末尾は `status=ABORTED` と `aborted_at=2026-08-30T12:40:00` の 2 行で、依頼の状態を示す行は無い

  Scenario Outline: abort-blue.sh は CLAIMED / RUNNING の速報比較依頼を変更せず 0 件を正常とする(SPEC-010-01)
    Given RAPID_CROSSCHECK_MODE=background で blue/ に started-at.txt だけがあり、slot_executions(run_id, blue).status=RUNNING である
    And rapid_crosscheck_requests(run_id).status=<status> worker_id=<worker_id> started_at=<started_at> である
    When `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で blue/aborted.txt が公開され、slot_executions(run_id, blue).status=ABORTED である
    And rapid_crosscheck_requests(run_id).status は <status> のまま(条件付き UPDATE の更新件数 0)で completed_at は NULL のまま、実行ログに `rapid request aborted` を含む行も `WARN` 行も残らない

    Examples:
      | status  | worker_id | started_at          |
      | CLAIMED | worker-01 | NULL                |
      | RUNNING | worker-01 | 2026-08-30T11:46:00 |

  Scenario: abort-green.sh は速報比較依頼が無い run でも 0 件を正常として終了コード 0
    Given RAPID_CROSSCHECK_MODE=background で green/ に started-at.txt だけがあり、slot_executions(run_id, green).status=RUNNING で、rapid_crosscheck_requests に同 run_id の行が無い(両系完了前)
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で green/aborted.txt が公開され、実行ログに `rapid request aborted` を含む行は残らない

  Scenario: abort-blue.sh は RAPID_CROSSCHECK_MODE=off では aborted.txt だけを書いて終了コード 0
    Given RAPID_CROSSCHECK_MODE=off で facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.blue.mode が background、blue/ に started-at.txt だけがある
    And テスト専用環境変数 RELAY_GATE_NOW=2026-08-30T12:40:00Z が設定されている
    When `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で stdout の末尾が `status=ABORTED` と `aborted_at=2026-08-30T12:40:00` で、blue/aborted.txt の中身が `2026-08-30T12:40:00Z` である
    And 管理 DB への接続は行われない

  Scenario: abort-blue.sh は foreground の処理を止め、同じ run の background も止める
    Given facade/20260830T113000-JOB001-3f9a1c2e/ の blue(foreground)と green(background)がどちらも実行中である
    When `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then blue と green の実装のプロセスグループが消え、両方の aborted.txt があり、終了コード 0 で終了する

  Scenario: abort-green.sh は停止を確かめられなければ中止を記録しない
    Given green が SSH 先で実行中で、接続先に接続できない
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 6 で終了し、green/aborted.txt は無く、green/outcome.txt は stop-unconfirmed である

  Scenario: abort-blue.sh は slots.blue 節が無い(off の)slot を拒否する
    Given facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に slots.blue 節が無い(BLUE_MODE=off で起動された run)
    When `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 3 で stderr に `error: run is not abortable run_id=20260830T113000-JOB001-3f9a1c2e role=blue mode=off status=-` が出て、blue/aborted.txt は作成されない

  Scenario: abort-green.sh は started-at.txt が無い(未起動の)slot を拒否する
    Given facade/20260830T124500-JOB001-7b2d9e01/execution-spec.json の slots.green.mode が background で、green/ に started-at.txt が無い
    When `abort-green.sh --run-id 20260830T124500-JOB001-7b2d9e01 --yes` を実行する
    Then 終了コード 3 で stderr に `error: run is not abortable run_id=20260830T124500-JOB001-7b2d9e01 role=green mode=background status=-` が出て、aborted.txt は作成されない

  Scenario: abort-green.sh は管理 DB の UPDATE が 0 件でも aborted.txt を正本として終了コード 0
    Given RAPID_CROSSCHECK_MODE=background で green/ に started-at.txt だけがあり、slot_executions(run_id, green).status が SUCCEEDED(管理 DB 側だけ先に終端していた)である
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で green/aborted.txt が公開され、実行ログに `WARN management db not updated run_id=20260830T113000-JOB001-3f9a1c2e role=green` が残る

  Scenario: abort-green.sh は管理 DB 失敗でも aborted.txt を残して終了コード 6
    Given RAPID_CROSSCHECK_MODE=background で green/ に started-at.txt だけがあり、管理 DB が接続を拒否する
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 6 で stderr に `error: management db update failed` で始まる 1 行と `hint: rerun abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e to reapply` が出て、green/aborted.txt は残る

  Scenario: abort-green.sh は aborted.txt 公開済みで管理 DB が RUNNING のままなら管理 DB だけを再適用する
    Given RAPID_CROSSCHECK_MODE=background で green/ に started-at.txt と aborted.txt(中身 2026-08-30T12:40:00Z)があり、slot_executions(run_id, green).status が RUNNING である
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で stdout の末尾に `status=ABORTED`、stderr に `warn: aborted.txt already published; management db updated` が出る
    And green/aborted.txt の mtime と中身は変わらず、slot_executions(run_id, green).status=ABORTED である

  Scenario: abort-rapid-crosscheck.sh は COMPLETED の parallel_runs を変更しない
    Given rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=RUNNING があり parallel_runs の同 run_id が COMPLETED である
    When `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 0 で rapid_crosscheck_requests(run_id).status=ABORTED かつ parallel_runs(run_id).status=COMPLETED のまま(併更新 0 件で COMMIT)である

  Scenario Outline: abort-rapid-crosscheck.sh は REQUESTED / CLAIMED の依頼を status IN 条件付き UPDATE で ABORTED にする(SPEC-010-02)
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e job_id=JOB001 status=<status> worker_id=<worker_id> lease_until=<lease_until> started_at=NULL があり parallel_runs の同 run_id が COMPLETED である
    And テスト専用環境変数 RELAY_GATE_NOW=2026-08-30T12:40:00Z が設定されている
    When TTY から `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行し、現在状態 7 行の表示後のプロンプトに `yes` と入力する
    Then 終了コード 0 で発行された SQL が `UPDATE rapid_crosscheck_requests SET status = 'ABORTED', completed_at = ? WHERE run_id = ? AND status IN ('REQUESTED', 'CLAIMED', 'RUNNING')` と `UPDATE parallel_runs ... WHERE run_id = ? AND status IN ('STARTED', 'RUNNING')` の順で 1 トランザクションに含まれ、前者の更新件数が 1、後者が 0 で COMMIT されている
    And rapid_crosscheck_requests(run_id).status=ABORTED, completed_at=2026-08-30T12:40:00 で、実行ログに `INFO status changed from=<status> to=ABORTED operator=ops01 answer=yes run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck` が残る
    And <worker_check> の更新件数は 0 で、比較ツールは起動されない

    Examples:
      | status    | worker_id | lease_until         | worker_check |
      | REQUESTED | NULL      | NULL                | 別 worker worker-02 がその後に発行する claim `UPDATE rapid_crosscheck_requests SET status = 'CLAIMED', worker_id = 'worker-02', lease_until = ? WHERE run_id = ? AND status = 'REQUESTED'` |
      | CLAIMED   | worker-01 | 2026-08-30T12:10:00 | claim 済み worker-01 がその後に発行する `UPDATE rapid_crosscheck_requests SET status = 'RUNNING', started_at = ? WHERE run_id = ? AND status = 'CLAIMED' AND worker_id = 'worker-01'` |

  Scenario: abort-rapid-crosscheck.sh は REQUESTED の依頼でも停止確認を省略しない
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=REQUESTED worker_id=NULL がある
    When TTY から `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行し stdin に `no` を入力する
    Then stderr に `対象ジョブのプロセスは強制終了してありますか？ [yes/no]: ` が出て終了コード 3 で、rapid_crosscheck_requests(run_id).status は REQUESTED のままである

  Scenario Outline: abort-rapid-crosscheck.sh は終端状態の依頼を状態を変更せず拒否する(SPEC-010-02)
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=<status> completed_at=2026-08-30T12:00:00 がある
    When `abort-rapid-crosscheck.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を実行する
    Then 終了コード 3 で stderr に `error: request is not abortable run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck status=<status>` が出る
    And UPDATE は発行されず、status は <status>、completed_at は 2026-08-30T12:00:00 のままである

    Examples:
      | status    |
      | SUCCEEDED |
      | FAILED    |
      | ABORTED   |

  Scenario: abort-rapid-crosscheck.sh は表示後に終端した依頼を競合として拒否する
    Given RAPID_CROSSCHECK_MODE=background で rapid_crosscheck_requests に run_id=20260830T113000-JOB001-3f9a1c2e status=RUNNING worker_id=worker-01 があり、現在状態の表示後・応答入力の前に worker が同行を SUCCEEDED に終端した
    When 運用者がプロンプトに `yes` と入力する
    Then 条件付き UPDATE(`status IN ('REQUESTED', 'CLAIMED', 'RUNNING')`)の更新件数が 0 で ROLLBACK され、終了コード 3 で stderr に `error: request is not abortable (state changed concurrently) run_id=20260830T113000-JOB001-3f9a1c2e role=rapid-crosscheck status=SUCCEEDED` が出る
    And 実行ログに `WARN abort conflict updated_rows=0` が残り、status は SUCCEEDED のままである

  Scenario Outline: abort-final-crosscheck.sh は RUNNING でない確報比較依頼を状態を変更せず拒否する(SPEC-010-02)
    Given final_crosscheck_requests に final_crosscheck_id=20260830T020000-final-1a2b3c4d status=<status> がある
    When `abort-final-crosscheck.sh --run-id 20260830T020000-final-1a2b3c4d --yes` を実行する
    Then 終了コード 3 で stderr に `error: request is not abortable run_id=20260830T020000-final-1a2b3c4d role=final-crosscheck status=<status>` が出て、UPDATE は発行されず status は <status> のままである

    Examples:
      | status    |
      | REQUESTED |
      | CLAIMED   |
      | SUCCEEDED |

  Scenario: 同じ run に 2 つの abort-green.sh が同時に走っても管理 DB の更新は 1 回だけ
    Given RAPID_CROSSCHECK_MODE=background で green/ に started-at.txt だけがあり slot_executions(run_id, green).status=RUNNING である
    When `abort-green.sh --run-id 20260830T113000-JOB001-3f9a1c2e --yes` を 2 プロセス同時に実行する
    Then green/aborted.txt は 1 つだけ存在し、slot_executions の UPDATE の更新件数の合計は 1 で、実行ログに `status changed from=RUNNING to=ABORTED` は 1 行だけ残る
    And 他方は終了コード 3(再確認で aborted.txt を検出。stderr に `(state changed concurrently)`)または終了コード 0(実行ログに `WARN management db not updated`)のいずれかで終わる

  Scenario: 管理 DB の UPDATE 失敗は終了コード 6(依頼系)
    Given 管理 DB が接続を拒否する
    When `abort-final-crosscheck.sh --run-id 20260830T020000-final-1a2b3c4d --yes` を実行する
    Then 終了コード 6 で stderr に `error: management db` で始まる 1 行が出る

  Scenario: abort-blue.sh は別のコンテナで動く run を停止の印で止める
    Given 本番のコンテナで blue の runner と実装が実行中で、abort-blue.sh は同じ成果物の置き場をマウントした別のコンテナから使う
    When `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行し yes を応答する
    Then blue/stop-requested.txt を見た runner が実装を止めて blue/aborted.txt を公開し、abort-blue.sh は終了コード 0 で終わる

  Scenario: abort-blue.sh は確かめられない番号へシグナルを送らない
    Given runner は消えており、impl-process.txt の番号は別のホストのものである
    When `abort-blue.sh --run-id 20260830T113000-JOB001-3f9a1c2e` を実行し yes を応答する
    Then どのプロセスにもシグナルを送らず、終了コード 6 で終わり、blue/outcome.txt は stop-unconfirmed である
