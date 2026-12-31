#!/usr/bin/env bash
# repository: 確報比較依頼(final_crosscheck_requests)の登録・取り出し・状態の更新・参照。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.lease_and_poll.claim_rule・commands「final-crosscheck-runner.sh」
#       「final-crosscheck-worker.sh」(idempotency)/ _cross-cutting/datastore/rdb-schema.yaml final_crosscheck_requests
# 触れる表は final_crosscheck_requests だけ。日時はホストで作った値を渡す。
# 依存: gateway/rdb_client.sh。どの関数も、戻り値は rdb_client_run と同じ
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 引数: conn_ref final_crosscheck_id now(ローカル日時)
final_request_repo_insert() {
  rdb_client_run "$1" "INSERT INTO final_crosscheck_requests (final_crosscheck_id, status, requested_at) VALUES (:'id', 'REQUESTED', :'now');" "id=$2" "now=$3"
}

# 今の状態を FINAL_REQUEST_REPO_STATUS に載せる(依頼が無ければ RDB_CLIENT_STATUS_NO_ROWS)
# 引数: conn_ref final_crosscheck_id
FINAL_REQUEST_REPO_STATUS=""
final_request_repo_read_status() {
  rdb_client_run "$1" "SELECT status FROM final_crosscheck_requests WHERE final_crosscheck_id = :'id';" "id=$2" || return
  rdb_client_require_rows || return
  FINAL_REQUEST_REPO_STATUS="$RDB_CLIENT_OUTPUT"
}

# 保存された結果を 1 回で読む。NULL の終了コードは空、NULL の出力は 0 バイト
# (末尾の改行を失わないように 1 文字足して外す。2 つの出力の境目は、psql が出すバイト数で決める)
# 引数: conn_ref final_crosscheck_id
FINAL_REQUEST_REPO_EXIT_CODE=""
FINAL_REQUEST_REPO_STDOUT=""
FINAL_REQUEST_REPO_STDERR=""
final_request_repo_read_result() {
  local LC_ALL=C rest length
  rdb_client_run "$1" "SELECT status || E'\\n' || coalesce(CAST(exit_code AS text), '') || E'\\n'
  || octet_length(convert_to(coalesce(stdout, ''), pg_client_encoding())) || E'\\n' || coalesce(stdout, '') || coalesce(stderr, '') || 'x'
FROM final_crosscheck_requests WHERE final_crosscheck_id = :'id';" "id=$2" || return
  rdb_client_require_rows || return
  rest="${RDB_CLIENT_OUTPUT%x}"
  FINAL_REQUEST_REPO_STATUS="${rest%%$'\n'*}"
  rest="${rest#*$'\n'}"
  FINAL_REQUEST_REPO_EXIT_CODE="${rest%%$'\n'*}"
  rest="${rest#*$'\n'}"
  length="${rest%%$'\n'*}"
  rest="${rest#*$'\n'}"
  FINAL_REQUEST_REPO_STDOUT="${rest:0:length}"
  FINAL_REQUEST_REPO_STDERR="${rest:length}"
}

# 期限が切れた未着手の依頼を戻してから、いちばん古い依頼を 1 件取り出す
# 引数: conn_ref worker_id now lease_until(ローカル日時)
# 結果: FINAL_REQUEST_REPO_RELEASED に戻した件数、FINAL_REQUEST_REPO_ID に取り出した依頼(無ければ空)
FINAL_REQUEST_REPO_RELEASED=0
FINAL_REQUEST_REPO_ID=""
final_request_repo_claim() {
  local rest
  FINAL_REQUEST_REPO_RELEASED=0
  FINAL_REQUEST_REPO_ID=""
  rdb_client_run "$1" "WITH released AS (
  UPDATE final_crosscheck_requests SET status = 'REQUESTED', worker_id = NULL, lease_until = NULL
  WHERE status = 'CLAIMED' AND lease_until < :'now' AND started_at IS NULL RETURNING 1
) SELECT count(*) FROM released;
UPDATE final_crosscheck_requests SET status = 'CLAIMED', worker_id = :'worker_id', lease_until = :'lease_until'
WHERE final_crosscheck_id = (SELECT final_crosscheck_id FROM final_crosscheck_requests WHERE status = 'REQUESTED'
  ORDER BY requested_at, final_crosscheck_id LIMIT 1) AND status = 'REQUESTED'
RETURNING final_crosscheck_id;" "worker_id=$2" "now=$3" "lease_until=$4" || return
  rest="$RDB_CLIENT_OUTPUT"$'\n'
  FINAL_REQUEST_REPO_RELEASED="${rest%%$'\n'*}"
  rest="${rest#*$'\n'}"
  FINAL_REQUEST_REPO_ID="${rest%$'\n'}"
}

# 取り出した依頼を比較中(RUNNING)にする
# 引数: conn_ref final_crosscheck_id worker_id now
# 結果: FINAL_REQUEST_REPO_CHANGED(true … 更新した / false … 0 件)と、今の状態(FINAL_REQUEST_REPO_STATUS)
FINAL_REQUEST_REPO_CHANGED=false
final_request_repo_start() {
  rdb_client_run "$1" "UPDATE final_crosscheck_requests SET status = 'RUNNING', started_at = :'now'
WHERE final_crosscheck_id = :'id' AND status = 'CLAIMED' AND worker_id = :'worker_id' RETURNING 'changed';
SELECT status FROM final_crosscheck_requests WHERE final_crosscheck_id = :'id';" "id=$2" "worker_id=$3" "now=$4" || return
  final_request_repo_read_change
}

# 比較中の依頼を終わらせる。比較ツールの出力は大きさに上限が無いので、引数でなくファイルから psql に読ませる
# 引数: conn_ref final_crosscheck_id now status(SUCCEEDED|FAILED) exit_code error_summary(空可) [stdout_file stderr_file](起動しなかったときは渡さない)
# 結果: final_request_repo_start と同じ
final_request_repo_finish() {
  # shellcheck disable=SC2016  # ` と $ は psql が起動するシェルが読む
  RELAY_GATE_STDOUT_FILE="${7:-/dev/null}" RELAY_GATE_STDERR_FILE="${8:-/dev/null}" \
    rdb_client_run "$1" '\set out `cat -- "$RELAY_GATE_STDOUT_FILE" && printf x`
\set err `cat -- "$RELAY_GATE_STDERR_FILE" && printf x`
'"UPDATE final_crosscheck_requests SET status = :'status', exit_code = CAST(:'exit_code' AS integer), completed_at = :'now',
  stdout = left(:'out', -1), stderr = left(:'err', -1), error_summary = nullif(:'error_summary', '')
WHERE final_crosscheck_id = :'id' AND status = 'RUNNING' RETURNING 'changed';
SELECT status FROM final_crosscheck_requests WHERE final_crosscheck_id = :'id';" \
    "id=$2" "now=$3" "status=$4" "exit_code=$5" "error_summary=$6" || return
  final_request_repo_read_change
}

final_request_repo_read_change() {
  FINAL_REQUEST_REPO_CHANGED=false
  if [ "${RDB_CLIENT_OUTPUT%%$'\n'*}" = changed ]; then
    FINAL_REQUEST_REPO_CHANGED=true
  fi
  FINAL_REQUEST_REPO_STATUS="${RDB_CLIENT_OUTPUT##*$'\n'}"
}
