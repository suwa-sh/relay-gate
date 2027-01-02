#!/usr/bin/env bash
# usecase: 確報の依頼を登録する前に、動いている検証側(background)が終わるのを待つ。
# 仕様: _cross-cutting/api/cli-command-contract.yaml commands[final-crosscheck-runner.sh].background_wait /
#       docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/確報比較依頼を登録して終端状態まで待機する/tier-final-crosscheck.md
# 待つ対象は、確報の起動より前に本番が始まった実行。上限を過ぎても比較は行い、成功していない検証側を標準エラーに添える。
# 待っているあいだは標準出力・標準エラーに何も出さない。管理 DB は使わない。
# 依存: domain(visible_text / relay_gate_clock)、repository(background_progress / env_file)、gateway(execution_log)、usecase(command_config / final_config)

WAIT_FOR_BACKGROUND_LIMIT_SEC=604800
WAIT_FOR_BACKGROUND_WINDOW_SEC=604800
# role のディレクトリができてから、何も始まらないと判断するまでの秒数(仮置き)
WAIT_FOR_BACKGROUND_START_LIMIT_SEC=600
WAIT_FOR_BACKGROUND_INTERVAL_SEC=1
# まだ成功を確かめていない検証側(`<run_id> <role>`)と、中継の直前に標準エラーへ出す行
WAIT_FOR_BACKGROUND_TARGETS=()
WAIT_FOR_BACKGROUND_LINES=()

# 上限を読む(0 なら待たず、一覧も出さない)。final_config_load の直後に呼ぶ
# 戻り値: 0 / 2 … 設定エラー
wait_for_background_load_config() {
  if [ "${ENV_FILE_VALUES[kFINAL_WAIT_BACKGROUND_LIMIT_SEC]-}" = 0 ]; then
    WAIT_FOR_BACKGROUND_LIMIT_SEC=0
    return 0
  fi
  final_config_positive FINAL_WAIT_BACKGROUND_LIMIT_SEC WAIT_FOR_BACKGROUND_LIMIT_SEC
}

# 引数: facade_dir
wait_for_background_collect() {
  local index role
  WAIT_FOR_BACKGROUND_TARGETS=()
  relay_gate_clock_now
  relay_gate_clock_format_run_id_time $((RELAY_GATE_CLOCK_EPOCH - WAIT_FOR_BACKGROUND_WINDOW_SEC))
  background_progress_scan "$1" "$RELAY_GATE_CLOCK_TEXT"
  for index in ${BACKGROUND_PROGRESS_RUN_IDS[@]+"${!BACKGROUND_PROGRESS_RUN_IDS[@]}"}; do
    role=blue
    if [ "${BACKGROUND_PROGRESS_FOREGROUNDS[index]}" = blue ]; then
      role=green
    fi
    if [ -d "$1/${BACKGROUND_PROGRESS_RUN_IDS[index]}/$role" ]; then
      WAIT_FOR_BACKGROUND_TARGETS+=("${BACKGROUND_PROGRESS_RUN_IDS[index]} $role")
    fi
  done
}

# 結果を読み直す。成功した検証側は対象から外し、残りを出力の行にする
# 引数: facade_dir
# 戻り値: 0 … すべて終わった / 1 … まだ動いている
wait_for_background_refresh() {
  local target pending=0
  local -a rest=()
  WAIT_FOR_BACKGROUND_LINES=()
  for target in ${WAIT_FOR_BACKGROUND_TARGETS[@]+"${WAIT_FOR_BACKGROUND_TARGETS[@]}"}; do
    background_progress_read "$1" "${target% *}" "${target#* }" "$WAIT_FOR_BACKGROUND_START_LIMIT_SEC"
    if [ "$BACKGROUND_PROGRESS_RESULT" = succeeded ]; then
      continue
    fi
    rest+=("$target")
    WAIT_FOR_BACKGROUND_LINES+=("warn: background is not succeeded run_id=${target% *} role=${target#* } result=$BACKGROUND_PROGRESS_RESULT")
    if [ "$BACKGROUND_PROGRESS_RESULT" = running ]; then
      pending=1
    fi
  done
  WAIT_FOR_BACKGROUND_TARGETS=(${rest[@]+"${rest[@]}"})
  return "$pending"
}

# 引数: artifact_root
wait_for_background() {
  local root="$1/facade" started="$SECONDS" limit="$WAIT_FOR_BACKGROUND_LIMIT_SEC" line
  WAIT_FOR_BACKGROUND_LINES=()
  if [ "$limit" -eq 0 ]; then
    return 0
  fi
  if [ ! -d "$root" ] || [ ! -r "$root" ] || [ ! -x "$root" ]; then
    visible_text "$root"
    WAIT_FOR_BACKGROUND_LINES=("warn: background is not checked; artifact dir is not readable path: $VISIBLE_TEXT")
  else
    wait_for_background_collect "$root"
    if ! wait_for_background_refresh "$root"; then
      execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO "waiting background count=${#WAIT_FOR_BACKGROUND_TARGETS[@]} limit_sec=$limit"
      while [ $((SECONDS - started)) -lt "$limit" ]; do
        sleep "$WAIT_FOR_BACKGROUND_INTERVAL_SEC"
        if wait_for_background_refresh "$root"; then
          break
        fi
      done
    fi
    execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO \
      "background checked elapsed_sec=$((SECONDS - started)) not_succeeded=${#WAIT_FOR_BACKGROUND_LINES[@]}"
  fi
  for line in ${WAIT_FOR_BACKGROUND_LINES[@]+"${WAIT_FOR_BACKGROUND_LINES[@]}"}; do
    execution_log_write "$EXECUTION_LOG_NO_RUN_ID" WARN "${line#warn: }"
  done
}

# 比較の結果を中継する直前に、成功していない検証側を標準エラーに出す
wait_for_background_print() {
  if [ "${#WAIT_FOR_BACKGROUND_LINES[@]}" -gt 0 ]; then
    printf '%s\n' "${WAIT_FOR_BACKGROUND_LINES[@]}" >&2 || true
  fi
}
