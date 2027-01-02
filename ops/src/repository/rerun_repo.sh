#!/usr/bin/env bash
# repository: リランのための管理 DB の参照と登録(並行稼働実行・slot 実行・速報実行・速報比較の依頼)。
# 仕様: docs/specs/latest/実行復旧業務/background 側リランフロー/元の execution-spec.json から復元して新しい run_id で起動する/tier-ops.md、
#       同 速報比較依頼だけを新規作成する/tier-ops.md の「データモデル変更」
# 日時はホストで作った値を渡す。
# 依存: gateway/rdb_client.sh。どの関数も、戻り値は rdb_client_run と同じ
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 直前の登録で、止まった文の表の名前
RERUN_REPO_FAILED_TABLE=""

# 登録する。どの文で止まったかを、文の前に出した `table=<表の名前>` の行で知る
# 引数: rdb_client_run と同じ
rerun_repo_insert() {
  local status=0 line
  RERUN_REPO_FAILED_TABLE=parallel_runs
  rdb_client_run "$@" || status=$?
  while IFS= read -r line; do
    [[ "$line" != table=* ]] || RERUN_REPO_FAILED_TABLE="${line#table=}"
  done <<<"$RDB_CLIENT_OUTPUT"
  return "$status"
}

# 並行稼働実行を STARTED で作る。parameters は元の run の値(行が無ければ params)。
# 元の run の行が無いとき(管理 DB を使わずに動いた run、保存期間を過ぎた run)は、外部キーを満たせないため parent_run_id を NULL にする
# 速報実行(rapid_runs)も同じトランザクションで作る(無いと、リランした slot の完了通知を登録できない)。リランしない側の slot の結果は、
# 元の run の行から引き継ぐ。成功していれば、リランした slot の成功で両系成功になり、速報比較の依頼が作られる
# 引数: conn_ref run_id source_run_id job_id params(JSON) execution_spec_uri requested_at リランしない側の slot(blue|green)
# 結果: RERUN_REPO_PARENT_RECORDED
RERUN_REPO_PARENT_RECORDED=true
rerun_repo_create_run() {
  RERUN_REPO_PARENT_RECORDED=true
  rerun_repo_insert "$1" "\\echo table=parallel_runs
INSERT INTO parallel_runs (run_id, parent_run_id, job_id, parameters, execution_spec_uri, status, requested_at, completed_at)
VALUES (:'run_id', (SELECT run_id FROM parallel_runs WHERE run_id = :'source'), :'job_id',
  coalesce((SELECT parameters FROM parallel_runs WHERE run_id = :'source'), :'params'), :'uri', 'STARTED', :'now', NULL)
RETURNING CASE WHEN parent_run_id IS NULL THEN 'no-parent' ELSE 'parent' END;
\\echo table=rapid_runs
INSERT INTO rapid_runs (run_id, ${8}_status, ${8}_completed_at, completion_status)
SELECT :'run_id', source.${8}_status, source.${8}_completed_at,
  CASE source.${8}_status WHEN 'SUCCEEDED' THEN 'ONE_COMPLETED' WHEN 'FAILED' THEN 'ANY_FAILED' ELSE 'PENDING' END
FROM (SELECT 1) AS one LEFT JOIN rapid_runs AS source ON source.run_id = :'source';" \
    "run_id=$2" "source=$3" "job_id=$4" "params=$5" "uri=$6" "now=$7" || return
  [[ $'\n'"$RDB_CLIENT_OUTPUT"$'\n' == *$'\nparent\n'* ]] || RERUN_REPO_PARENT_RECORDED=false
}

# slot 実行を RUNNING(pid は NULL)で作る
# 引数: conn_ref run_id slot artifact_dir started_at
rerun_repo_create_slot() {
  rdb_client_run "$1" "INSERT INTO slot_executions (run_id, slot, mode, pid, artifact_dir, status, exit_code, started_at, completed_at)
VALUES (:'run_id', :'slot', 'background', NULL, :'dir', 'RUNNING', NULL, :'now', NULL);" "run_id=$2" "slot=$3" "dir=$4" "now=$5"
}

# 引数: conn_ref run_id slot pid
rerun_repo_set_pid() {
  rdb_client_run "$1" "UPDATE slot_executions SET pid = CAST(:'pid' AS integer) WHERE run_id = :'run_id' AND slot = :'slot';" \
    "run_id=$2" "slot=$3" "pid=$4"
}

# 引数: conn_ref run_id
rerun_repo_mark_running() {
  rdb_client_run "$1" "UPDATE parallel_runs SET status = 'RUNNING' WHERE run_id = :'run_id' AND status = 'STARTED';" "run_id=$2"
}

# runner を起動できなかった slot 実行を閉じる
# 引数: conn_ref run_id slot now
rerun_repo_mark_failed() {
  rdb_client_run "$1" "UPDATE slot_executions SET status = 'FAILED', completed_at = :'now'
WHERE run_id = :'run_id' AND slot = :'slot' AND status = 'RUNNING';" "run_id=$2" "slot=$3" "now=$4"
}

# 速報比較の依頼の状態と job_id を読む(依頼が無ければ空)
# 引数: conn_ref run_id
RERUN_REPO_REQUEST_STATUS=""
RERUN_REPO_REQUEST_JOB_ID=""
rerun_repo_read_request() {
  RERUN_REPO_REQUEST_STATUS=""
  RERUN_REPO_REQUEST_JOB_ID=""
  rdb_client_run "$1" "SELECT status || '|' || job_id FROM rapid_crosscheck_requests WHERE run_id = :'run_id';" "run_id=$2" || return
  IFS='|' read -r RERUN_REPO_REQUEST_STATUS RERUN_REPO_REQUEST_JOB_ID <<<"$RDB_CLIENT_OUTPUT"
}

# run_id が管理 DB で使われているか
# 引数: conn_ref run_id
# 結果: RERUN_REPO_RUN_EXISTS
RERUN_REPO_RUN_EXISTS=false
rerun_repo_check_run() {
  RERUN_REPO_RUN_EXISTS=false
  rdb_client_run "$1" "SELECT 1 FROM parallel_runs WHERE run_id = :'run_id';" "run_id=$2" || return
  [ -z "$RDB_CLIENT_OUTPUT" ] || RERUN_REPO_RUN_EXISTS=true
}

# 速報比較の依頼を、元の依頼の値で作り直す(3 つの表を 1 トランザクションで)
# 引数: conn_ref run_id source_run_id now
rerun_repo_recreate_request() {
  rerun_repo_insert "$1" "\\echo table=parallel_runs
INSERT INTO parallel_runs (run_id, parent_run_id, job_id, parameters, execution_spec_uri, status, requested_at, completed_at)
SELECT :'run_id', run_id, job_id, parameters, execution_spec_uri, 'STARTED', :'now', NULL FROM parallel_runs WHERE run_id = :'source';
\\echo table=rapid_runs
INSERT INTO rapid_runs (run_id, blue_status, green_status, blue_completed_at, green_completed_at, completion_status)
VALUES (:'run_id', 'SUCCEEDED', 'SUCCEEDED', :'now', :'now', 'REQUEST_CREATED');
\\echo table=rapid_crosscheck_requests
INSERT INTO rapid_crosscheck_requests (run_id, job_id, parameters, blue_exit_code, green_exit_code, status, requested_at)
SELECT :'run_id', job_id, parameters, blue_exit_code, green_exit_code, 'REQUESTED', :'now' FROM rapid_crosscheck_requests WHERE run_id = :'source';
\\echo table=parallel_runs
UPDATE parallel_runs SET status = 'RUNNING' WHERE run_id = :'run_id' AND status = 'STARTED';" "run_id=$2" "source=$3" "now=$4"
}
