#!/usr/bin/env bash
# repository: 中止のための管理 DB の参照と更新(slot 実行・並行稼働実行・比較の依頼)。
# 仕様: docs/specs/latest/実行復旧業務/実行中止フロー/実行を ABORTED へ遷移させる/tier-ops.md「スクリプトごとの対象と更新」
# 更新はどれも、今の状態を WHERE 句で確かめる(ほかの操作と重なっても、2 回は書かない)。日時はホストで作った値を渡す。
# 依存: gateway/rdb_client.sh。どの関数も、戻り値は rdb_client_run と同じ
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# slot の runner の番号と状態、並行稼働実行の状態を読む(行が無ければ空)
# 引数: conn_ref run_id slot
ABORT_REPO_PID=""
ABORT_REPO_SLOT_STATUS=""
ABORT_REPO_RUN_STATUS=""
abort_repo_read_slot() {
  ABORT_REPO_PID=""
  ABORT_REPO_SLOT_STATUS=""
  ABORT_REPO_RUN_STATUS=""
  rdb_client_run "$1" "SELECT coalesce((SELECT coalesce(CAST(pid AS text), '') || '|' || status FROM slot_executions WHERE run_id = :'run_id' AND slot = :'slot'), '|')
  || '|' || coalesce((SELECT status FROM parallel_runs WHERE run_id = :'run_id'), '');" "run_id=$2" "slot=$3" || return
  IFS='|' read -r ABORT_REPO_PID ABORT_REPO_SLOT_STATUS ABORT_REPO_RUN_STATUS <<<"$RDB_CLIENT_OUTPUT"
}

# slot の中止を、1 トランザクションで記録する。並行稼働実行の行は、状態によらずロックする
# (同じ行をロックする rapid-crosscheck-runner.sh と順番に進め、直前に作られた比較の依頼を取りこぼさない)
# 引数: conn_ref run_id slot now
# 結果: ABORT_REPO_SLOT_CHANGED … slot 実行を更新した / ABORT_REPO_REQUEST_CHANGED … 未着手の速報比較の依頼も中止した
ABORT_REPO_SLOT_CHANGED=false
ABORT_REPO_REQUEST_CHANGED=false
abort_repo_abort_slot() {
  ABORT_REPO_SLOT_CHANGED=false
  ABORT_REPO_REQUEST_CHANGED=false
  rdb_client_run "$1" "UPDATE slot_executions SET status = 'ABORTED', completed_at = :'now' WHERE run_id = :'run_id' AND slot = :'slot' AND status = 'RUNNING' RETURNING 'slot';
SELECT 1 FROM parallel_runs WHERE run_id = :'run_id' FOR UPDATE;
UPDATE parallel_runs SET status = 'ABORTED', completed_at = :'now' WHERE run_id = :'run_id' AND status IN ('STARTED', 'RUNNING');
UPDATE rapid_crosscheck_requests SET status = 'ABORTED', completed_at = :'now' WHERE run_id = :'run_id' AND status = 'REQUESTED' RETURNING 'request';" \
    "run_id=$2" "slot=$3" "now=$4" || return
  [[ $'\n'"$RDB_CLIENT_OUTPUT"$'\n' != *$'\nslot\n'* ]] || ABORT_REPO_SLOT_CHANGED=true
  [[ $'\n'"$RDB_CLIENT_OUTPUT"$'\n' != *$'\nrequest\n'* ]] || ABORT_REPO_REQUEST_CHANGED=true
}

# 比較の依頼を読む(依頼が無ければ RDB_CLIENT_STATUS_NO_ROWS。値が無い列は `-`)
# 引数: conn_ref role id
ABORT_REPO_REQUEST_JOB_ID=""
ABORT_REPO_REQUEST_STATUS=""
ABORT_REPO_REQUEST_WORKER_ID=""
ABORT_REPO_REQUEST_LEASE_UNTIL=""
ABORT_REPO_REQUEST_STARTED_AT=""
abort_repo_read_request() {
  local job_id=job_id from="rapid_crosscheck_requests WHERE run_id"
  if [ "$2" = final-crosscheck ]; then
    job_id="'-'"
    from="final_crosscheck_requests WHERE final_crosscheck_id"
  fi
  rdb_client_run "$1" "SELECT $job_id || '|' || status || '|' || coalesce(worker_id, '-')
  || '|' || coalesce(to_char(lease_until, 'YYYY-MM-DD\"T\"HH24:MI:SS'), '-') || '|' || coalesce(to_char(started_at, 'YYYY-MM-DD\"T\"HH24:MI:SS'), '-')
FROM $from = :'id';" "id=$3" || return
  rdb_client_require_rows || return
  IFS='|' read -r ABORT_REPO_REQUEST_JOB_ID ABORT_REPO_REQUEST_STATUS ABORT_REPO_REQUEST_WORKER_ID ABORT_REPO_REQUEST_LEASE_UNTIL \
    ABORT_REPO_REQUEST_STARTED_AT <<<"$RDB_CLIENT_OUTPUT"
}

# 比較の依頼を中止する。速報では、並行稼働実行が終わっていなければ併せて中止する(どちらも 1 つの文なので、依頼が 0 件なら何も変わらない)
# 引数: conn_ref role id now
# 結果: ABORT_REPO_REQUEST_CHANGED と、更新した後の状態(ABORT_REPO_REQUEST_STATUS)
abort_repo_abort_request() {
  local sql
  ABORT_REPO_REQUEST_CHANGED=false
  if [ "$2" = final-crosscheck ]; then
    sql="UPDATE final_crosscheck_requests SET status = 'ABORTED', completed_at = :'now' WHERE final_crosscheck_id = :'id' AND status = 'RUNNING' RETURNING 'changed';
SELECT status FROM final_crosscheck_requests WHERE final_crosscheck_id = :'id';"
  else
    sql="WITH request AS (
  UPDATE rapid_crosscheck_requests SET status = 'ABORTED', completed_at = :'now' WHERE run_id = :'id' AND status IN ('REQUESTED', 'CLAIMED', 'RUNNING') RETURNING run_id
), run AS (
  UPDATE parallel_runs SET status = 'ABORTED', completed_at = :'now' WHERE run_id IN (SELECT run_id FROM request) AND status IN ('STARTED', 'RUNNING') RETURNING run_id
) SELECT 'changed' FROM request;
SELECT status FROM rapid_crosscheck_requests WHERE run_id = :'id';"
  fi
  rdb_client_run "$1" "$sql" "id=$3" "now=$4" || return
  if [ "${RDB_CLIENT_OUTPUT%%$'\n'*}" = changed ]; then
    ABORT_REPO_REQUEST_CHANGED=true
  fi
  ABORT_REPO_REQUEST_STATUS="${RDB_CLIENT_OUTPUT##*$'\n'}"
}
