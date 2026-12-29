#!/usr/bin/env bash
# usecase: 実行を見回り、新たな異常を知らせる(DetectHangCommand)。
# 仕様: docs/specs/latest/実行監視業務/background 実行監視フロー/background 実行の経過時間と終了状態を判定する/tier-ops.md「走査手順」/
#       ハング疑い・実行エラー・比較異常を通知する/tier-ops.md「処理手順」/ cli-command-contract.yaml shared_rules.hang_alert
# 知らせるだけで、実行・成果物・依頼を変えない。書くのは、通知済みの印・最後に見回った日時・実行ログだけ。
# 速報比較の依頼の判定、依頼の行による比較の抜け、監視記録の保存は、速報比較を作る段で加える。
# 依存: domain(visible_text / relay_gate_clock / execution_spec_reader / anomaly / remote_status / hang_judgement)、
#       repository(notified_mark / slot_artifact)、gateway(execution_log / local_process / ssh_probe / rdb_client / notify_command)、
#       usecase(hang_detector_config)

# foreground の started-at.txt から、検証が始まらないと判断するまでに足す秒数
DETECT_HANG_VERIFICATION_MARGIN_SEC=300
# 走査の窓より古い run_id を読まずに飛ばすときの余裕(run_id の発行から業務処理の開始までの待ち)
DETECT_HANG_PREFILTER_MARGIN_SEC=86400
# 起動の途中の run のロックを調べない秒数(調べる側の共有ロックが、起動する側のロックの取得とぶつからないようにする)
DETECT_HANG_UNSTARTED_GRACE_SEC=60
DETECT_HANG_DB_LIMIT_SEC=30
DETECT_HANG_SSH_CONNECT_TIMEOUT_SEC=30
DETECT_HANG_SSH_LIMIT_SEC=60

# 対象 1 件ずつの値(同じ添字。知らせる順)。判定の対象は、印の名前(_MARKS)ごとに 1 件
DETECT_HANG_RUN_IDS=()
DETECT_HANG_ROLES=()
DETECT_HANG_MARKS=()
DETECT_HANG_ELAPSED=()
DETECT_HANG_KINDS=()
# 当てはまったら印に書く状態(当てはまらず、印だけがあるときは空)
DETECT_HANG_STATUSES=()
# 正常に終わったか中止されたため、ハング疑いの印を COMPLETED に書き換えてよいか
DETECT_HANG_COMPLETED=()
# 続報に使う終了コード(分からなければ空)と、確かめる接続先の番号
DETECT_HANG_SETTLED=()
DETECT_HANG_PROBES=()

DETECT_HANG_VERBOSE=false
DETECT_HANG_NOW=0
DETECT_HANG_CUTOFF=0
DETECT_HANG_RESULT=0
DETECT_HANG_ERROR_ALERTS=0
DETECT_HANG_RUN_COUNT=0
DETECT_HANG_JUDGED_COUNT=0
DETECT_HANG_ALERT_LINES=()
DETECT_HANG_JUDGED_LINES=()
# 置き場にある印の名前と、印がある run_id
declare -gA DETECT_HANG_MARK_EXISTS=()
declare -gA DETECT_HANG_MARKED_RUNS=()

# 対象を加える
# 引数: run_id role mark kind status(空可) completed(true|false) started_epoch
detect_hang_add() {
  hang_judgement_elapsed "$DETECT_HANG_NOW" "$7"
  DETECT_HANG_RUN_IDS+=("$1")
  DETECT_HANG_ROLES+=("$2")
  DETECT_HANG_MARKS+=("$3")
  DETECT_HANG_KINDS+=("$4")
  DETECT_HANG_STATUSES+=("$5")
  DETECT_HANG_COMPLETED+=("$6")
  DETECT_HANG_ELAPSED+=("$HANG_ELAPSED_MINUTES")
  DETECT_HANG_SETTLED+=("")
  DETECT_HANG_PROBES+=("")
}

# 印の有無だけで知らせるかを決める種類の対象を加える。当てはまらず印も無ければ加えない
# 引数: run_id role mark kind found(true|false) started_epoch
detect_hang_add_kind() {
  if [ "$5" = true ]; then
    detect_hang_add "$1" "$2" "$3" "$4" NOTIFIED false "$6"
  elif [ -n "${DETECT_HANG_MARK_EXISTS["$3"]:-}" ]; then
    detect_hang_add "$1" "$2" "$3" "$4" "" false "$6"
  fi
}

# ---- 1 つの run の判定 ----

# ロックのファイルがあって、外れているか
# 引数: lock_file
detect_hang_lock_is_released() {
  [ -e "$1" ] || return 1
  local_process_check_lock "$1"
  [ "$LOCAL_PROCESS_STATE" = stopped ]
}

# foreground の 4 つの異常を判定する。ロックを見たあとで終わりの記録を見直す(見ている間に終わった実行を取り違えない)
# 引数: run_id run_dir role(分からなければ `-`) started_epoch
detect_hang_judge_foreground() {
  local run_id="$1" run_dir="$2" role="$3" role_dir="$2/$3" lost=false vanished=false kind outcome=""
  if [ ! -e "$run_dir/received.txt" ] && detect_hang_lock_is_released "$run_dir/receiver.lock" && [ ! -e "$run_dir/received.txt" ]; then
    lost=true
  fi
  if [ "$role" != "$ANOMALY_NONE" ] && ! slot_artifact_repo_is_aborted "$role_dir"; then
    if [ ! -e "$role_dir/exitcode.txt" ] && detect_hang_lock_is_released "$run_dir/running.lock" \
      && [ ! -e "$role_dir/exitcode.txt" ] && ! slot_artifact_repo_is_aborted "$role_dir"; then
      vanished=true
    fi
    slot_artifact_repo_read_line "$role_dir/outcome.txt"
    outcome="$SLOT_ARTIFACT_LINE"
  fi
  detect_hang_add_kind "$run_id" "$role" "$run_id.foreground.receiver-lost" receiver-lost "$lost" "$4"
  detect_hang_add_kind "$run_id" "$role" "$run_id.foreground.run-vanished" run-vanished "$vanished" "$4"
  for kind in result-unknown stop-unconfirmed; do
    if [ "$outcome" = "$kind" ]; then
      detect_hang_add_kind "$run_id" "$role" "$run_id.foreground.$kind" "$kind" true "$4"
    else
      detect_hang_add_kind "$run_id" "$role" "$run_id.foreground.$kind" "$kind" false "$4"
    fi
  done
}

# started-at.txt が 1 つも無い run。何も始まらないまま、起動した側もすべて消えたときだけ「途中で消えた」とする
# 引数: run_id run_dir
detect_hang_judge_unstarted() {
  local role file
  if [ -e "$2/received.txt" ] || [ ! -e "$2/running.lock" ] || [ ! -e "$2/receiver.lock" ]; then
    return 0
  fi
  for role in blue green; do
    for file in exitcode.txt aborted.txt; do
      if [ -e "$2/$role/$file" ]; then
        return 0
      fi
    done
  done
  hang_judgement_run_id_epoch "$1" || return 0
  if [ $((DETECT_HANG_NOW - HANG_RUN_ID_EPOCH)) -lt "$DETECT_HANG_UNSTARTED_GRACE_SEC" ]; then
    return 0
  fi
  if [ "$HANG_RUN_ID_EPOCH" -lt "$DETECT_HANG_CUTOFF" ] && ! detect_hang_is_followed "$1" "$2"; then
    return 0
  fi
  if ! detect_hang_lock_is_released "$2/running.lock" || ! detect_hang_lock_is_released "$2/receiver.lock" \
    || [ -e "$2/received.txt" ] || [ -e "$2/blue/started-at.txt" ] || [ -e "$2/green/started-at.txt" ]; then
    return 0
  fi
  DETECT_HANG_RUN_COUNT=$((DETECT_HANG_RUN_COUNT + 1))
  slot_artifact_repo_foreground_role "$2"
  detect_hang_add_kind "$1" "$SLOT_ARTIFACT_ROLE" "$1.foreground.run-vanished" run-vanished true "$HANG_RUN_ID_EPOCH"
}

# 走査の窓より古くても見る run か(ハング疑いを知らせたまま、または知らせた異常を追いかけ終えていない)
# 引数: run_id run_dir
detect_hang_is_followed() {
  local name kind role
  if [ -z "${DETECT_HANG_MARKED_RUNS["$1"]:-}" ]; then
    return 1
  fi
  for role in blue green; do
    name="$1.$role"
    if [ -n "${DETECT_HANG_MARK_EXISTS["$name"]:-}" ] \
      && notified_mark_repo_read "$DETECT_HANG_MARK_DIR/$name" && [ "$NOTIFIED_MARK_CONTENT" = HANG_SUSPECTED_NOTIFIED$'\n' ]; then
      return 0
    fi
  done
  slot_artifact_repo_foreground_role "$2"
  if slot_artifact_repo_is_aborted "$2/$SLOT_ARTIFACT_ROLE"; then
    return 1
  fi
  for kind in run-vanished result-unknown stop-unconfirmed; do
    name="$1.foreground.$kind"
    if [ -n "${DETECT_HANG_MARK_EXISTS["$name"]:-}" ] \
      && notified_mark_repo_read "$DETECT_HANG_MARK_DIR/$name" && [ "$NOTIFIED_MARK_CONTENT" = NOTIFIED$'\n' ]; then
      return 0
    fi
  done
  return 1
}

# 1 つの role の、経過時間と終了状態の判定
# 引数: run_id run_dir role foreground_role started_epoch(その role の開始。始まらずに終わったときは run の開始)
# 前提: execution-spec.json を読む必要があるときは、detect_hang_judge_run が読んである
detect_hang_judge_role() {
  local run_id="$1" role="$3" role_dir="$2/$3" exit_code=none outcome aborted=false mode limit=0
  local judgement=NOT_TARGET completed=false
  execution_spec_read_get slots "$role" mode
  mode="$EXECUTION_SPEC_READ_VALUE"
  if [ "$EXECUTION_SPEC_READ_TYPE" = s ]; then
    execution_spec_read_get slots "$role" hang_detect_limit_minutes
    limit="$EXECUTION_SPEC_READ_VALUE"
    if [ "$mode" != background ]; then
      limit=0
    elif [[ ! "$limit" =~ ^[0-9]{1,9}$ ]]; then
      detect_hang_warn "$run_id" "warn: execution-spec invalid run_id=$run_id key=slots.$role.hang_detect_limit_minutes"
      return 0
    fi
  elif [ -e "$role_dir/started-at.txt" ]; then
    detect_hang_warn "$run_id" "warn: execution-spec invalid run_id=$run_id key=slots.$role.mode"
    return 0
  elif [ "$role" != "$4" ]; then
    # 実行先を決める前に失敗した検証側の slot(execution-spec.json に節が無い)
    mode=background
  fi
  # outcome.txt は exitcode.txt より先に公開されるため、exitcode.txt を先に読む
  if [ -e "$role_dir/exitcode.txt" ]; then
    slot_artifact_repo_read_line "$role_dir/exitcode.txt"
    exit_code="$SLOT_ARTIFACT_LINE"
  fi
  hang_judgement_elapsed "$DETECT_HANG_NOW" "$5"
  if [ "$mode" = background ] && { [ "$limit" -gt 0 ] || [ ! -e "$role_dir/started-at.txt" ]; }; then
    if [ "$exit_code" != none ] && [[ ! "$exit_code" =~ ^[0-9]{1,3}$ ]]; then
      visible_text "$exit_code"
      execution_log_write "$run_id" WARN "invalid exitcode run_id=$run_id role=$role value=$VISIBLE_TEXT"
    fi
    slot_artifact_repo_read_line "$role_dir/outcome.txt"
    outcome="$SLOT_ARTIFACT_LINE"
    if slot_artifact_repo_is_aborted "$role_dir"; then
      aborted=true
    fi
    hang_judgement_background "$exit_code" "$outcome" "$aborted" "$HANG_ELAPSED_MINUTES" "$limit"
    judgement="$HANG_JUDGEMENT"
  fi
  DETECT_HANG_JUDGED_COUNT=$((DETECT_HANG_JUDGED_COUNT + 1))
  outcome="judged run_id=$run_id role=$role judgement=$judgement elapsed_minutes=$HANG_ELAPSED_MINUTES limit_minutes=$limit"
  if [ "$DETECT_HANG_VERBOSE" = true ]; then
    DETECT_HANG_JUDGED_LINES+=("info: $outcome")
  fi
  if [ "$DETECT_HANG_VERBOSE" = true ] || { [ "$judgement" != COMPLETED ] && [ "$judgement" != NOT_TARGET ]; }; then
    execution_log_write "$run_id" INFO "$outcome"
  fi
  if [ "$judgement" = COMPLETED ]; then
    completed=true
  fi
  hang_judgement_status "$judgement"
  if [ -n "$HANG_STATUS" ] || [ -n "${DETECT_HANG_MARK_EXISTS["$run_id.$role"]:-}" ]; then
    detect_hang_add "$run_id" "$role" "$run_id.$role" "$HANG_KIND" "$HANG_STATUS" "$completed" "$5"
  fi
}

# 検証側が始まっていないか
# 引数: role_dir foreground_started_epoch(foreground が始まっていなければ空)
detect_hang_verification_is_missing() {
  local name
  if [ -e "$1/skipped.txt" ]; then
    slot_artifact_repo_read_line "$1/skipped.txt"
    [ "$SLOT_ARTIFACT_LINE" = "reason=config" ] || [ "$SLOT_ARTIFACT_LINE" = "reason=single-container" ]
    return
  fi
  if [ -z "$2" ] || [ ! -d "$1" ] \
    || [ $((DETECT_HANG_NOW - $2)) -le $((HANG_CONFIG_FOREGROUND_START_LIMIT_SEC + DETECT_HANG_VERIFICATION_MARGIN_SEC)) ]; then
    return 1
  fi
  for name in started-at.txt exitcode.txt aborted.txt; do
    if [ -e "$1/$name" ]; then
      return 1
    fi
  done
}

# role の started-at.txt を読む
# 引数: run_id run_dir role。結果は DETECT_HANG_STARTED(epoch 秒)
# 戻り値: 0 … 読めた / 1 … 無い / 2 … 不正(warn を出した)
DETECT_HANG_STARTED=""
detect_hang_read_started() {
  local file="$2/$3/started-at.txt"
  DETECT_HANG_STARTED=""
  [ -e "$file" ] || return 1
  slot_artifact_repo_read_line "$file"
  if relay_gate_clock_parse_utc "$SLOT_ARTIFACT_LINE"; then
    DETECT_HANG_STARTED="$RELAY_GATE_CLOCK_EPOCH"
    return 0
  fi
  visible_text "$SLOT_ARTIFACT_LINE"
  return 2
}

# 引数: run_id line
detect_hang_warn() {
  hang_detector_report "$1" "$2"
}

# 1 つの run を判定する
# 引数: run_id run_dir
detect_hang_judge_run() {
  local run_id="$1" run_dir="$2" role other foreground="" latest="" base status exists=false need_spec="$DETECT_HANG_VERBOSE"
  local -A started=() invalid=()
  for role in blue green; do
    status=0
    detect_hang_read_started "$run_id" "$run_dir" "$role" || status=$?
    case "$status" in
      0)
        exists=true
        started["$role"]="$DETECT_HANG_STARTED"
        if [ -z "$latest" ] || [ "$DETECT_HANG_STARTED" -gt "$latest" ]; then
          latest="$DETECT_HANG_STARTED"
        fi
        ;;
      2)
        exists=true
        invalid["$role"]="$VISIBLE_TEXT"
        ;;
    esac
  done
  if [ "$exists" = false ]; then
    detect_hang_judge_unstarted "$run_id" "$run_dir"
    return 0
  fi
  if [ -z "$latest" ]; then
    hang_judgement_run_id_epoch "$run_id" || return 0
    latest="$HANG_RUN_ID_EPOCH"
  fi
  if [ "$latest" -lt "$DETECT_HANG_CUTOFF" ] && ! detect_hang_is_followed "$run_id" "$run_dir"; then
    return 0
  fi
  DETECT_HANG_RUN_COUNT=$((DETECT_HANG_RUN_COUNT + 1))
  if [ ! -e "$run_dir/execution-spec.json" ]; then
    visible_text "$run_dir/execution-spec.json"
    detect_hang_warn "$run_id" "warn: execution-spec missing run_id=$run_id path: $VISIBLE_TEXT"
    return 0
  fi
  for role in ${invalid[@]+"${!invalid[@]}"}; do
    detect_hang_warn "$run_id" "warn: started-at is invalid run_id=$run_id role=$role value=${invalid["$role"]}"
  done

  # 終了コード 0 で終わった role だけの run は、判定が変わらないので execution-spec.json を読まない(件数が最も多い)
  slot_artifact_repo_read_line "$run_dir/running.lock"
  foreground="$SLOT_ARTIFACT_LINE"
  for role in blue green; do
    if [ "$role" != "$foreground" ] && { [ -e "$run_dir/$role/started-at.txt" ] || [ -e "$run_dir/$role/exitcode.txt" ]; }; then
      slot_artifact_repo_read_line "$run_dir/$role/exitcode.txt"
      if [ "$SLOT_ARTIFACT_LINE" != 0 ] || [ -n "${DETECT_HANG_MARKED_RUNS["$run_id"]:-}" ]; then
        need_spec=true
      fi
    fi
  done
  if [ "$foreground" != blue ] && [ "$foreground" != green ]; then
    need_spec=true
  fi
  if [ "$need_spec" = true ]; then
    slot_artifact_repo_read_spec "$run_dir"
    if [ "$SLOT_ARTIFACT_SPEC_READ" != true ]; then
      detect_hang_warn "$run_id" "warn: execution-spec invalid run_id=$run_id key=-"
      return 0
    fi
    if [ "$foreground" != blue ] && [ "$foreground" != green ]; then
      foreground="$ANOMALY_NONE"
      for role in blue green; do
        execution_spec_read_get slots "$role" mode
        if [ "$EXECUTION_SPEC_READ_VALUE" = foreground ]; then
          foreground="$role"
        fi
      done
    fi
  fi

  base="${started["$foreground"]:-$latest}"
  for role in blue green "$ANOMALY_NONE"; do
    if [ "$role" = "$foreground" ]; then
      detect_hang_judge_foreground "$run_id" "$run_dir" "$role" "$base"
    fi
    if [ "$role" = "$ANOMALY_NONE" ]; then
      continue
    fi
    if [ -z "${invalid["$role"]+x}" ] && { [ -n "${started["$role"]:-}" ] || [ -e "$run_dir/$role/exitcode.txt" ]; }; then
      if [ "$need_spec" = true ]; then
        detect_hang_judge_role "$run_id" "$run_dir" "$role" "$foreground" "${started["$role"]:-$base}"
      else
        DETECT_HANG_JUDGED_COUNT=$((DETECT_HANG_JUDGED_COUNT + 1))
      fi
    fi
    other=blue
    if [ "$role" = blue ]; then
      other=green
    fi
    status=false
    if [ "$role" != "$foreground" ] && detect_hang_verification_is_missing "$run_dir/$role" "${started["$other"]:-}"; then
      status=true
    fi
    detect_hang_add_kind "$run_id" "$role" "$run_id.$role.verification-not-started" verification-not-started "$status" "$base"
  done
  status=false
  if [ -e "$run_dir/comparison-skipped.txt" ]; then
    status=true
  fi
  detect_hang_add_kind "$run_id" "$ANOMALY_NONE" "$run_id.run.compare-missing" compare-missing "$status" "$base"
}

# ---- 走査 ----

# 印の置き場を読む
# 引数: artifact_root
# 戻り値: 0 … 読めた(無いときを含む) / 1 … あるのに読めない
detect_hang_load_marks() {
  local name
  DETECT_HANG_MARK_DIR="$1/$NOTIFIED_MARK_DIRECTORY"
  # 成果物ルートを検索できないときは、置き場が無いとは言えない
  [ -x "$1" ] || return 1
  notified_mark_repo_list "$DETECT_HANG_MARK_DIR" || return 1
  for name in ${NOTIFIED_MARK_NAMES[@]+"${NOTIFIED_MARK_NAMES[@]}"}; do
    if anomaly_parse_mark_name "$name"; then
      DETECT_HANG_MARK_EXISTS["$name"]=1
      DETECT_HANG_MARKED_RUNS["$ANOMALY_MARK_RUN_ID"]=1
    fi
  done
}

# 管理 DB につながって、走査に使う表を読めるかを確かめる。つながった回に、停止の印を消す
detect_hang_check_db() {
  local status=0 shown
  rdb_client_begin_limit "$DETECT_HANG_DB_LIMIT_SEC"
  rdb_client_run "$HANG_CONFIG_DB_CONN_REF" \
    "SELECT 1 FROM monitor_records LIMIT 0; SELECT 1 FROM rapid_crosscheck_requests LIMIT 0;" || status=$?
  if [ "$status" -eq 0 ]; then
    if [ -n "${DETECT_HANG_MARK_EXISTS["management-db"]:-}" ] && ! notified_mark_repo_remove "$DETECT_HANG_MARK_DIR/management-db"; then
      # 残った印のせいで次の停止を知らせられないことを防ぐ
      detect_hang_fail_mark "notified mark save failed" "$ANOMALY_NONE" "$ANOMALY_NONE" management-db
    fi
    return 0
  fi
  visible_text "$HANG_CONFIG_DB_CONN_REF"
  shown="$VISIBLE_TEXT"
  if [ "$status" -eq "$RDB_CLIENT_STATUS_CONNECTION_FAILED" ]; then
    execution_log_write "$EXECUTION_LOG_NO_RUN_ID" ERROR "management db connection failed conn_ref=$shown"
  else
    execution_log_write "$EXECUTION_LOG_NO_RUN_ID" ERROR "management db query failed conn_ref=$shown"
  fi
  detect_hang_add_kind "$ANOMALY_NONE" "$ANOMALY_NONE" management-db management-db-unavailable true "$DETECT_HANG_NOW"
}

# facade/ 直下の run を run_id の昇順に判定する
# 引数: artifact_root
# 戻り値: 0 … 走査した / 1 … 列挙できない
detect_hang_scan() {
  local directory="$1/facade" path run_id oldest
  if [ ! -e "$directory" ]; then
    return 0
  fi
  if [ ! -d "$directory" ] || [ ! -r "$directory" ] || [ ! -x "$directory" ]; then
    return 1
  fi
  relay_gate_clock_format_run_id_time "$((DETECT_HANG_CUTOFF - DETECT_HANG_PREFILTER_MARGIN_SEC))"
  oldest="$RELAY_GATE_CLOCK_TEXT"
  for path in "$directory"/*; do
    run_id="${path##*/}"
    if [[ "$run_id" < "$oldest" && -z "${DETECT_HANG_MARKED_RUNS["$run_id"]:-}" ]] \
      || [[ ! "$run_id" =~ ^$ANOMALY_RUN_ID_PATTERN$ ]] || [ ! -d "$path" ]; then
      continue
    fi
    detect_hang_judge_run "$run_id" "$path"
  done
}

# 知らせてある「途中で消えた・結果不明・停止未確認」の終了コードを、実装の記録で確かめる(続報)。
# 初めて見つけた回は確かめずに、すぐ知らせる
# 引数: artifact_root
detect_hang_follow_up() {
  local index run_dir role state code
  for index in ${DETECT_HANG_KINDS[@]+"${!DETECT_HANG_KINDS[@]}"}; do
    case "${DETECT_HANG_KINDS[index]}" in
      run-vanished | result-unknown | stop-unconfirmed) ;;
      *) continue ;;
    esac
    role="${DETECT_HANG_ROLES[index]}"
    run_dir="$1/facade/${DETECT_HANG_RUN_IDS[index]}"
    if [ "$role" = "$ANOMALY_NONE" ] || slot_artifact_repo_is_aborted "$run_dir/$role" \
      || [ -z "${DETECT_HANG_MARK_EXISTS["${DETECT_HANG_MARKS[index]}"]:-}" ] \
      || ! notified_mark_repo_read "$DETECT_HANG_MARK_DIR/${DETECT_HANG_MARKS[index]}" || [ "$NOTIFIED_MARK_CONTENT" != NOTIFIED$'\n' ]; then
      continue
    fi
    slot_artifact_repo_read_exit_code "$run_dir/$role/impl-exitcode.txt"
    DETECT_HANG_SETTLED[index]="$SLOT_ARTIFACT_LINE"
    if [ -z "$SLOT_ARTIFACT_LINE" ]; then
      slot_artifact_repo_read_target "$run_dir" "$role"
      if [ "$SLOT_ARTIFACT_LOCATION" = remote ]; then
        ssh_probe_add "$SLOT_ARTIFACT_USER@$SLOT_ARTIFACT_HOST" "${DETECT_HANG_RUN_IDS[index]} $role"
        DETECT_HANG_PROBES[index]="$SSH_PROBE_INDEX"
      fi
    fi
  done
  if [ "${#SSH_PROBE_TARGETS[@]}" -eq 0 ]; then
    return 0
  fi
  # shellcheck disable=SC2034  # gateway/ssh_probe.sh の設定
  SSH_PROBE_CONNECT_TIMEOUT_SEC="$DETECT_HANG_SSH_CONNECT_TIMEOUT_SEC" SSH_PROBE_LIMIT_SEC="$DETECT_HANG_SSH_LIMIT_SEC"
  ssh_probe_run "$REMOTE_STATUS_COMMAND"
  for index in "${!SSH_PROBE_TARGETS[@]}"; do
    # shellcheck disable=SC2153  # gateway/ssh_probe.sh の結果
    remote_status_collect "${SSH_PROBE_OUTPUTS[index]}"
    if [ -n "${SSH_PROBE_REASONS[index]}" ]; then
      visible_text "${SSH_PROBE_TARGETS[index]#*@}"
      execution_log_write "$EXECUTION_LOG_NO_RUN_ID" WARN "process not confirmed host=$VISIBLE_TEXT reason=${SSH_PROBE_REASONS[index]}"
    fi
  done
  for index in "${!DETECT_HANG_KINDS[@]}"; do
    role="${DETECT_HANG_RUN_IDS[index]}/${DETECT_HANG_ROLES[index]}"
    if [ -n "${DETECT_HANG_PROBES[index]}" ] && [ -n "${REMOTE_STATUS["$role"]:-}" ]; then
      read -r state code <<<"${REMOTE_STATUS["$role"]}"
      if [ "$state" = "$ANOMALY_STOPPED" ]; then
        DETECT_HANG_SETTLED[index]="${code#-}"
      fi
    fi
  done
}

# ---- 知らせる ----

# 印の不正・保存の失敗を 1 行出し、終了コード 6 にする
# 引数: 文言 run_id role mark
detect_hang_fail_mark() {
  visible_text "$DETECT_HANG_MARK_DIR/$4"
  hang_detector_report "$2" "error: $1 run_id=$2 role=$3 path: $VISIBLE_TEXT"
  DETECT_HANG_RESULT=6
}

# alert 行を出し、直後に印を書く
# 引数: 対象の添字 印の中身 [settled_exit_code]
detect_hang_alert() {
  local run_id="${DETECT_HANG_RUN_IDS[$1]}" role="${DETECT_HANG_ROLES[$1]}" level=warning line
  if anomaly_is_production "${DETECT_HANG_KINDS[$1]}"; then
    level=error
    DETECT_HANG_ERROR_ALERTS=$((DETECT_HANG_ERROR_ALERTS + 1))
  fi
  anomaly_job_id "$run_id"
  line="alert: level=$level kind=${DETECT_HANG_KINDS[$1]} run_id=$run_id role=$role job_id=$ANOMALY_JOB_ID elapsed_minutes=${DETECT_HANG_ELAPSED[$1]}"
  line+="${3:+ settled_exit_code=$3}"
  printf '%s\n' "$line" >&2
  execution_log_write "$run_id" INFO "alert ${line#alert: }"
  DETECT_HANG_ALERT_LINES+=("$line")
  detect_hang_save "$1" "$2"
}

# 引数: 対象の添字 印の中身
detect_hang_save() {
  if ! notified_mark_repo_save "$DETECT_HANG_MARK_DIR" "${DETECT_HANG_MARKS[$1]}" "$2"; then
    detect_hang_fail_mark "notified mark save failed" "${DETECT_HANG_RUN_IDS[$1]}" "${DETECT_HANG_ROLES[$1]}" "${DETECT_HANG_MARKS[$1]}"
  fi
}

# 1 つの対象の印を読み、知らせるかを決める
# 引数: 対象の添字
detect_hang_notify() {
  local run_id="${DETECT_HANG_RUN_IDS[$1]}" role="${DETECT_HANG_ROLES[$1]}" mark="${DETECT_HANG_MARKS[$1]}"
  local status="${DETECT_HANG_STATUSES[$1]}" current=MONITORING invalid=false line
  if [ -n "${DETECT_HANG_MARK_EXISTS["$mark"]:-}" ]; then
    if notified_mark_repo_read "$DETECT_HANG_MARK_DIR/$mark" && anomaly_parse_mark_name "$mark" \
      && anomaly_parse_mark_content "$NOTIFIED_MARK_CONTENT"; then
      current="${NOTIFIED_MARK_CONTENT%$'\n'}"
    else
      invalid=true
      detect_hang_fail_mark "notified mark invalid" "$run_id" "$role" "$mark"
    fi
  fi
  if [ "$status" = NOTIFIED ] && [ "$current" != MONITORING ]; then
    status="$current"
  fi
  if [ -n "${DETECT_HANG_SETTLED[$1]}" ]; then
    detect_hang_alert "$1" "SETTLED exit_code=${DETECT_HANG_SETTLED[$1]}" "${DETECT_HANG_SETTLED[$1]}"
  elif hang_judgement_should_alert "$status" "$current"; then
    detect_hang_alert "$1" "$status"
  elif [ -n "$status" ]; then
    line="alert skipped already notified run_id=$run_id role=$role status=$current"
    if [ "$DETECT_HANG_VERBOSE" = true ]; then
      printf 'info: %s\n' "$line" >&2
    fi
    execution_log_write "$run_id" INFO "$line"
  elif [ "${DETECT_HANG_COMPLETED[$1]}" = true ] && { [ "$invalid" = true ] || [ "$current" = HANG_SUSPECTED_NOTIFIED ]; }; then
    detect_hang_save "$1" COMPLETED
  fi
}

# 設定した通知コマンドに、この回の alert 行を渡す
detect_hang_run_notify_command() {
  if [ -z "$HANG_CONFIG_NOTIFY_COMMAND" ] || [ "${#DETECT_HANG_ALERT_LINES[@]}" -eq 0 ]; then
    return 0
  fi
  notify_command_run "$HANG_CONFIG_NOTIFY_COMMAND" "${DETECT_HANG_ALERT_LINES[@]}"
  if [ "$NOTIFY_COMMAND_EXIT_CODE" -eq 0 ]; then
    execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO "notify command finished exit_code=0"
  else
    hang_detector_report "$EXECUTION_LOG_NO_RUN_ID" "warn: notify command failed exit_code=$NOTIFY_COMMAND_EXIT_CODE"
  fi
}

# 最後に見回った日時を残す
# 引数: artifact_root
detect_hang_finish_scan() {
  relay_gate_clock_format_datetime "$DETECT_HANG_NOW"
  if ! notified_mark_repo_save_last_run "$1" "$RELAY_GATE_CLOCK_TEXT"; then
    visible_text "$1/$NOTIFIED_MARK_LAST_RUN_FILE"
    hang_detector_report "$EXECUTION_LOG_NO_RUN_ID" "error: last run save failed path: $VISIBLE_TEXT"
    DETECT_HANG_RESULT=6
  fi
}

# 引数: artifact_root verbose(true|false)
# 戻り値: 0 … 新たな異常が無い、または検証側だけ(BACKGROUND_ALERT_EXIT_CODE)/ 6 … 本番に関わる異常・見回り自身の失敗
detect_hang_run() {
  local LC_ALL=C root="$1" line index scanned=true
  DETECT_HANG_VERBOSE="$2"
  relay_gate_clock_now
  DETECT_HANG_NOW="$RELAY_GATE_CLOCK_EPOCH"
  DETECT_HANG_CUTOFF=$((DETECT_HANG_NOW - HANG_CONFIG_WINDOW_HOURS * 3600))
  if ! detect_hang_load_marks "$root"; then
    visible_text "$DETECT_HANG_MARK_DIR"
    hang_detector_report "$EXECUTION_LOG_NO_RUN_ID" "error: notified mark dir is not readable path: $VISIBLE_TEXT"
    return 6
  fi
  if [ "$HANG_CONFIG_MODE" = off ]; then
    execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO "scanning artifacts only mode=off"
  else
    visible_text "$root"
    execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO \
      "scan started mode=$HANG_CONFIG_MODE artifact_root=$VISIBLE_TEXT window_hours=$HANG_CONFIG_WINDOW_HOURS"
    detect_hang_check_db
  fi
  for line in ${HANG_CONFIG_WARNINGS[@]+"${HANG_CONFIG_WARNINGS[@]}"}; do
    hang_detector_report "$EXECUTION_LOG_NO_RUN_ID" "$line"
  done
  if ! detect_hang_scan "$root"; then
    scanned=false
    visible_text "$root/facade"
    hang_detector_report "$EXECUTION_LOG_NO_RUN_ID" "error: artifact root is not readable path: $VISIBLE_TEXT"
    DETECT_HANG_RESULT=6
  fi
  for line in ${DETECT_HANG_JUDGED_LINES[@]+"${DETECT_HANG_JUDGED_LINES[@]}"}; do
    printf '%s\n' "$line" >&2
  done
  detect_hang_follow_up "$root"
  for index in ${DETECT_HANG_KINDS[@]+"${!DETECT_HANG_KINDS[@]}"}; do
    detect_hang_notify "$index"
  done
  if [ "$scanned" = true ]; then
    detect_hang_finish_scan "$root"
  fi
  detect_hang_run_notify_command
  execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO \
    "scan finished targets=$DETECT_HANG_RUN_COUNT judged=$DETECT_HANG_JUDGED_COUNT alerts=${#DETECT_HANG_ALERT_LINES[@]}"
  if [ "$DETECT_HANG_RESULT" -ne 0 ] || [ "$DETECT_HANG_ERROR_ALERTS" -gt 0 ]; then
    return 6
  fi
  if [ "${#DETECT_HANG_ALERT_LINES[@]}" -gt 0 ]; then
    return "$HANG_CONFIG_ALERT_EXIT_CODE"
  fi
}
