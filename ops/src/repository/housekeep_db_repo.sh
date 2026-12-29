#!/usr/bin/env bash
# repository: ハウスキープが使う管理 DB の行の読み取りと削除(ハウスキープ専用 DB ロールの接続)。
# 仕様: docs/specs/latest/ハウスキープ業務/ハウスキープフロー/成果物と管理 DB の履歴を削除する/tier-ops.md「単位の管理 DB の削除」/
#       _cross-cutting/datastore/rdb-schema.yaml(db_roles の housekeep_del は SELECT と DELETE だけ)
# 値は SQL の文字列へ連結せず、変数で渡す。この層はメッセージを出さない。
# 依存: gateway/rdb_client.sh
# shellcheck disable=SC2034  # 結果のグローバル(usecase が読む)

# 1 回の呼び出しを打ち切る秒数(管理 DB が応答しないときに、定期ジョブが終わらなくなることを防ぐ)
HOUSEKEEP_DB_LIMIT_SEC=300

# housekeep_db_repo_load の結果(添字は run_id)。日時は yyyy-mm-ddThh:mm:ss、NULL は `-`
declare -gA HOUSEKEEP_DB_PARALLEL_RUNS=() # 「状態 completed_at」
declare -gA HOUSEKEEP_DB_PARENTS=()       # parent_run_id(無ければ添字も無い)
declare -gA HOUSEKEEP_DB_SLOTS=()         # 「mode 状態 completed_at」(行は `;` 区切り)
declare -gA HOUSEKEEP_DB_FOREGROUND=()    # foreground の slot
declare -gA HOUSEKEEP_DB_REQUESTS=()      # 「状態 completed_at」
# 失敗したテーブル
HOUSEKEEP_DB_FAILED_TABLE=""

# 引数: conn_ref table sql [name=value ...]
# 戻り値: rdb_client_run の戻り値
housekeep_db_repo_query() {
  local conn_ref="$1" sql="$3"
  HOUSEKEEP_DB_FAILED_TABLE="$2"
  shift 3
  rdb_client_begin_limit "$HOUSEKEEP_DB_LIMIT_SEC"
  rdb_client_run "$conn_ref" "$sql" "$@"
}

HOUSEKEEP_DB_COMPLETED_AT="coalesce(to_char(completed_at, 'YYYY-MM-DD\"T\"HH24:MI:SS'), '-')"

# 単位を作るための行をすべて読む
# 引数: conn_ref
housekeep_db_repo_load() {
  local run_id first second third
  HOUSEKEEP_DB_PARALLEL_RUNS=()
  HOUSEKEEP_DB_PARENTS=()
  HOUSEKEEP_DB_SLOTS=()
  HOUSEKEEP_DB_FOREGROUND=()
  HOUSEKEEP_DB_REQUESTS=()
  housekeep_db_repo_query "$1" parallel_runs \
    "SELECT run_id, coalesce(parent_run_id, '-'), status, $HOUSEKEEP_DB_COMPLETED_AT FROM parallel_runs" || return
  while IFS='|' read -r run_id first second third; do
    [ -n "$run_id" ] || continue
    HOUSEKEEP_DB_PARALLEL_RUNS["$run_id"]="$second $third"
    if [ "$first" != - ]; then
      HOUSEKEEP_DB_PARENTS["$run_id"]="$first"
    fi
  done <<<"$RDB_CLIENT_OUTPUT"
  housekeep_db_repo_query "$1" slot_executions \
    "SELECT run_id, slot, mode, status || ' ' || $HOUSEKEEP_DB_COMPLETED_AT FROM slot_executions" || return
  while IFS='|' read -r run_id first second third; do
    [ -n "$run_id" ] || continue
    HOUSEKEEP_DB_SLOTS["$run_id"]+="$second $third;"
    if [ "$second" = foreground ]; then
      HOUSEKEEP_DB_FOREGROUND["$run_id"]="$first"
    fi
  done <<<"$RDB_CLIENT_OUTPUT"
  housekeep_db_repo_query "$1" rapid_crosscheck_requests \
    "SELECT run_id, status || ' ' || $HOUSEKEEP_DB_COMPLETED_AT FROM rapid_crosscheck_requests" || return
  while IFS='|' read -r run_id first; do
    [ -n "$run_id" ] || continue
    HOUSEKEEP_DB_REQUESTS["$run_id"]="$first"
  done <<<"$RDB_CLIENT_OUTPUT"
}

# 1 つの単位の行を 1 トランザクションで消す。終わっていない行は消さず、残った行の外部キーで全体が取り消される
# 引数: conn_ref 途中で消えた foreground の run_id(カンマ区切り。空可) run_id...(子孫から先祖への順)
housekeep_db_repo_delete_unit() {
  local conn_ref="$1" vanished="$2" sql index=0 run_id
  local ids="string_to_array(:'run_ids', ',')" gone="string_to_array(:'vanished_run_ids', ',')"
  local -a values=()
  shift 2
  sql="DELETE FROM monitor_records WHERE run_id = ANY ($ids);
DELETE FROM rapid_crosscheck_requests WHERE run_id = ANY ($ids) AND status IN ('SUCCEEDED', 'FAILED', 'ABORTED');
DELETE FROM rapid_runs WHERE run_id = ANY ($ids);
DELETE FROM slot_executions WHERE run_id = ANY ($ids) AND (status IN ('SUCCEEDED', 'FAILED', 'ABORTED') OR run_id = ANY ($gone));"
  for run_id in "$@"; do
    values+=("run_id_$index=$run_id")
    sql+="
DELETE FROM parallel_runs WHERE run_id = :'run_id_$index' AND (status IN ('COMPLETED', 'ABORTED') OR run_id = ANY ($gone));"
    index=$((index + 1))
  done
  local IFS=,
  values+=("run_ids=$*" "vanished_run_ids=$vanished")
  IFS=$' \t\n'
  housekeep_db_repo_query "$conn_ref" parallel_runs "$sql" "${values[@]}"
}

# 保持日数を過ぎた確報比較依頼を、消す順に HOUSEKEEP_DB_FINAL_IDS と _TIMES に載せる
# 引数: conn_ref cutoff(ローカル日時)
HOUSEKEEP_DB_FINAL_IDS=()
HOUSEKEEP_DB_FINAL_TIMES=()
housekeep_db_repo_load_final() {
  local completed id
  HOUSEKEEP_DB_FINAL_IDS=()
  HOUSEKEEP_DB_FINAL_TIMES=()
  housekeep_db_repo_query "$1" final_crosscheck_requests \
    "SELECT $HOUSEKEEP_DB_COMPLETED_AT, final_crosscheck_id FROM final_crosscheck_requests
WHERE status IN ('SUCCEEDED', 'FAILED', 'ABORTED') AND completed_at < :'cutoff'::timestamp
ORDER BY completed_at, final_crosscheck_id COLLATE \"C\"" "cutoff=$2" || return
  while IFS='|' read -r completed id; do
    [ -n "$id" ] || continue
    HOUSEKEEP_DB_FINAL_TIMES+=("$completed")
    HOUSEKEEP_DB_FINAL_IDS+=("$id")
  done <<<"$RDB_CLIENT_OUTPUT"
}

# 確報比較依頼を 1 件消す
# 引数: conn_ref final_crosscheck_id cutoff
housekeep_db_repo_delete_final() {
  housekeep_db_repo_query "$1" final_crosscheck_requests \
    "DELETE FROM final_crosscheck_requests WHERE final_crosscheck_id = :'id'
AND status IN ('SUCCEEDED', 'FAILED', 'ABORTED') AND completed_at < :'cutoff'::timestamp" "id=$2" "cutoff=$3"
}
