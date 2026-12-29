#!/usr/bin/env bash
# usecase: 保持日数を過ぎた終了済みの実行と確報比較依頼を消す(HousekeepCommand)。
# 仕様: docs/specs/latest/ハウスキープ業務/ハウスキープフロー/保持日数を過ぎた終了済みの実行と確報比較依頼を判定する/tier-ops.md「処理の順序」/
#       成果物と管理 DB の履歴を削除する/tier-ops.md「単位の削除手順」/ cli-command-contract.yaml shared_rules.housekeep_rules
# 状態を更新せず、依頼を作らず、プロセスを止めない。
# 依存: domain(visible_text / relay_gate_clock / execution_spec_reader / anomaly / housekeep_unit)、
#       repository(housekeep_artifact / housekeep_db / notified_mark / slot_artifact)、gateway(execution_log / local_process / rdb_client)、
#       usecase(command_config / housekeep_config)
# shellcheck disable=SC2034,SC2153  # ほかの層と受け渡すグローバル

HOUSEKEEP_ROOT=""
HOUSEKEEP_PENDING=""
HOUSEKEEP_VERBOSE=false
HOUSEKEEP_CUTOFF=0
HOUSEKEEP_CUTOFF_TEXT=""
HOUSEKEEP_CONNECTED=false
HOUSEKEEP_RESULT=0

HOUSEKEEP_PURGED=0
HOUSEKEEP_DELETED_UNITS=0
HOUSEKEEP_DELETED_RUNS=0
HOUSEKEEP_DELETED_FINALS=0
HOUSEKEEP_DELETED_MARKS=0
HOUSEKEEP_KEPT_UNITS=0

# execution-spec.json を読んだ結果(添字は run_id)。「missing」「invalid」か「速報クロスチェックのモード(無ければ `-`) role=mode...」
declare -gA HOUSEKEEP_SPECS=()
# run_id ごとの印の名前(`/` 区切り。名前に使えない文字)
declare -gA HOUSEKEEP_MARKS=()
# 途中で消えた foreground として扱う run_id
declare -gA HOUSEKEEP_VANISHED=()

# 失敗を出して、終了コードを 6 にする
# 引数: run_id line
housekeep_fail() {
  command_report "$1" "$2"
  HOUSEKEEP_RESULT=6
}

# 引数: run_id line 出すパス
housekeep_fail_path() {
  visible_text "$3"
  housekeep_fail "$1" "$2 path: $VISIBLE_TEXT"
}

# ---- 置き場の残り(手順 1)----

# 戻り値: 0 … 続けてよい / 1 … 置き場を使えない
housekeep_purge_pending() {
  local name
  if ! housekeep_artifact_repo_prepare_pending "$HOUSEKEEP_PENDING"; then
    housekeep_fail_path "$EXECUTION_LOG_NO_RUN_ID" "error: pending dir create failed" "$HOUSEKEEP_PENDING"
    return 1
  fi
  housekeep_artifact_repo_list "$HOUSEKEEP_PENDING"
  for name in ${HOUSEKEEP_ARTIFACT_ENTRIES[@]+"${HOUSEKEEP_ARTIFACT_ENTRIES[@]}"}; do
    if housekeep_artifact_repo_delete "$HOUSEKEEP_PENDING" "$name"; then
      HOUSEKEEP_PURGED=$((HOUSEKEEP_PURGED + 1))
    else
      housekeep_fail_path "$EXECUTION_LOG_NO_RUN_ID" "error: pending entry delete failed" "$HOUSEKEEP_PENDING/$name"
    fi
  done
}

# ---- 走査 ----

# 管理 DB の行を読む(接続しない設置では warn を 1 行出す)
# 戻り値: 0 … 続けてよい / 1 … 読めない
housekeep_load_db() {
  local status=0
  if [ -z "$HOUSEKEEP_CONFIG_DB_CONN_REF" ]; then
    command_report "$EXECUTION_LOG_NO_RUN_ID" \
      "warn: management db is not configured; database rows are not deleted (HOUSEKEEP_DB_CONN_REF not set)"
    return 0
  fi
  housekeep_db_repo_load "$HOUSEKEEP_CONFIG_DB_CONN_REF" || status=$?
  if [ "$status" -eq "$RDB_CLIENT_STATUS_CONNECTION_FAILED" ]; then
    visible_text "$HOUSEKEEP_CONFIG_DB_CONN_REF"
    housekeep_fail "$EXECUTION_LOG_NO_RUN_ID" "error: management db connection failed conn_ref=$VISIBLE_TEXT"
    return 1
  elif [ "$status" -ne 0 ]; then
    housekeep_fail "$EXECUTION_LOG_NO_RUN_ID" "error: management db query failed table=$HOUSEKEEP_DB_FAILED_TABLE"
    return 1
  fi
  HOUSEKEEP_CONNECTED=true
}

# execution-spec.json の、つながりと判定に使う値を控える
# 引数: run_id
housekeep_read_spec() {
  local run_dir="$HOUSEKEEP_ROOT/facade/$1" role mode roles="" parent_type parent
  if [ ! -e "$run_dir/execution-spec.json" ]; then
    HOUSEKEEP_SPECS["$1"]=missing
    return 0
  fi
  HOUSEKEEP_SPECS["$1"]=invalid
  slot_artifact_repo_read_spec "$run_dir"
  [ "$SLOT_ARTIFACT_SPEC_READ" = true ] || return 0
  execution_spec_read_get parent_run_id
  parent_type="$EXECUTION_SPEC_READ_TYPE"
  parent="$EXECUTION_SPEC_READ_VALUE"
  if [ "$parent_type" = s ] && [[ "$parent" =~ ^$ANOMALY_RUN_ID_PATTERN$ ]]; then
    if [ "$parent" != "${HOUSEKEEP_UNIT_PARENTS["$1"]:-}" ]; then
      HOUSEKEEP_UNIT_PARENTS["$1"]+=" $parent"
    fi
  elif [ "$parent_type" != z ]; then
    return 0
  fi
  for role in blue green; do
    execution_spec_read_get slots "$role"
    if [ "$EXECUTION_SPEC_READ_TYPE" = o ]; then
      execution_spec_read_get slots "$role" mode
      mode="$EXECUTION_SPEC_READ_VALUE"
      roles+=" $role=$mode"
    fi
  done
  [ -n "$roles" ] || return 0
  execution_spec_read_get rapid_crosscheck_mode
  case "$EXECUTION_SPEC_READ_VALUE" in
    foreground | background | off) HOUSEKEEP_SPECS["$1"]="$EXECUTION_SPEC_READ_VALUE$roles" ;;
    *) HOUSEKEEP_SPECS["$1"]="-$roles" ;;
  esac
}

# 成果物ルートと印の置き場を走査し、管理 DB の行と合わせて単位を作る
# 戻り値: 0 … 作った / 1 … facade/ を読めない
housekeep_scan() {
  local name run_id
  local -A found=()
  if ! housekeep_artifact_repo_scan "$HOUSEKEEP_ROOT"; then
    housekeep_fail_path "$EXECUTION_LOG_NO_RUN_ID" "error: artifact root is not readable" "$HOUSEKEEP_ROOT/facade"
    return 1
  fi
  for run_id in "${!HOUSEKEEP_DB_PARALLEL_RUNS[@]}"; do
    # 形の違う run_id は relay-gate の行ではない(パスに使わない)
    if [[ "$run_id" =~ ^$ANOMALY_RUN_ID_PATTERN$ ]]; then
      found["$run_id"]=1
      if [[ "${HOUSEKEEP_DB_PARENTS["$run_id"]:-}" =~ ^$ANOMALY_RUN_ID_PATTERN$ ]]; then
        HOUSEKEEP_UNIT_PARENTS["$run_id"]="${HOUSEKEEP_DB_PARENTS["$run_id"]}"
      fi
    fi
  done
  for run_id in ${HOUSEKEEP_ARTIFACT_NAMES[@]+"${HOUSEKEEP_ARTIFACT_NAMES[@]}"}; do
    if [[ "$run_id" =~ ^$ANOMALY_RUN_ID_PATTERN$ ]]; then
      found["$run_id"]=1
      housekeep_read_spec "$run_id"
    fi
  done
  if [ "${#found[@]}" -gt 0 ]; then
    mapfile -t HOUSEKEEP_UNIT_RUN_IDS < <(printf '%s\n' "${!found[@]}" | LC_ALL=C sort)
  fi
  housekeep_unit_build
  if [ "${#HOUSEKEEP_UNIT_ROOTS[@]}" -gt 0 ]; then
    mapfile -t HOUSEKEEP_UNIT_ROOTS < <(printf '%s\n' "${HOUSEKEEP_UNIT_ROOTS[@]}" | LC_ALL=C sort)
  fi
  if ! notified_mark_repo_list "$HOUSEKEEP_ROOT/$NOTIFIED_MARK_DIRECTORY"; then
    housekeep_fail_path "$EXECUTION_LOG_NO_RUN_ID" "error: notified mark dir is not readable" "$HOUSEKEEP_ROOT/$NOTIFIED_MARK_DIRECTORY"
  fi
  for name in ${NOTIFIED_MARK_NAMES[@]+"${NOTIFIED_MARK_NAMES[@]}"}; do
    if [[ "$name" =~ ^($ANOMALY_RUN_ID_PATTERN)\. ]]; then
      HOUSEKEEP_MARKS["${BASH_REMATCH[1]}"]+="$name/"
    fi
  done
}

# ---- 判定 ----

# foreground の実装が、終わりの記録を残さずに消えているか。消えていれば running.lock の更新日時を HOUSEKEEP_ARTIFACT_MTIME に載せる
# 引数: run_id role
housekeep_is_vanished() {
  local run_dir="$HOUSEKEEP_ROOT/facade/$1"
  [ -n "$2" ] && [ -e "$run_dir/running.lock" ] && [ ! -e "$run_dir/$2/exitcode.txt" ] && [ ! -e "$run_dir/$2/aborted.txt" ] || return 1
  local_process_check_lock "$run_dir/running.lock"
  # ロックを見ている間に終わった実行を取り違えないように、もう一度見る
  [ "$LOCAL_PROCESS_STATE" = stopped ] && [ ! -e "$run_dir/$2/exitcode.txt" ] && [ ! -e "$run_dir/$2/aborted.txt" ] || return 1
  housekeep_artifact_repo_mtime "$run_dir/running.lock"
  [ -n "$HOUSEKEEP_ARTIFACT_MTIME" ] || return 1
  HOUSEKEEP_VANISHED["$1"]=1
}

# execution-spec.json で foreground の role を HOUSEKEEP_FOREGROUND に載せる(分からなければ空)
# 引数: run_id
HOUSEKEEP_FOREGROUND=""
housekeep_foreground_role() {
  HOUSEKEEP_FOREGROUND=""
  case "${HOUSEKEEP_SPECS["$1"]:-}" in
    *" blue=foreground"*) HOUSEKEEP_FOREGROUND=blue ;;
    *" green=foreground"*) HOUSEKEEP_FOREGROUND=green ;;
  esac
}

# 管理 DB の行がある実行
# 引数: run_id
housekeep_judge_db_member() {
  local vanished="" table row="${HOUSEKEEP_DB_PARALLEL_RUNS["$1"]}" slots="${HOUSEKEEP_DB_SLOTS["$1"]:-}"
  if [[ "$row" != COMPLETED\ * && "$row" != ABORTED\ * ]] || [[ "$slots" == *"foreground RUNNING"* ]]; then
    HOUSEKEEP_FOREGROUND="${HOUSEKEEP_DB_FOREGROUND["$1"]:-}"
    if [ -z "$HOUSEKEEP_FOREGROUND" ]; then
      housekeep_foreground_role "$1"
    fi
    if housekeep_is_vanished "$1" "$HOUSEKEEP_FOREGROUND"; then
      vanished="$HOUSEKEEP_ARTIFACT_MTIME"
    fi
  fi
  housekeep_unit_judge_db "$row" "$slots" "${HOUSEKEEP_DB_REQUESTS["$1"]:-}" "$vanished"
  for table in $HOUSEKEEP_MEMBER_NULL_TABLES; do
    command_report "$1" "warn: run kept completed_at missing run_id=$1 table=$table"
  done
}

# 管理 DB の行が無い実行を、成果物だけで判定する(judge_member_artifact)
# 引数: run_id
housekeep_judge_artifact_member() {
  local run_id="$1" run_dir="$HOUSEKEEP_ROOT/facade/$1" spec="${HOUSEKEEP_SPECS["$1"]:-missing}" mode entry role time
  local -a roles
  HOUSEKEEP_MEMBER_STATE=undeterminable
  HOUSEKEEP_MEMBER_ENDED=""
  read -r mode entry <<<"$spec"
  read -r -a roles <<<"$entry"
  visible_text "$run_dir"
  if [ "$spec" = missing ]; then
    command_report "$run_id" "warn: run kept execution-spec missing run_id=$run_id path: $VISIBLE_TEXT/execution-spec.json"
    return 0
  fi
  if [ "$spec" = invalid ] || [ "$HOUSEKEEP_CONNECTED/$mode" = false/- ]; then
    command_report "$run_id" "warn: run kept execution-spec invalid run_id=$run_id path: $VISIBLE_TEXT/execution-spec.json"
    return 0
  fi
  if [ "$HOUSEKEEP_CONNECTED" = false ] && [ "$mode" != off ]; then
    command_report "$run_id" "warn: run kept rapid crosscheck mode run_id=$run_id mode=$mode"
    return 0
  fi
  HOUSEKEEP_MEMBER_STATE=finished
  for entry in "${roles[@]}"; do
    role="${entry%%=*}"
    if [ -z "${HOUSEKEEP_ARTIFACT_TIMES["$run_id/$role"]:-}" ]; then
      command_report "$run_id" "warn: run kept slot artifact missing run_id=$run_id role=$role path: $VISIBLE_TEXT/$role"
      HOUSEKEEP_MEMBER_STATE=undeterminable
    fi
  done
  [ "$HOUSEKEEP_MEMBER_STATE" = finished ] || return 0
  for entry in "${roles[@]}"; do
    role="${entry%%=*}"
    time="${HOUSEKEEP_ARTIFACT_TIMES["$run_id/$role/exitcode.txt"]:-${HOUSEKEEP_ARTIFACT_TIMES["$run_id/$role/aborted.txt"]:-}}"
    if [ -z "$time" ] && [ "${entry#*=}" = background ] && [ -n "${HOUSEKEEP_ARTIFACT_TIMES["$run_id/$role/skipped.txt"]:-}" ]; then
      continue
    fi
    if [ -z "$time" ] && [ "${entry#*=}" = foreground ] && housekeep_is_vanished "$run_id" "$role"; then
      time="$HOUSEKEEP_ARTIFACT_MTIME"
    fi
    if [ -z "$time" ]; then
      HOUSEKEEP_MEMBER_STATE=unfinished
      return 0
    fi
    if [ -z "$HOUSEKEEP_MEMBER_ENDED" ] || [ "$time" -gt "$HOUSEKEEP_MEMBER_ENDED" ]; then
      HOUSEKEEP_MEMBER_ENDED="$time"
    fi
  done
  if [ -z "$HOUSEKEEP_MEMBER_ENDED" ]; then
    HOUSEKEEP_MEMBER_STATE=unfinished
  fi
}

# 1 つの単位を判定し、対象なら消す
# 引数: root_run_id
housekeep_process_unit() {
  local root="$1" run_id undeterminable=0 unfinished=0 latest=0 latest_text line
  local -a members
  read -r -a members <<<"${HOUSEKEEP_UNIT_MEMBERS["$root"]}"
  for run_id in "${members[@]}"; do
    if [ -n "${HOUSEKEEP_DB_PARALLEL_RUNS["$run_id"]:-}" ]; then
      housekeep_judge_db_member "$run_id"
    else
      housekeep_judge_artifact_member "$run_id"
    fi
    case "$HOUSEKEEP_MEMBER_STATE" in
      undeterminable) undeterminable=$((undeterminable + 1)) ;;
      unfinished) unfinished=$((unfinished + 1)) ;;
      *)
        if [ "$HOUSEKEEP_MEMBER_ENDED" -gt "$latest" ]; then
          latest="$HOUSEKEEP_MEMBER_ENDED"
        fi
        ;;
    esac
  done
  housekeep_unit_judge "$undeterminable" "$unfinished" "$latest" "$HOUSEKEEP_CUTOFF"
  if [ -n "$HOUSEKEEP_UNIT_REASON" ]; then
    HOUSEKEEP_KEPT_UNITS=$((HOUSEKEEP_KEPT_UNITS + 1))
    line="unit kept root_run_id=$root reason=$HOUSEKEEP_UNIT_REASON"
    execution_log_write "$root" INFO "$line"
    housekeep_verbose "$line"
    return 0
  fi
  housekeep_delete_unit "$root" "${members[@]}" || return 0
  HOUSEKEEP_DELETED_UNITS=$((HOUSEKEEP_DELETED_UNITS + 1))
  HOUSEKEEP_DELETED_RUNS=$((HOUSEKEEP_DELETED_RUNS + ${#members[@]}))
  relay_gate_clock_format_datetime "$latest"
  latest_text="$RELAY_GATE_CLOCK_TEXT"
  for run_id in "${members[@]}"; do
    unset "HOUSEKEEP_DB_PARALLEL_RUNS[$run_id]"
    execution_log_write "$run_id" INFO "run deleted root_run_id=$root latest_completed_at=$latest_text"
  done
  housekeep_verbose "unit deleted root_run_id=$root run_ids=${#members[@]} latest_completed_at=$latest_text"
}

# 引数: message
housekeep_verbose() {
  if [ "$HOUSEKEEP_VERBOSE" = true ]; then
    printf 'info: %s\n' "$1" >&2
  fi
}

# ---- 削除 ----

# 成果物と印を置き場へ移してから消す
# 引数: run_id...(昇順)
# 戻り値: 0 … すべて消した / 1 … 失敗した(標準エラーに出した)
housekeep_delete_artifacts() {
  local run_id name status failed=0 marks
  local -a moved=() moved_runs=()
  for run_id in "$@"; do
    status=0
    housekeep_artifact_repo_move "$HOUSEKEEP_ROOT/facade/$run_id" "$HOUSEKEEP_PENDING/$run_id" || status=$?
    if [ "$status" -eq 1 ]; then
      housekeep_fail_path "$run_id" "error: artifact move failed run_id=$run_id" "$HOUSEKEEP_ROOT/facade/$run_id"
      return 1
    elif [ "$status" -eq 0 ]; then
      moved+=("$run_id")
      moved_runs+=("$run_id")
    fi
  done
  for run_id in "$@"; do
    marks="${HOUSEKEEP_MARKS["$run_id"]:-}"
    while [ -n "$marks" ]; do
      name="${marks%%/*}"
      marks="${marks#*/}"
      status=0
      housekeep_artifact_repo_move "$HOUSEKEEP_ROOT/$NOTIFIED_MARK_DIRECTORY/$name" "$HOUSEKEEP_PENDING/notified-$name" || status=$?
      if [ "$status" -eq 1 ]; then
        housekeep_fail_path "$run_id" "error: artifact move failed run_id=$run_id" "$HOUSEKEEP_ROOT/$NOTIFIED_MARK_DIRECTORY/$name"
        return 1
      elif [ "$status" -eq 0 ]; then
        moved+=("notified-$name")
        moved_runs+=("$run_id")
      fi
    done
  done
  for status in ${moved[@]+"${!moved[@]}"}; do
    if ! housekeep_artifact_repo_delete "$HOUSEKEEP_PENDING" "${moved[status]}"; then
      housekeep_fail_path "${moved_runs[status]}" "error: artifact delete failed" "$HOUSEKEEP_PENDING/${moved[status]}"
      failed=1
    fi
  done
  return "$failed"
}

# 管理 DB の行を消す(接続しない設置では何もしない)
# 引数: root_run_id 途中で消えた foreground の run_id(カンマ区切り) run_id...(昇順)
housekeep_delete_rows() {
  local root="$1" vanished="$2" run_id shown
  local -a ordered
  shift 2
  if [ "$HOUSEKEEP_CONNECTED" = false ]; then
    return 0
  fi
  ordered=("$@")
  if [ "$#" -gt 1 ]; then
    # 親を参照する行を先に消す
    housekeep_unit_depths "$root"
    mapfile -t ordered < <(for run_id in "$@"; do
      printf '%s %s\n' "${HOUSEKEEP_UNIT_DEPTHS["$run_id"]}" "$run_id"
    done | LC_ALL=C sort -k1,1nr -k2,2r | cut -d' ' -f2)
  fi
  if ! housekeep_db_repo_delete_unit "$HOUSEKEEP_CONFIG_DB_CONN_REF" "$vanished" "${ordered[@]}"; then
    shown="$*"
    housekeep_fail "$root" "error: management db delete failed run_ids=${shown// /,}"
    return 1
  fi
}

# 引数: root_run_id run_id...(昇順)
housekeep_delete_unit() {
  local root="$1" run_id vanished=""
  shift
  for run_id in "$@"; do
    if [ -n "${HOUSEKEEP_VANISHED["$run_id"]:-}" ]; then
      vanished+="${vanished:+,}$run_id"
    fi
  done
  if [ -n "$vanished" ]; then
    # 途中で消えたと分かる記録は成果物にしか無い。行の削除に失敗したら、成果物を残して次回にやり直す
    housekeep_delete_rows "$root" "$vanished" "$@" || return 1
    housekeep_delete_artifacts "$@"
  else
    housekeep_delete_artifacts "$@" || return 1
    housekeep_delete_rows "$root" "" "$@"
  fi
}

# 保持日数を過ぎた確報比較依頼を 1 件ずつ消す
housekeep_delete_finals() {
  local index id
  # 保持日数が大きく、cutoff が西暦 1000 年より前になるとき(管理 DB の日時として渡せない。当てはまる依頼も無い)
  if [ "$HOUSEKEEP_CONNECTED" = false ] || [[ ! "$HOUSEKEEP_CUTOFF_TEXT" =~ ^[1-9][0-9]{3}- ]]; then
    return 0
  fi
  if ! housekeep_db_repo_load_final "$HOUSEKEEP_CONFIG_DB_CONN_REF" "$HOUSEKEEP_CUTOFF_TEXT"; then
    housekeep_fail "$EXECUTION_LOG_NO_RUN_ID" "error: management db query failed table=$HOUSEKEEP_DB_FAILED_TABLE"
    return 0
  fi
  for index in ${HOUSEKEEP_DB_FINAL_IDS[@]+"${!HOUSEKEEP_DB_FINAL_IDS[@]}"}; do
    visible_text "${HOUSEKEEP_DB_FINAL_IDS[index]}"
    id="$VISIBLE_TEXT"
    if housekeep_db_repo_delete_final "$HOUSEKEEP_CONFIG_DB_CONN_REF" "${HOUSEKEEP_DB_FINAL_IDS[index]}" "$HOUSEKEEP_CUTOFF_TEXT"; then
      HOUSEKEEP_DELETED_FINALS=$((HOUSEKEEP_DELETED_FINALS + 1))
      execution_log_write "$id" INFO "final crosscheck request deleted completed_at=${HOUSEKEEP_DB_FINAL_TIMES[index]}"
    else
      housekeep_fail "$id" "error: management db delete failed final_crosscheck_id=$id"
    fi
  done
}

# run ディレクトリも管理 DB の行も無い run の印を消す
housekeep_delete_orphan_marks() {
  local name run_id directory="$HOUSEKEEP_ROOT/$NOTIFIED_MARK_DIRECTORY" status
  # 単位を消している間に見回りが書いた印も見る(読めないときは、走査で知らせてある)
  notified_mark_repo_list "$directory" || return 0
  for name in ${NOTIFIED_MARK_NAMES[@]+"${NOTIFIED_MARK_NAMES[@]}"}; do
    [[ "$name" =~ ^($ANOMALY_RUN_ID_PATTERN)\. ]] || continue
    run_id="${BASH_REMATCH[1]}"
    if [ -e "$HOUSEKEEP_ROOT/facade/$run_id" ] || [ -n "${HOUSEKEEP_DB_PARALLEL_RUNS["$run_id"]:-}" ]; then
      continue
    fi
    status=0
    housekeep_artifact_repo_move "$directory/$name" "$HOUSEKEEP_PENDING/notified-$name" || status=$?
    case "$status" in
      0)
        if housekeep_artifact_repo_delete "$HOUSEKEEP_PENDING" "notified-$name"; then
          HOUSEKEEP_DELETED_MARKS=$((HOUSEKEEP_DELETED_MARKS + 1))
        else
          housekeep_fail_path "$run_id" "error: artifact delete failed" "$HOUSEKEEP_PENDING/notified-$name"
        fi
        ;;
      1) housekeep_fail_path "$run_id" "error: artifact move failed run_id=$run_id" "$directory/$name" ;;
    esac
  done
}

# 引数: artifact_root verbose(true|false)
# 戻り値: 0 … 失敗なし / 6 … 失敗が 1 件以上
housekeep_run() {
  local root db=not_configured
  local -a counts
  HOUSEKEEP_ROOT="$1"
  HOUSEKEEP_PENDING="$1/housekeep-pending"
  HOUSEKEEP_VERBOSE="$2"
  relay_gate_clock_now
  HOUSEKEEP_CUTOFF=$((RELAY_GATE_CLOCK_EPOCH - HOUSEKEEP_CONFIG_RETENTION_DAYS * 86400))
  relay_gate_clock_format_datetime "$HOUSEKEEP_CUTOFF"
  HOUSEKEEP_CUTOFF_TEXT="$RELAY_GATE_CLOCK_TEXT"
  if [ -n "$HOUSEKEEP_CONFIG_DB_CONN_REF" ]; then
    db=connected
  fi
  execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO \
    "housekeep started retention_days=$HOUSEKEEP_CONFIG_RETENTION_DAYS cutoff=$HOUSEKEEP_CUTOFF_TEXT db=$db"
  if housekeep_purge_pending && housekeep_load_db && housekeep_scan; then
    for root in ${HOUSEKEEP_UNIT_ROOTS[@]+"${HOUSEKEEP_UNIT_ROOTS[@]}"}; do
      housekeep_process_unit "$root"
    done
    housekeep_delete_finals
    housekeep_delete_orphan_marks
  fi
  counts=("purged_pending_entries=$HOUSEKEEP_PURGED" "deleted_run_units=$HOUSEKEEP_DELETED_UNITS" "deleted_runs=$HOUSEKEEP_DELETED_RUNS"
    "deleted_final_crosscheck_requests=$HOUSEKEEP_DELETED_FINALS" "deleted_orphan_marks=$HOUSEKEEP_DELETED_MARKS" "kept_units=$HOUSEKEEP_KEPT_UNITS")
  printf '%s\n' "retention_days=$HOUSEKEEP_CONFIG_RETENTION_DAYS" "cutoff=$HOUSEKEEP_CUTOFF_TEXT" "${counts[@]}"
  execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO "housekeep finished ${counts[*]}"
  return "$HOUSEKEEP_RESULT"
}
