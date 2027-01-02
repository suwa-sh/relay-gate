#!/usr/bin/env bash
# usecase: 検証側(background)を、本番の実績と同じ順番で動かすための待ち(検証の受け持ちの一部)。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.background_order /
#       docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/slot 実行モードを選択して runner を起動する/tier-facade.md
# 自分の本番が始まる前に本番が片付いていた run の検証側を待つ。本番で重なっていた run は待たない。前後は記録のファイルの時刻で比べる。
# 待つ相手を決めて結果を残すだけで、起動も停止もしない(usecase/run_verification.sh が行う)。
# 依存: repository/{background_progress,job_runtime_config,run_state_repo}.sh, domain/relay_gate_clock.sh,
#       gateway/{filesystem_adapter,execution_log}.sh, usecase/launch_slots.sh の文脈

# さかのぼる秒数と、始める側が消えたと判断するまでに FOREGROUND_START_LIMIT_SEC へ足す秒数(仮置き)
ORDER_BACKGROUND_WINDOW_SEC=604800
ORDER_BACKGROUND_START_MARGIN_SEC=300

# まだ成功を確かめていない前の run と、その結果(添字は run_id)
ORDER_BACKGROUND_RUN_IDS=()
declare -gA ORDER_BACKGROUND_RESULTS=()

# foreground が片付いた記録のファイルを ORDER_BACKGROUND_SETTLED に載せる(片付いていなければ空)
# 引数: fg_dir
ORDER_BACKGROUND_SETTLED=""
order_background_find_settled() {
  ORDER_BACKGROUND_SETTLED=""
  if [ -e "$1/$FILESYSTEM_ADAPTER_EXITCODE_FILE" ]; then
    ORDER_BACKGROUND_SETTLED="$1/$FILESYSTEM_ADAPTER_EXITCODE_FILE"
  elif [ -e "$1/$FILESYSTEM_ADAPTER_ABORTED_FILE" ]; then
    ORDER_BACKGROUND_SETTLED="$1/$FILESYSTEM_ADAPTER_ABORTED_FILE"
  fi
}

# 前の run を 1 回だけ決める(foreground が始まった後に呼ぶ。後から前の run が増えることはない)
# 引数: background_role
ORDER_BACKGROUND_ROOT=""
ORDER_BACKGROUND_ROLE=""
order_background_collect() {
  local own="$LAUNCH_SLOTS_RUN_DIR/$SLOT_LAUNCH_PLAN_FOREGROUND/$FILESYSTEM_ADAPTER_STARTED_AT_FILE" index run_id
  ORDER_BACKGROUND_ROLE="$1"
  ORDER_BACKGROUND_ROOT="${LAUNCH_SLOTS_RUN_DIR%/*}"
  ORDER_BACKGROUND_RUN_IDS=()
  ORDER_BACKGROUND_RESULTS=()
  if [ "$JOB_RUNTIME_BACKGROUND_ORDER" = off ]; then
    return 0
  fi
  relay_gate_clock_now
  relay_gate_clock_format_run_id_time $((RELAY_GATE_CLOCK_EPOCH - ORDER_BACKGROUND_WINDOW_SEC))
  background_progress_scan "$ORDER_BACKGROUND_ROOT" "$RELAY_GATE_CLOCK_TEXT"
  for index in ${BACKGROUND_PROGRESS_RUN_IDS[@]+"${!BACKGROUND_PROGRESS_RUN_IDS[@]}"}; do
    run_id="${BACKGROUND_PROGRESS_RUN_IDS[index]}"
    # 切り替えの前の run は、検証側の実装が違う
    if [ "$run_id" = "$LAUNCH_SLOTS_RUN_ID" ] || [ "${BACKGROUND_PROGRESS_FOREGROUNDS[index]}" != "$SLOT_LAUNCH_PLAN_FOREGROUND" ]; then
      continue
    fi
    order_background_find_settled "$ORDER_BACKGROUND_ROOT/$run_id/$SLOT_LAUNCH_PLAN_FOREGROUND"
    if [ -z "$ORDER_BACKGROUND_SETTLED" ] || [ "$ORDER_BACKGROUND_SETTLED" -nt "$own" ] \
      || { [ ! "$own" -nt "$ORDER_BACKGROUND_SETTLED" ] && [[ "$run_id" > "$LAUNCH_SLOTS_RUN_ID" ]]; }; then
      continue
    fi
    # role のディレクトリが無い run は、検証を行わない run
    if [ -d "$ORDER_BACKGROUND_ROOT/$run_id/$ORDER_BACKGROUND_ROLE" ]; then
      ORDER_BACKGROUND_RUN_IDS+=("$run_id")
    fi
  done
}

# 前の run の結果を読み直す。成功した run は対象から外す
# 戻り値: 0 … すべて片付いた / 1 … まだ動いている run がある
order_background_refresh() {
  local run_id pending=0 limit=$((JOB_RUNTIME_FOREGROUND_START_LIMIT_SEC + ORDER_BACKGROUND_START_MARGIN_SEC))
  local -a rest=()
  for run_id in ${ORDER_BACKGROUND_RUN_IDS[@]+"${ORDER_BACKGROUND_RUN_IDS[@]}"}; do
    background_progress_read "$ORDER_BACKGROUND_ROOT" "$run_id" "$ORDER_BACKGROUND_ROLE" "$limit"
    if [ "$BACKGROUND_PROGRESS_RESULT" = succeeded ]; then
      continue
    fi
    rest+=("$run_id")
    ORDER_BACKGROUND_RESULTS[$run_id]="$BACKGROUND_PROGRESS_RESULT"
    if [ "$BACKGROUND_PROGRESS_RESULT" = running ]; then
      pending=1
    fi
  done
  ORDER_BACKGROUND_RUN_IDS=(${rest[@]+"${rest[@]}"})
  return "$pending"
}

# 待ち始めたことを残す(1 行目は待つ上限、2 行目からは待っている run)
order_background_mark_waiting() {
  local run_id text="limit_sec=$JOB_RUNTIME_BACKGROUND_WAIT_LIMIT_SEC" count=0
  for run_id in "${ORDER_BACKGROUND_RUN_IDS[@]}"; do
    if [ "${ORDER_BACKGROUND_RESULTS[$run_id]}" = running ]; then
      text+=$'\n'"run_id=$run_id"
      count=$((count + 1))
    fi
  done
  filesystem_adapter_publish_file "$LAUNCH_SLOTS_RUN_DIR/$ORDER_BACKGROUND_ROLE/$RUN_STATE_WAITING_FILE" "$text" || true
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" INFO \
    "background waiting role=$ORDER_BACKGROUND_ROLE predecessors=$count limit_sec=$JOB_RUNTIME_BACKGROUND_WAIT_LIMIT_SEC"
}

# 待ち終えた後に、成功しなかった前の run を残す(まだ動いている run は timeout)
order_background_record_unsucceeded() {
  local run_id result text=""
  for run_id in ${ORDER_BACKGROUND_RUN_IDS[@]+"${ORDER_BACKGROUND_RUN_IDS[@]}"}; do
    result="${ORDER_BACKGROUND_RESULTS[$run_id]}"
    [ "$result" != running ] || result=timeout
    text+="${text:+$'\n'}run_id=$run_id result=$result"
  done
  if [ -z "$text" ]; then
    return 0
  fi
  filesystem_adapter_publish_file "$LAUNCH_SLOTS_RUN_DIR/$ORDER_BACKGROUND_ROLE/$RUN_STATE_PREDECESSORS_FILE" "$text" || true
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" WARN \
    "background starts although predecessors are not succeeded role=$ORDER_BACKGROUND_ROLE predecessors=${#ORDER_BACKGROUND_RUN_IDS[@]}"
}
