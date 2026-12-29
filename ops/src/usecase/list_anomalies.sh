#!/usr/bin/env bash
# usecase: 片付いていない異常を一覧で見る(ListAnomaliesQuery)。
# 仕様: docs/specs/latest/実行監視業務/background 実行監視フロー/片付いていない異常を一覧で見る/tier-ops.md「UC ロジック」
# 印が指す run の成果物だけを読む(すべての run は走査しない)。状態・印・成果物・接続先の記録・管理 DB を変えない。
# 依存: domain(visible_text / relay_gate_clock / anomaly / remote_status)、repository、gateway

# 異常 1 件ずつの値(同じ添字)
LIST_ANOMALIES_KINDS=()
LIST_ANOMALIES_RUN_IDS=()
LIST_ANOMALIES_ROLES=()
LIST_ANOMALIES_TIMES=()
LIST_ANOMALIES_SETTLED_CODES=()
LIST_ANOMALIES_PROCESSES=()
LIST_ANOMALIES_EXIT_CODES=()
LIST_ANOMALIES_HOSTS=()
LIST_ANOMALIES_UNRESOLVED=()
# SSH 先を確かめる必要がある異常の、接続先の番号(SSH_PROBE_TARGETS の添字。無ければ空)
LIST_ANOMALIES_PROBES=()
# 出力する順の添字
LIST_ANOMALIES_ORDER=()

# 通知済みの印を読み、一覧に出す異常を LIST_ANOMALIES_* に載せる
# 引数: artifact_root all(true|false)
# 戻り値: 0 … すべて読めた / 1 … 不正な印がある(読めた分は載せた)
list_anomalies_load() {
  local root="$1" all="$2" index name file role aborted now result=0
  relay_gate_clock_now
  now="$RELAY_GATE_CLOCK_EPOCH"
  for index in ${NOTIFIED_MARK_NAMES[@]+"${!NOTIFIED_MARK_NAMES[@]}"}; do
    name="${NOTIFIED_MARK_NAMES[index]}"
    anomaly_parse_mark_name "$name" || continue
    file="$root/$NOTIFIED_MARK_DIRECTORY/$name"
    role="$ANOMALY_MARK_ROLE"
    if [ "$role" = foreground ]; then
      slot_artifact_repo_foreground_role "$root/facade/$ANOMALY_MARK_RUN_ID"
      role="$SLOT_ARTIFACT_ROLE"
    fi
    if ! notified_mark_repo_read "$file" || ! anomaly_parse_mark_content "$NOTIFIED_MARK_CONTENT"; then
      visible_text "$file"
      printf 'error: notified mark invalid run_id=%s role=%s path: %s\n' "$ANOMALY_MARK_RUN_ID" "$role" "$VISIBLE_TEXT" >&2
      result=1
      continue
    fi
    aborted=false
    if anomaly_has_implementation "$ANOMALY_MARK_KIND" "$role" \
      && slot_artifact_repo_is_aborted "$root/facade/$ANOMALY_MARK_RUN_ID/$role"; then
      aborted=true
    fi
    if [ "$all" = false ] && anomaly_is_closed "$ANOMALY_MARK_KIND" "$((now - NOTIFIED_MARK_TIMES[index]))" \
      "$ANOMALY_MARK_COMPLETED" "$ANOMALY_MARK_SETTLED_CODE" "$aborted"; then
      continue
    fi
    LIST_ANOMALIES_KINDS+=("$ANOMALY_MARK_KIND")
    LIST_ANOMALIES_RUN_IDS+=("$ANOMALY_MARK_RUN_ID")
    LIST_ANOMALIES_ROLES+=("$role")
    LIST_ANOMALIES_TIMES+=("${NOTIFIED_MARK_TIMES[index]}")
    LIST_ANOMALIES_SETTLED_CODES+=("$ANOMALY_MARK_SETTLED_CODE")
  done
  return "$result"
}

# 出力する順を決める: error を先、同じ段階では知らせた日時の古い順、同じ日時では run_id、role の昇順。続けて件数の上限を当てる
# 引数: limit(空なら上限なし)
list_anomalies_sort() {
  local index level
  LIST_ANOMALIES_ORDER=()
  if [ "${#LIST_ANOMALIES_KINDS[@]}" -eq 0 ]; then
    return 0
  fi
  mapfile -t LIST_ANOMALIES_ORDER < <(
    for index in "${!LIST_ANOMALIES_KINDS[@]}"; do
      level=2
      if anomaly_is_production "${LIST_ANOMALIES_KINDS[index]}"; then
        level=1
      fi
      printf '%s %s %s %s %s\n' "$level" "${LIST_ANOMALIES_TIMES[index]}" "${LIST_ANOMALIES_RUN_IDS[index]}" \
        "${LIST_ANOMALIES_ROLES[index]}" "$index"
    done | LC_ALL=C sort -k1,1n -k2,2n -k3,3 -k4,4 -k5,5n | cut -d' ' -f5
  )
  if [ -n "$1" ]; then
    LIST_ANOMALIES_ORDER=("${LIST_ANOMALIES_ORDER[@]:0:$1}")
  fi
}

# SSH 先を確かめる異常を、接続先ごとにまとめる(接続先ごとに 1 回だけ接続する)
# 引数: 異常の添字 user host
list_anomalies_add_probe() {
  local target="$2@$3" index
  for index in ${SSH_PROBE_TARGETS[@]+"${!SSH_PROBE_TARGETS[@]}"}; do
    if [ "${SSH_PROBE_TARGETS[index]}" = "$target" ]; then
      break
    fi
    index=""
  done
  if [ -z "${index:-}" ]; then
    index="${#SSH_PROBE_TARGETS[@]}"
    SSH_PROBE_TARGETS+=("$target")
    SSH_PROBE_INPUTS+=("")
  fi
  SSH_PROBE_INPUTS[index]+="${LIST_ANOMALIES_RUN_IDS[$1]} ${LIST_ANOMALIES_ROLES[$1]}"$'\n'
  LIST_ANOMALIES_PROBES[$1]="$index"
}

# 業務処理が動いているかと終了コードを、手元の記録で決める。SSH 先を見ないと決まらない分は、確かめる接続先に加える
# 引数: 異常の添字 artifact_root
list_anomalies_judge() {
  local index="$1" kind="${LIST_ANOMALIES_KINDS[$1]}" role="${LIST_ANOMALIES_ROLES[$1]}" aborted=false
  local run_dir="$2/facade/${LIST_ANOMALIES_RUN_IDS[$1]}"
  local role_dir="$run_dir/$role"
  LIST_ANOMALIES_PROBES[index]=""
  LIST_ANOMALIES_HOSTS[index]=""
  LIST_ANOMALIES_UNRESOLVED[index]=false
  LIST_ANOMALIES_PROCESSES[index]="$ANOMALY_NONE"
  LIST_ANOMALIES_EXIT_CODES[index]="$ANOMALY_NONE"
  if ! anomaly_has_implementation "$kind" "$role"; then
    return 0
  fi
  slot_artifact_repo_read_target "$run_dir" "$role"
  LIST_ANOMALIES_HOSTS[index]="$SLOT_ARTIFACT_HOST"
  if slot_artifact_repo_is_aborted "$role_dir"; then
    aborted=true
  fi
  slot_artifact_repo_read_result "$role_dir"
  if [ -n "$SLOT_ARTIFACT_OUTCOME" ] && [ "$aborted" = false ]; then
    LIST_ANOMALIES_UNRESOLVED[index]=true
  fi
  if ! anomaly_judge_recorded "$SLOT_ARTIFACT_EXIT_CODE" "$SLOT_ARTIFACT_OUTCOME" "$aborted" "$SLOT_ARTIFACT_IMPL_EXIT_CODE" \
    "${LIST_ANOMALIES_SETTLED_CODES[index]}"; then
    case "$SLOT_ARTIFACT_LOCATION" in
      local)
        if anomaly_is_production "$kind" && [ -e "$run_dir/running.lock" ]; then
          local_process_check_lock "$run_dir/running.lock"
        else
          local_process_check_record "$role_dir"
        fi
        # 調べている間に終わった実装の終了コードを拾う
        slot_artifact_repo_read_exit_code "$role_dir/impl-exitcode.txt"
        anomaly_judge_probed "$LOCAL_PROCESS_STATE" "$SLOT_ARTIFACT_LINE"
        ;;
      remote) list_anomalies_add_probe "$index" "$SLOT_ARTIFACT_USER" "$SLOT_ARTIFACT_HOST" ;;
    esac
  fi
  LIST_ANOMALIES_PROCESSES[index]="$ANOMALY_PROCESS"
  LIST_ANOMALIES_EXIT_CODES[index]="$ANOMALY_EXIT_CODE"
}

# SSH 先の記録を読み、確かめられた分を書き換える。確かめられなかった接続先は、1 つに 1 行 warn を出す
list_anomalies_probe() {
  local index key state code
  if [ "${#SSH_PROBE_TARGETS[@]}" -eq 0 ]; then
    return 0
  fi
  ssh_probe_run "$REMOTE_STATUS_COMMAND"
  for index in "${!SSH_PROBE_TARGETS[@]}"; do
    # shellcheck disable=SC2153  # gateway/ssh_probe.sh の結果
    remote_status_collect "${SSH_PROBE_OUTPUTS[index]}"
    if [ -n "${SSH_PROBE_REASONS[index]}" ]; then
      visible_text "${SSH_PROBE_TARGETS[index]#*@}"
      printf 'warn: process not confirmed host=%s reason=%s\n' "$VISIBLE_TEXT" "${SSH_PROBE_REASONS[index]}" >&2
    fi
  done
  for index in "${LIST_ANOMALIES_ORDER[@]}"; do
    key="${LIST_ANOMALIES_RUN_IDS[index]}/${LIST_ANOMALIES_ROLES[index]}"
    if [ -n "${LIST_ANOMALIES_PROBES[index]}" ] && [ -n "${REMOTE_STATUS["$key"]:-}" ]; then
      read -r state code <<<"${REMOTE_STATUS["$key"]}"
      anomaly_judge_probed "$state" "${code#-}"
      LIST_ANOMALIES_PROCESSES[index]="$ANOMALY_PROCESS"
      LIST_ANOMALIES_EXIT_CODES[index]="$ANOMALY_EXIT_CODE"
    fi
  done
}

# 異常 1 件を 1 行で出す
# 引数: 異常の添字 artifact_root
list_anomalies_print_row() {
  local kind="${LIST_ANOMALIES_KINDS[$1]}" run_id="${LIST_ANOMALIES_RUN_IDS[$1]}" role="${LIST_ANOMALIES_ROLES[$1]}"
  local process="${LIST_ANOMALIES_PROCESSES[$1]}" level=warning skipped=false artifact_dir="$2/facade/${LIST_ANOMALIES_RUN_IDS[$1]}"
  if anomaly_is_production "$kind"; then
    level=error
  fi
  if [ -e "$artifact_dir/comparison-skipped.txt" ]; then
    skipped=true
  fi
  if [ "$role" != "$ANOMALY_NONE" ]; then
    artifact_dir+="/$role"
  fi
  anomaly_job_id "$run_id"
  relay_gate_clock_format_datetime "${LIST_ANOMALIES_TIMES[$1]}"
  anomaly_rerun "$kind" "$process"
  anomaly_next "$kind" "$role" "$process" "${LIST_ANOMALIES_UNRESOLVED[$1]}" "${LIST_ANOMALIES_HOSTS[$1]}" "$artifact_dir" "$skipped"
  visible_text "$ANOMALY_NEXT"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$kind" "$level" "$run_id" "$role" "$ANOMALY_JOB_ID" "$RELAY_GATE_CLOCK_TEXT" \
    "$process" "${LIST_ANOMALIES_EXIT_CODES[$1]}" "$ANOMALY_RERUN" "$VISIBLE_TEXT"
}

# 引数: artifact_root all(true|false) limit(空なら上限なし)
# 戻り値: 0 … 一覧を出した / 6 … 成果物の置き場を読めない・不正な印がある
list_anomalies_query() {
  local root="$1" directory index result=0
  for directory in "$root" "$root/facade"; do
    if [ "$directory" = "$root/facade" ] && [ ! -e "$directory" ]; then
      continue
    fi
    if [ ! -d "$directory" ] || [ ! -r "$directory" ] || [ ! -x "$directory" ]; then
      list_anomalies_reject_root "$directory"
      return 6
    fi
  done
  if ! notified_mark_repo_list "$root/$NOTIFIED_MARK_DIRECTORY"; then
    list_anomalies_reject_root "$root/$NOTIFIED_MARK_DIRECTORY"
    return 6
  fi
  if ! notified_mark_repo_last_run "$root"; then
    NOTIFIED_MARK_LAST_RUN="$ANOMALY_NONE"
    printf 'warn: hang-detector has never run\n' >&2
  fi
  list_anomalies_load "$root" "$2" || result=6
  list_anomalies_sort "$3"
  for index in ${LIST_ANOMALIES_ORDER[@]+"${LIST_ANOMALIES_ORDER[@]}"}; do
    list_anomalies_judge "$index" "$root"
  done
  list_anomalies_probe
  printf 'last_patrol_at=%s\n' "$NOTIFIED_MARK_LAST_RUN"
  printf 'kind\tlevel\trun_id\trole\tjob_id\tdetected_at\tprocess\texit_code\trerun\tnext\n'
  for index in ${LIST_ANOMALIES_ORDER[@]+"${LIST_ANOMALIES_ORDER[@]}"}; do
    list_anomalies_print_row "$index" "$root"
  done
  return "$result"
}

# 引数: 読めないパス
list_anomalies_reject_root() {
  visible_text "$1"
  printf 'error: artifact root is not readable path: %s\n' "$VISIBLE_TEXT" >&2
}
