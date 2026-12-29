#!/usr/bin/env bash
# repository: 参照系のコマンド(run-lineage.sh / hang-detect-trend.sh)が管理 DB から読む行。
# 仕様: docs/specs/latest/実行復旧業務/background 側リランフロー/リラン結果を parent_run_id で追跡する/tier-ops.md「系譜の収集」、
#       同 実行監視業務/background 実行監視フロー/hang_detect_limit_minutes をジョブごとに調整する/spec.md「計算ルール一覧」
# 書き込まない。どの関数も、戻り値は rdb_client_run と同じ。
# 依存: gateway/rdb_client.sh
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 表の行(タブ区切り。上限より 1 行多く読み、打ち切りがあるかを usecase が判断する)
HISTORY_REPO_ROWS=()

# RDB_CLIENT_OUTPUT を HISTORY_REPO_ROWS に載せる
history_repo_take_rows() {
  HISTORY_REPO_ROWS=()
  if [ -n "$RDB_CLIENT_OUTPUT" ]; then
    mapfile -t HISTORY_REPO_ROWS <<<"$RDB_CLIENT_OUTPUT"
  fi
}

# 元の実行まで辿る
# 引数: conn_ref run_id
# 結果: HISTORY_REPO_ROOT … 元の実行の run_id(run が無ければ空)/ HISTORY_REPO_CYCLE … 循環していたら、再び着いた run_id
HISTORY_REPO_ROOT=""
HISTORY_REPO_CYCLE=""
history_repo_find_root() {
  local kind="" id=""
  HISTORY_REPO_ROOT=""
  HISTORY_REPO_CYCLE=""
  rdb_client_run "$1" "WITH RECURSIVE up AS (
  SELECT run_id, parent_run_id, ARRAY[run_id] AS seen, false AS again FROM parallel_runs WHERE run_id = :'run_id'
  UNION ALL
  SELECT p.run_id, p.parent_run_id, up.seen || p.run_id, p.run_id = ANY (up.seen)
  FROM up JOIN parallel_runs AS p ON p.run_id = up.parent_run_id WHERE NOT up.again
) SELECT CASE WHEN again THEN 'cycle' ELSE 'root' END || '|' || run_id FROM up WHERE again OR parent_run_id IS NULL;" "run_id=$2" || return
  IFS='|' read -r kind id <<<"$RDB_CLIENT_OUTPUT"
  if [ "$kind" = cycle ]; then
    HISTORY_REPO_CYCLE="$id"
  else
    HISTORY_REPO_ROOT="$id"
  fi
}

# 元の実行から、すべてのリランを読む(リランの深い順。結果は HISTORY_REPO_ROWS)
# 引数: conn_ref root_run_id 上限の行数
history_repo_read_lineage() {
  rdb_client_run "$1" "WITH RECURSIVE down AS (
  SELECT run_id, 0 AS depth FROM parallel_runs WHERE run_id = :'root'
  UNION ALL
  SELECT p.run_id, down.depth + 1 FROM down JOIN parallel_runs AS p ON p.parent_run_id = down.run_id
) SELECT concat_ws(chr(9), down.depth, p.run_id, coalesce(p.parent_run_id, '-'), p.job_id,
  CASE WHEN p.parent_run_id IS NULL THEN '-' ELSE coalesce(
    (SELECT slot FROM slot_executions AS s WHERE s.run_id = p.run_id ORDER BY slot LIMIT 1),
    (SELECT 'rapid-crosscheck' FROM rapid_crosscheck_requests AS r WHERE r.run_id = p.run_id), '-') END,
  p.status, to_char(p.requested_at, 'YYYY-MM-DD\"T\"HH24:MI:SS'), coalesce(to_char(p.completed_at, 'YYYY-MM-DD\"T\"HH24:MI:SS'), '-'))
FROM down JOIN parallel_runs AS p USING (run_id)
ORDER BY down.depth DESC, p.requested_at, p.run_id LIMIT CAST(:'rows' AS bigint) + 1;" "root=$2" "rows=$3" || return
  history_repo_take_rows
}

# 監視記録から、ジョブと role ごとの警告の傾向を読む(結果は HISTORY_REPO_ROWS)
# 引数: conn_ref since(空なら now の 3 か月前) now job_id(空可) role(空可) all(true|false) 上限の行数
# 結果: HISTORY_REPO_SINCE … 集計の始まり
HISTORY_REPO_SINCE=""
history_repo_read_trend() {
  local text since="coalesce(CAST(nullif(:'since', '') AS timestamp), CAST(:'now' AS timestamp) - interval '3 months')"
  HISTORY_REPO_SINCE=""
  rdb_client_run "$1" "SELECT to_char($since, 'YYYY-MM-DD\"T\"HH24:MI:SS');
WITH trend AS (
  SELECT job_id, role, count(*) AS runs, count(hang_suspected_at) AS suspected,
    count(*) FILTER (WHERE monitor_status = 'COMPLETED' AND alerted_at IS NOT NULL) AS completed,
    max(elapsed_minutes_at_alert) FILTER (WHERE monitor_status = 'COMPLETED' AND alerted_at IS NOT NULL) AS longest,
    (array_agg(elapsed_minutes_at_alert ORDER BY alerted_at DESC, run_id DESC) FILTER (WHERE alerted_at IS NOT NULL))[1] AS latest,
    (array_agg(hang_detect_limit_minutes ORDER BY judged_at DESC, run_id DESC))[1] AS current_limit
  FROM monitor_records
  WHERE monitor_status <> 'NOT_MONITORED' AND judged_at >= $since
    AND :'job_id' IN ('', job_id) AND :'role' IN ('', role)
  GROUP BY job_id, role
) SELECT concat_ws(chr(9), job_id, role, runs, suspected, completed, coalesce(CAST(longest AS text), '-'), coalesce(CAST(latest AS text), '-'), current_limit)
FROM trend WHERE suspected > 0 OR :'all' = 'true'
ORDER BY latest DESC NULLS LAST, job_id, array_position(ARRAY['blue', 'green', 'rapid-crosscheck'], CAST(role AS text))
LIMIT CAST(:'rows' AS bigint) + 1;" "since=$2" "now=$3" "job_id=$4" "role=$5" "all=$6" "rows=$7" || return
  text="$RDB_CLIENT_OUTPUT"$'\n'
  HISTORY_REPO_SINCE="${text%%$'\n'*}"
  RDB_CLIENT_OUTPUT="${text#*$'\n'}"
  RDB_CLIENT_OUTPUT="${RDB_CLIENT_OUTPUT%$'\n'}"
  history_repo_take_rows
}
