#!/usr/bin/env bash
# repository: 速報比較依頼(rapid_crosscheck_requests)の取り出し・状態の更新・参照。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.lease_and_poll.claim_rule・commands「rapid-crosscheck-worker.sh」(idempotency)・
#       「rapid-crosscheck-result.sh」/ _cross-cutting/datastore/rdb-schema.yaml rapid_crosscheck_requests
# 状態の更新は、状態と worker_id を条件にした UPDATE だけで行う。日時はホストで作った値を渡す。
# 依存: gateway/rdb_client.sh
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 期限が切れた未着手の依頼を戻してから、いちばん古い依頼を 1 件取り出す
# 引数: conn_ref worker_id now lease_until(ローカル日時)
# 戻り値: rdb_client_run と同じ。0 のとき RAPID_REQUEST_REPO_RELEASED に戻した件数、取り出せたら RAPID_REQUEST_REPO_RUN_ID と
#         RAPID_REQUEST_REPO_JOB_ID(取り出せなければ、どちらも空)
RAPID_REQUEST_REPO_RELEASED=0
RAPID_REQUEST_REPO_RUN_ID=""
RAPID_REQUEST_REPO_JOB_ID=""
rapid_request_repo_claim() {
  local rest
  RAPID_REQUEST_REPO_RELEASED=0
  RAPID_REQUEST_REPO_RUN_ID=""
  RAPID_REQUEST_REPO_JOB_ID=""
  rdb_client_run "$1" "WITH released AS (
  UPDATE rapid_crosscheck_requests SET status = 'REQUESTED', worker_id = NULL, lease_until = NULL
  WHERE status = 'CLAIMED' AND lease_until < :'now' AND started_at IS NULL RETURNING 1
) SELECT count(*) FROM released;
UPDATE rapid_crosscheck_requests SET status = 'CLAIMED', worker_id = :'worker_id', lease_until = :'lease_until'
WHERE run_id = (SELECT run_id FROM rapid_crosscheck_requests WHERE status = 'REQUESTED' ORDER BY requested_at, run_id LIMIT 1)
  AND status = 'REQUESTED'
RETURNING run_id || E'\\n' || job_id;" "worker_id=$2" "now=$3" "lease_until=$4" || return
  rest="$RDB_CLIENT_OUTPUT"$'\n'
  RAPID_REQUEST_REPO_RELEASED="${rest%%$'\n'*}"
  rest="${rest#*$'\n'}"
  RAPID_REQUEST_REPO_RUN_ID="${rest%%$'\n'*}"
  rest="${rest#*$'\n'}"
  RAPID_REQUEST_REPO_JOB_ID="${rest%$'\n'}"
}

# 取り出した依頼を比較中(RUNNING)にする
# 引数: conn_ref run_id worker_id now(ローカル日時)
# 戻り値: rdb_client_run と同じ。0 のとき、更新できたら RAPID_REQUEST_REPO_STARTED=true と依頼の値
#         (RAPID_REQUEST_REPO_BLUE_EXIT_CODE / GREEN_EXIT_CODE / PARAMETERS)、更新が 0 件なら false と今の状態(RAPID_REQUEST_REPO_STATUS)
RAPID_REQUEST_REPO_STARTED=false
RAPID_REQUEST_REPO_STATUS=""
RAPID_REQUEST_REPO_BLUE_EXIT_CODE=""
RAPID_REQUEST_REPO_GREEN_EXIT_CODE=""
RAPID_REQUEST_REPO_PARAMETERS=""
rapid_request_repo_start() {
  local rest
  rdb_client_run "$1" "UPDATE rapid_crosscheck_requests SET status = 'RUNNING', started_at = :'now'
WHERE run_id = :'run_id' AND status = 'CLAIMED' AND worker_id = :'worker_id'
RETURNING 'started' || E'\\n' || blue_exit_code || E'\\n' || green_exit_code || E'\\n' || parameters;
SELECT status FROM rapid_crosscheck_requests WHERE run_id = :'run_id';" "run_id=$2" "worker_id=$3" "now=$4" || return
  RAPID_REQUEST_REPO_STATUS="${RDB_CLIENT_OUTPUT##*$'\n'}"
  if [ "${RDB_CLIENT_OUTPUT%%$'\n'*}" != started ]; then
    RAPID_REQUEST_REPO_STARTED=false
    return 0
  fi
  RAPID_REQUEST_REPO_STARTED=true
  rest="${RDB_CLIENT_OUTPUT#*$'\n'}"
  RAPID_REQUEST_REPO_BLUE_EXIT_CODE="${rest%%$'\n'*}"
  rest="${rest#*$'\n'}"
  RAPID_REQUEST_REPO_GREEN_EXIT_CODE="${rest%%$'\n'*}"
  rest="${rest#*$'\n'}"
  RAPID_REQUEST_REPO_PARAMETERS="${rest%$'\n'*}"
}

# 比較中の依頼を終わらせる。同じトランザクションで、比較だけをやり直した run(元の run があり、slot 実行が無い)の並行稼働実行を COMPLETED にする。
# 比較ツールの出力は大きさに上限が無いので、引数でなくファイルから psql に読ませる(末尾の改行を失わないように 1 文字足して外す)
# 引数: conn_ref run_id worker_id now(ローカル日時)status(SUCCEEDED|FAILED) exit_code
#       error_summary(空なら標準エラーの先頭行) [stdout_file stderr_file](起動しなかったときは渡さない)
# 戻り値: rdb_client_run と同じ。0 のとき RAPID_REQUEST_REPO_FINISHED(true … 終わらせた / false … 0 件)、今の状態(RAPID_REQUEST_REPO_STATUS)、
#         RAPID_REQUEST_REPO_RUN_COMPLETED(並行稼働実行を COMPLETED にしたか)
RAPID_REQUEST_REPO_FINISHED=false
RAPID_REQUEST_REPO_RUN_COMPLETED=false
rapid_request_repo_finish() {
  local output=$'\n'
  # shellcheck disable=SC2016  # ` と $ は psql が起動するシェルが読む
  RELAY_GATE_STDOUT_FILE="${8:-/dev/null}" RELAY_GATE_STDERR_FILE="${9:-/dev/null}" \
    rdb_client_run "$1" '\set out `cat -- "$RELAY_GATE_STDOUT_FILE" && printf x`
\set err `cat -- "$RELAY_GATE_STDERR_FILE" && printf x`
'"UPDATE rapid_crosscheck_requests SET status = :'status', exit_code = CAST(:'exit_code' AS integer), completed_at = :'now',
  stdout = left(:'out', -1), stderr = left(:'err', -1),
  error_summary = CASE WHEN :'status' = 'SUCCEEDED' THEN NULL
    ELSE nullif(coalesce(nullif(:'error_summary', ''), left(split_part(left(:'err', -1), E'\\n', 1), 256)), '') END
WHERE run_id = :'run_id' AND status = 'RUNNING' AND worker_id = :'worker_id' RETURNING 'finished';
UPDATE parallel_runs SET status = 'COMPLETED', completed_at = :'now'
WHERE run_id = :'run_id' AND status = 'RUNNING' AND parent_run_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM slot_executions WHERE run_id = :'run_id')
  AND EXISTS (SELECT 1 FROM rapid_crosscheck_requests WHERE run_id = :'run_id' AND status IN ('SUCCEEDED', 'FAILED'))
RETURNING 'completed';
SELECT status FROM rapid_crosscheck_requests WHERE run_id = :'run_id';" \
    "run_id=$2" "worker_id=$3" "now=$4" "status=$5" "exit_code=$6" "error_summary=$7" || return
  output+="$RDB_CLIENT_OUTPUT"
  RAPID_REQUEST_REPO_FINISHED=false
  RAPID_REQUEST_REPO_RUN_COMPLETED=false
  if [[ "$output" == *$'\nfinished\n'* ]]; then
    RAPID_REQUEST_REPO_FINISHED=true
  fi
  if [[ "$output" == *$'\ncompleted\n'* ]]; then
    RAPID_REQUEST_REPO_RUN_COMPLETED=true
  fi
  RAPID_REQUEST_REPO_STATUS="${output##*$'\n'}"
}

# 依頼と両系の結果を読む
# 引数: conn_ref run_id with_output(true … 比較ツールの出力も読む)
# 戻り値: rdb_client_run と同じ / RDB_CLIENT_STATUS_NO_ROWS … 依頼が無い。
#         0 のとき RAPID_REQUEST_REPO_LINES に 9 行の `key=value`(と、with_output なら空行と出力の本文)
RAPID_REQUEST_REPO_LINES=""
rapid_request_repo_show() {
  rdb_client_run "$1" "SELECT 'run_id=' || request.run_id || E'\\njob_id=' || request.job_id || E'\\nrequest_status=' || request.status
  || E'\\nblue_status=' || coalesce(run.blue_status, '-') || E'\\ngreen_status=' || coalesce(run.green_status, '-')
  || E'\\nexit_code=' || coalesce(CAST(request.exit_code AS text), '-') || E'\\nworker_id=' || coalesce(request.worker_id, '-')
  || E'\\nrequested_at=' || to_char(request.requested_at, 'YYYY-MM-DD\"T\"HH24:MI:SS')
  || E'\\ncompleted_at=' || coalesce(to_char(request.completed_at, 'YYYY-MM-DD\"T\"HH24:MI:SS'), '-')
  || CASE WHEN :'with_output' = 'true' THEN E'\\n\\n--- stdout ---\\n' || regexp_replace(coalesce(request.stdout, ''), E'([^\\\\n])\$', E'\\\\1\\n')
    || E'--- stderr ---\\n' || coalesce(request.stderr, '') ELSE '' END
FROM rapid_crosscheck_requests AS request LEFT JOIN rapid_runs AS run ON run.run_id = request.run_id
WHERE request.run_id = :'run_id';" "run_id=$2" "with_output=$3" || return
  rdb_client_require_rows || return
  RAPID_REQUEST_REPO_LINES="$RDB_CLIENT_OUTPUT"
}
