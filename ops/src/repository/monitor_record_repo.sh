#!/usr/bin/env bash
# repository: 見回りが管理 DB から読む行(監視記録・速報比較の依頼)と、監視記録(monitor_records)の保存。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.hang_alert.db_unavailable /
#       docs/specs/latest/実行監視業務/background 実行監視フロー/監視記録を保存する/tier-ops.md「記録規則」「データモデル変更」
# 書くのは monitor_records だけ。依頼は読むだけ。
# 依存: gateway/rdb_client.sh
# shellcheck disable=SC2034  # 結果のグローバル(usecase が読む)

# 読んだ行。monitor_records の状態(添字は `<run_id>.<role>`)、終わっていない監視記録がある run_id、依頼がある run_id
declare -gA MONITOR_RECORD_STATUSES=()
declare -gA MONITOR_RECORD_OPEN_RUNS=()
declare -gA MONITOR_RECORD_REQUESTED_RUNS=()
# 判定する依頼(同じ添字。run_id の昇順)。日時はローカル時刻の yyyymmddThhmmss(始まっていなければ依頼日時)
MONITOR_RECORD_REQUEST_RUN_IDS=()
MONITOR_RECORD_REQUEST_STATUSES=()
MONITOR_RECORD_REQUEST_TIMES=()

# 1 回の接続で、走査に使う行をすべて読む。依頼の有無は、run_id が oldest 以降の run と、終わっていない監視記録がある run だけを読む
# 引数: conn_ref oldest(run_id の先頭と比べる日時)
# 戻り値: rdb_client_run と同じ
monitor_record_repo_load() {
  local kind run_id second third
  rdb_client_run "$1" "SELECT 'record ' || run_id || ' ' || role || ' ' || monitor_status FROM monitor_records
WHERE run_id COLLATE \"C\" >= :'oldest' OR monitor_status IN ('MONITORING', 'HANG_SUSPECTED_NOTIFIED');
SELECT 'exists ' || run_id FROM rapid_crosscheck_requests AS request
WHERE run_id COLLATE \"C\" >= :'oldest' OR EXISTS (SELECT 1 FROM monitor_records AS record
  WHERE record.run_id = request.run_id AND record.monitor_status IN ('MONITORING', 'HANG_SUSPECTED_NOTIFIED'));
SELECT 'request ' || request.run_id || ' ' || request.status || ' '
  || to_char(coalesce(request.started_at, request.requested_at), 'YYYYMMDD\"T\"HH24MISS')
FROM rapid_crosscheck_requests AS request
LEFT JOIN monitor_records AS record ON record.run_id = request.run_id AND record.role = 'rapid-crosscheck'
WHERE request.status IN ('REQUESTED', 'CLAIMED', 'RUNNING')
  OR (request.status IN ('SUCCEEDED', 'FAILED') AND coalesce(record.monitor_status, 'MONITORING') IN ('MONITORING', 'HANG_SUSPECTED_NOTIFIED'))
  OR (request.status = 'ABORTED' AND record.monitor_status IN ('MONITORING', 'HANG_SUSPECTED_NOTIFIED'))
ORDER BY request.run_id COLLATE \"C\";" "oldest=$2" || return
  while read -r kind run_id second third; do
    case "$kind" in
      record)
        MONITOR_RECORD_STATUSES["$run_id.$second"]="$third"
        if [ "$third" = MONITORING ] || [ "$third" = HANG_SUSPECTED_NOTIFIED ]; then
          MONITOR_RECORD_OPEN_RUNS["$run_id"]=1
        fi
        ;;
      exists) MONITOR_RECORD_REQUESTED_RUNS["$run_id"]=1 ;;
      request)
        MONITOR_RECORD_REQUEST_RUN_IDS+=("$run_id")
        MONITOR_RECORD_REQUEST_STATUSES+=("$second")
        MONITOR_RECORD_REQUEST_TIMES+=("$third")
        ;;
    esac
  done <<<"$RDB_CLIENT_OUTPUT"
}

# 監視記録を保存する(1 行 = 1 対象。無ければ加え、終わっていなければ書き換える)。
# 1 行の値は、タブ区切りで run_id role job_id target_type monitor_status started_at elapsed_minutes hang_detect_limit_minutes
# hang_suspected_at alerted_at elapsed_minutes_at_alert judged_at(無い値は `-`)
#   - MONITORING では状態を戻さない(通知済みのまま)
#   - alerted_at は、この回に知らせたとき(judged_at と同じ)だけ置き換える
# 引数: conn_ref line...
# 戻り値: rdb_client_run と同じ(1 行でも失敗したら、どの行も保存しない)
monitor_record_repo_save() {
  local conn_ref="$1" rows
  shift
  printf -v rows '%s\n' "$@"
  rdb_client_run "$conn_ref" "INSERT INTO monitor_records (run_id, role, job_id, target_type, monitor_status, started_at, elapsed_minutes,
  hang_detect_limit_minutes, hang_suspected_at, alerted_at, elapsed_minutes_at_alert, judged_at)
SELECT field[1], field[2], field[3], field[4], field[5], CAST(field[6] AS timestamp), CAST(field[7] AS integer), CAST(field[8] AS integer),
  CAST(nullif(field[9], '-') AS timestamp), CAST(nullif(field[10], '-') AS timestamp), CAST(nullif(field[11], '-') AS integer), CAST(field[12] AS timestamp)
FROM (SELECT string_to_array(line, E'\\t') AS field FROM unnest(string_to_array(rtrim(:'rows', E'\\n'), E'\\n')) AS line) AS row
ON CONFLICT (run_id, role) DO UPDATE SET
  monitor_status = CASE EXCLUDED.monitor_status WHEN 'MONITORING' THEN monitor_records.monitor_status ELSE EXCLUDED.monitor_status END,
  started_at = EXCLUDED.started_at, elapsed_minutes = EXCLUDED.elapsed_minutes,
  hang_detect_limit_minutes = EXCLUDED.hang_detect_limit_minutes, judged_at = EXCLUDED.judged_at,
  hang_suspected_at = coalesce(monitor_records.hang_suspected_at, EXCLUDED.hang_suspected_at),
  alerted_at = CASE WHEN EXCLUDED.alerted_at = EXCLUDED.judged_at THEN EXCLUDED.alerted_at
    ELSE coalesce(monitor_records.alerted_at, EXCLUDED.alerted_at) END,
  elapsed_minutes_at_alert = coalesce(monitor_records.elapsed_minutes_at_alert, EXCLUDED.elapsed_minutes_at_alert)
WHERE monitor_records.monitor_status IN ('MONITORING', 'HANG_SUSPECTED_NOTIFIED');" "rows=$rows"
}
