#!/usr/bin/env bash
# domain: ハウスキープの判定(実行の単位の組み立て、実行ごとの終端判定、単位の判定、親子の削除順)。
# 仕様: docs/specs/latest/ハウスキープ業務/ハウスキープフロー/保持日数を過ぎた終了済みの実行と確報比較依頼を判定する/tier-ops.md /
#       cli-command-contract.yaml shared_rules.housekeep_rules
# この層は I/O を持たない。結果はグローバル変数で返す(サブシェルを使わない)。
# 依存: domain/local_time.sh
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 入力: 実行の run_id(昇順)と、run_id ごとの親の run_id(空白区切り。管理 DB と execution-spec.json の両方)
HOUSEKEEP_UNIT_RUN_IDS=()
declare -gA HOUSEKEEP_UNIT_PARENTS=()

# housekeep_unit_build の結果: 単位の先頭の run_id と、先頭ごとの単位内の run_id(昇順。空白区切り)
HOUSEKEEP_UNIT_ROOTS=()
declare -gA HOUSEKEEP_UNIT_MEMBERS=()

# 連結成分の代表を _HOUSEKEEP_UNIT_TOP に載せる(たどった先を縮める)
declare -gA _HOUSEKEEP_UNIT_LINKS=()
_HOUSEKEEP_UNIT_TOP=""
_housekeep_unit_find() {
  local node="$1" next
  _HOUSEKEEP_UNIT_TOP="$1"
  while [ "${_HOUSEKEEP_UNIT_LINKS["$_HOUSEKEEP_UNIT_TOP"]:-$_HOUSEKEEP_UNIT_TOP}" != "$_HOUSEKEEP_UNIT_TOP" ]; do
    _HOUSEKEEP_UNIT_TOP="${_HOUSEKEEP_UNIT_LINKS["$_HOUSEKEEP_UNIT_TOP"]}"
  done
  while [ "$node" != "$_HOUSEKEEP_UNIT_TOP" ]; do
    next="${_HOUSEKEEP_UNIT_LINKS["$node"]}"
    _HOUSEKEEP_UNIT_LINKS["$node"]="$_HOUSEKEEP_UNIT_TOP"
    node="$next"
  done
}

# 親の run_id でつながる実行を 1 単位にまとめる。集合に無い親も結び目として使う(同じ親を持つ兄弟は 1 単位)
housekeep_unit_build() {
  local run_id parent top root has_parent
  local -A exists=() members=() roots=()
  local -a tops=()
  HOUSEKEEP_UNIT_ROOTS=()
  HOUSEKEEP_UNIT_MEMBERS=()
  _HOUSEKEEP_UNIT_LINKS=()
  for run_id in ${HOUSEKEEP_UNIT_RUN_IDS[@]+"${HOUSEKEEP_UNIT_RUN_IDS[@]}"}; do
    exists["$run_id"]=1
    for parent in ${HOUSEKEEP_UNIT_PARENTS["$run_id"]:-}; do
      _housekeep_unit_find "$parent"
      top="$_HOUSEKEEP_UNIT_TOP"
      _housekeep_unit_find "$run_id"
      if [ "$top" != "$_HOUSEKEEP_UNIT_TOP" ]; then
        _HOUSEKEEP_UNIT_LINKS["$_HOUSEKEEP_UNIT_TOP"]="$top"
      fi
    done
  done
  for run_id in ${HOUSEKEEP_UNIT_RUN_IDS[@]+"${HOUSEKEEP_UNIT_RUN_IDS[@]}"}; do
    _housekeep_unit_find "$run_id"
    top="$_HOUSEKEEP_UNIT_TOP"
    if [ -z "${members["$top"]:-}" ]; then
      tops+=("$top")
    fi
    members["$top"]+="${members["$top"]:+ }$run_id"
    has_parent=false
    for parent in ${HOUSEKEEP_UNIT_PARENTS["$run_id"]:-}; do
      if [ -n "${exists["$parent"]:-}" ]; then
        has_parent=true
      fi
    done
    if [ "$has_parent" = false ] && [ -z "${roots["$top"]:-}" ]; then
      roots["$top"]="$run_id"
    fi
  done
  for top in ${tops[@]+"${tops[@]}"}; do
    root="${roots["$top"]:-${members["$top"]%% *}}"
    HOUSEKEEP_UNIT_ROOTS+=("$root")
    HOUSEKEEP_UNIT_MEMBERS["$root"]="${members["$top"]}"
  done
}

# 単位内の親子の深さ(先頭が 0)を HOUSEKEEP_UNIT_DEPTHS に載せる
# 引数: root_run_id
declare -gA HOUSEKEEP_UNIT_DEPTHS=()
housekeep_unit_depths() {
  local run_id parent changed=true rounds=0
  local -a members
  read -r -a members <<<"${HOUSEKEEP_UNIT_MEMBERS["$1"]}"
  HOUSEKEEP_UNIT_DEPTHS=()
  for run_id in "${members[@]}"; do
    HOUSEKEEP_UNIT_DEPTHS["$run_id"]=0
  done
  # 親子が輪になった記録でも終わるように、実行の数だけ繰り返す
  while [ "$changed" = true ] && [ "$rounds" -lt "${#members[@]}" ]; do
    changed=false
    rounds=$((rounds + 1))
    for run_id in "${members[@]}"; do
      for parent in ${HOUSEKEEP_UNIT_PARENTS["$run_id"]:-}; do
        if [ -n "${HOUSEKEEP_UNIT_DEPTHS["$parent"]:-}" ] \
          && [ "${HOUSEKEEP_UNIT_DEPTHS["$run_id"]}" -le "${HOUSEKEEP_UNIT_DEPTHS["$parent"]}" ]; then
          HOUSEKEEP_UNIT_DEPTHS["$run_id"]=$((HOUSEKEEP_UNIT_DEPTHS["$parent"] + 1))
          changed=true
        fi
      done
    done
  done
}

# ---- 実行ごとの判定 ----

# 結果: HOUSEKEEP_MEMBER_STATE(finished / unfinished / undeterminable)、終わっているときの終了日時(epoch 秒)、
# 終端なのに completed_at が無い行のテーブル名(空白区切り)
HOUSEKEEP_MEMBER_STATE=""
HOUSEKEEP_MEMBER_ENDED=""
HOUSEKEEP_MEMBER_NULL_TABLES=""

# 管理 DB の行で判定する(judge_member_db)
# 引数: parallel_runs の「状態 completed_at」 slot_executions の「mode 状態 completed_at」の並び(行は `;` 区切り)
#       rapid_crosscheck_requests の「状態 completed_at」(行が無ければ空) 途中で消えた foreground の running.lock の更新日時(空可)
#       completed_at は yyyy-mm-ddThh:mm:ss(NULL は `-`)
housekeep_unit_judge_db() {
  local vanished="$4" status completed mode row latest=""
  local -a rows
  HOUSEKEEP_MEMBER_STATE=finished
  HOUSEKEEP_MEMBER_ENDED="$vanished"
  HOUSEKEEP_MEMBER_NULL_TABLES=""
  read -r status completed <<<"$1"
  if [ "$status" != COMPLETED ] && [ "$status" != ABORTED ]; then
    if [ -z "$vanished" ]; then
      HOUSEKEEP_MEMBER_STATE=unfinished
    fi
  elif [ "$completed" != - ]; then
    latest="$completed"
  elif [ -z "$vanished" ]; then
    HOUSEKEEP_MEMBER_NULL_TABLES+=" parallel_runs"
  fi
  IFS=';' read -r -a rows <<<"$2"
  for row in ${rows[@]+"${rows[@]}"}; do
    read -r mode status completed <<<"$row"
    if [ "$completed" != - ] && [[ "$completed" > "$latest" ]]; then
      latest="$completed"
    fi
    case "$status" in
      SUCCEEDED | FAILED | ABORTED)
        if [ "$completed" = - ] && [[ -z "$vanished" || "$mode" != foreground ]] \
          && [[ "$HOUSEKEEP_MEMBER_NULL_TABLES" != *slot_executions* ]]; then
          HOUSEKEEP_MEMBER_NULL_TABLES+=" slot_executions"
        fi
        ;;
      *)
        if [ -z "$vanished" ] || [ "$mode" != foreground ]; then
          HOUSEKEEP_MEMBER_STATE=unfinished
        fi
        ;;
    esac
  done
  if [ -n "$3" ]; then
    read -r status completed <<<"$3"
    case "$status" in
      SUCCEEDED | FAILED | ABORTED)
        if [ "$completed" = - ]; then
          HOUSEKEEP_MEMBER_NULL_TABLES+=" rapid_crosscheck_requests"
        elif [[ "$completed" > "$latest" ]]; then
          latest="$completed"
        fi
        ;;
      *) HOUSEKEEP_MEMBER_STATE=unfinished ;;
    esac
  fi
  if [ "$HOUSEKEEP_MEMBER_STATE" != finished ]; then
    HOUSEKEEP_MEMBER_NULL_TABLES=""
    return 0
  fi
  if [ -n "$latest" ]; then
    if ! local_time_epoch "${latest//[-:]/}"; then
      HOUSEKEEP_MEMBER_STATE=undeterminable
      return 0
    fi
    if [ -z "$HOUSEKEEP_MEMBER_ENDED" ] || [ "$LOCAL_TIME_EPOCH" -gt "$HOUSEKEEP_MEMBER_ENDED" ]; then
      HOUSEKEEP_MEMBER_ENDED="$LOCAL_TIME_EPOCH"
    fi
  fi
  if [ -n "$HOUSEKEEP_MEMBER_NULL_TABLES" ] || [ -z "$HOUSEKEEP_MEMBER_ENDED" ]; then
    HOUSEKEEP_MEMBER_STATE=undeterminable
  fi
}

# 単位の判定。残す理由を HOUSEKEEP_UNIT_REASON に載せる(空なら削除の対象)
# 引数: 判定できない実行の数 終わっていない実行の数 最も遅い終了日時 cutoff(epoch 秒)
HOUSEKEEP_UNIT_REASON=""
housekeep_unit_judge() {
  HOUSEKEEP_UNIT_REASON=""
  if [ "$1" -gt 0 ]; then
    HOUSEKEEP_UNIT_REASON=undeterminable
  elif [ "$2" -gt 0 ]; then
    HOUSEKEEP_UNIT_REASON=unfinished
  elif [ "$3" -ge "$4" ]; then
    HOUSEKEEP_UNIT_REASON=within_retention
  fi
}
