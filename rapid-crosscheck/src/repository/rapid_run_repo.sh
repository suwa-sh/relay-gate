#!/usr/bin/env bash
# repository: 速報実行(rapid_runs)への完了結果の登録と、速報比較依頼(rapid_crosscheck_requests)の作成。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/両系成功時に速報比較依頼を作成する/tier-rapid-crosscheck.md「UC ロジック」/
#       _cross-cutting/api/cli-command-contract.yaml commands「rapid-crosscheck-runner.sh」(idempotency・request_creation_matrix)
# 登録・判定・依頼の作成を 1 つのトランザクションで行う。判定は行をロックしたまま行う必要があるため、SQL の中で行う。
# ロックの順: rapid_runs → parallel_runs → 依頼。対象 slot の slot_executions は読むだけ。
# 依存: gateway/rdb_client.sh
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 完了結果を登録し、両系成功なら依頼を作る
# 引数: conn_ref run_id role status(SUCCEEDED|FAILED) now(ローカル日時)
# 戻り値: rdb_client_run と同じ。0 のとき RAPID_RUN_REPO_RESULT に次の添字で値を載せる
#   registered(t … 登録した / f … 登録済み)・from・to(completion_status)・created(依頼を作ったか)・exists(依頼がすでにあったか)・
#   aborted(parallel_run / slot_execution / 空)・job_id。run_id の行が無ければ空
# RAPID_RUN_REPO_STEP: 失敗したときに、行っていた処理(update … 完了結果の登録 / dispatch … 判定と依頼の作成)
declare -gA RAPID_RUN_REPO_RESULT=()
RAPID_RUN_REPO_STEP=""
rapid_run_repo_complete() {
  local status=0 line sql role="$3"
  sql="\\echo step=update
SELECT count(*) > 0 AS found FROM (SELECT 1 FROM rapid_runs WHERE run_id = :'run_id' FOR UPDATE) AS run \\gset
\\if :found
WITH updated AS (
  UPDATE rapid_runs SET ${role}_status = :'status', ${role}_completed_at = :'now'
  WHERE run_id = :'run_id' AND ${role}_status IS NULL RETURNING 1
) SELECT count(*) > 0 AS registered FROM updated \\gset
\\echo step=dispatch
SELECT job_id, status AS run_status FROM parallel_runs WHERE run_id = :'run_id' FOR UPDATE \\gset
SELECT count(*) > 0 AS slot_aborted FROM slot_executions WHERE run_id = :'run_id' AND slot = :'role' AND status = 'ABORTED' \\gset
SELECT CASE WHEN :'run_status' = 'ABORTED' THEN 'parallel_run' WHEN :'slot_aborted' THEN 'slot_execution' ELSE '' END AS aborted \\gset
SELECT count(*) > 0 AS exists FROM rapid_crosscheck_requests WHERE run_id = :'run_id' \\gset
SELECT completion_status AS from_status,
  coalesce(blue_status = 'SUCCEEDED' AND green_status = 'SUCCEEDED', false) AND NOT :'exists' AND :'aborted' = '' AS created,
  CASE
    WHEN :'exists' THEN 'REQUEST_CREATED'
    WHEN blue_status = 'FAILED' OR green_status = 'FAILED' THEN 'ANY_FAILED'
    WHEN blue_status IS NULL AND green_status IS NULL THEN 'PENDING'
    WHEN blue_status IS NULL OR green_status IS NULL THEN 'ONE_COMPLETED'
    WHEN :'aborted' = '' THEN 'REQUEST_CREATED'
    ELSE 'BOTH_SUCCEEDED'
  END AS to_status
FROM rapid_runs WHERE run_id = :'run_id' \\gset
\\if :created
INSERT INTO rapid_crosscheck_requests (run_id, job_id, parameters, blue_exit_code, green_exit_code, status, requested_at)
SELECT run_id, job_id, parameters, 0, 0, 'REQUESTED', :'now' FROM parallel_runs WHERE run_id = :'run_id';
\\endif
UPDATE rapid_runs SET completion_status = :'to_status' WHERE run_id = :'run_id' AND completion_status <> :'to_status';
\\echo registered=:registered
\\echo from=:from_status
\\echo to=:to_status
\\echo created=:created
\\echo exists=:exists
\\echo aborted=:aborted
\\echo job_id=:job_id
\\endif"
  RAPID_RUN_REPO_RESULT=()
  RAPID_RUN_REPO_STEP=""
  rdb_client_run "$1" "$sql" "run_id=$2" "role=$role" "status=$4" "now=$5" || status=$?
  while IFS= read -r line; do
    if [[ "$line" == step=* ]]; then
      RAPID_RUN_REPO_STEP="${line#step=}"
    elif [ -n "$line" ] && [ "$status" -eq 0 ]; then
      RAPID_RUN_REPO_RESULT["${line%%=*}"]="${line#*=}"
    fi
  done <<<"$RDB_CLIENT_OUTPUT"
  return "$status"
}
