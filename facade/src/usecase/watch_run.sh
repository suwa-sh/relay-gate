#!/usr/bin/env bash
# usecase: WatchRunCommand(番人 entrypoint.sh の本体。facade を起動し、本番が終わるまで見届けて、本当の終了コードを返す)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/コンテナで業務ジョブを見届ける/spec.md「処理フロー」「計算ルール一覧」/
#       tier-facade.md「UC ロジック」/ _cross-cutting/api/cli-command-contract.yaml commands の entrypoint.sh、
#       shared_rules(running_lock / stop_processing / operator_status_line)
# 行うのは、起動する、待つ、停止を伝える、終了コードを返す、の 4 つだけ。出力の代わりの中継、結果の公開、受け取りの印は行わない。
# 孤児になったプロセスは、最初のプロセスの bash が wait の間に引き取る。
# 依存: domain/cli_field.sh, domain/slot_launch_plan.sh, domain/slot_execution.sh, domain/operator_status_line.sh, domain/relay_gate_clock.sh,
#       repository/run_state_repo.sh, repository/job_runtime_config.sh, gateway/runner_process_adapter.sh,
#       gateway/implementation_process.sh, gateway/run_lock.sh, gateway/pause.sh, gateway/execution_log.sh, gateway/filesystem_adapter.sh

WATCH_RUN_SCRIPT_NAME="entrypoint.sh"
WATCH_RUN_RUNTIME_FILE="job-runtime.env"
WATCH_RUN_EXIT_EXECUTION_ERROR=6
# TERM で終わったプロセスの終了コード
WATCH_RUN_EXIT_TERM=143
# runner の停止処理(STOP_TIMEOUT_SEC)に、結果を残すまでの分を足して待つ秒数(契約 shared_rules.stop_processing.request)
WATCH_RUN_STOP_GRACE_SEC=30

WATCH_RUN_ID=""
WATCH_RUN_DIR=""
WATCH_RUN_FACADE_PID=""
WATCH_RUN_STOPPING=false
# 番人が実装を直接止めた結果(空 | aborted | stop-unconfirmed)
WATCH_RUN_STOP_RESULT=""

# TERM / INT を受けたとき: facade がいれば渡す(facade が停止処理を行う)
watch_run_on_stop_signal() {
  WATCH_RUN_STOPPING=true
  if [ -n "$WATCH_RUN_FACADE_PID" ]; then
    kill -TERM "$WATCH_RUN_FACADE_PID" 2>/dev/null || true
  fi
}

# run_id を発行する。結果は SLOT_LAUNCH_RUN_ID
# 引数: job_id
watch_run_issue_run_id() {
  local raw
  raw="$(LC_ALL=C od -An -N4 -tx1 /dev/urandom 2>/dev/null)" || return 1
  raw="${raw//[$' \t\n']/}"
  slot_launch_hex8_is_valid "$raw" || return 1
  relay_gate_clock_now
  relay_gate_clock_format_run_id_time "$RELAY_GATE_CLOCK_EPOCH"
  slot_launch_run_id "$RELAY_GATE_CLOCK_TEXT" "$1" "$raw"
}

watch_run_log() {
  execution_log_write "${WATCH_RUN_ID:-$EXECUTION_LOG_NO_RUN_ID}" "$1" "$2"
}

# role のディレクトリの実装を、番号の記録を使って直接止める(runner がもういないとき)
# 引数: role
watch_run_stop_implementation() {
  if implementation_process_read_record "$WATCH_RUN_DIR/$1" \
    && implementation_process_stop_group "$IMPLEMENTATION_PROCESS_GROUP" "$IMPLEMENTATION_PROCESS_START_TIME" "$JOB_RUNTIME_STOP_TIMEOUT_SEC"; then
    WATCH_RUN_STOP_RESULT="$OPERATOR_STATUS_ABORTED"
    watch_run_log INFO "implementation stopped role=$1"
  else
    WATCH_RUN_STOP_RESULT="$OPERATOR_STATUS_STOP_UNCONFIRMED"
    watch_run_log WARN "implementation stop is not confirmed role=$1"
  fi
}

# facade が先に消えたとき: 続いている処理の終わりを待つ。上限は設けない。
# 停止を求められたら stop-requested.txt を書いて runner に任せ、runner がいなければ実装を直接止める
# 引数: role(待つ相手) is_running(まだ続いているかを返す関数) stop_role...(停止を求める role)
watch_run_wait() {
  local role="$1" is_running="$2" deadline=""
  shift 2
  watch_run_log INFO "waiting for the end of role=${role:--}"
  while "$is_running" "$role"; do
    if [ "$WATCH_RUN_STOPPING" = true ]; then
      if [ -z "$deadline" ]; then
        watch_run_log WARN "stop requested roles=$*"
        run_state_repo_request_stop "$WATCH_RUN_DIR" "$@"
        deadline=$((SECONDS + JOB_RUNTIME_STOP_TIMEOUT_SEC + WATCH_RUN_STOP_GRACE_SEC))
      fi
      if [ -n "$role" ] && { [ "$SECONDS" -ge "$deadline" ] || ! runner_process_adapter_run_is_active "$WATCH_RUN_ID" "$role"; }; then
        watch_run_stop_implementation "$role"
        [ "$WATCH_RUN_STOP_RESULT" = "$OPERATOR_STATUS_ABORTED" ] || return 0
      fi
    fi
    pause_seconds 0.5
  done
}

# shellcheck disable=SC2317  # watch_run_wait が呼ぶ
watch_run_foreground_is_running() {
  ! run_lock_is_released "$WATCH_RUN_DIR/$RUN_STATE_RUNNING_LOCK_FILE"
}

# shellcheck disable=SC2317  # watch_run_wait が呼ぶ
watch_run_background_is_running() {
  runner_process_adapter_run_is_active "$WATCH_RUN_ID" "$1" && return 0
  implementation_process_read_record "$WATCH_RUN_DIR/$1" \
    && implementation_process_group_is_alive "$IMPLEMENTATION_PROCESS_GROUP" "$IMPLEMENTATION_PROCESS_START_TIME"
}

# 状態行を標準エラーに出す
# 引数: status
watch_run_print_status() {
  operator_status_line "$1" "$WATCH_RUN_ID"
  printf '%s\n' "$OPERATOR_STATUS_LINE" >&2 || true
  watch_run_log WARN "foreground ended status=$1"
}

# 本番の終わりを待ち、成果物の記録から返す値を決める(計算ルール「番人の終了コード」)
# 引数: facade の終了コード
watch_run_settle_foreground() {
  local role="" role_dir status=""
  { IFS= read -r role <"$WATCH_RUN_DIR/$RUN_STATE_RUNNING_LOCK_FILE"; } 2>/dev/null || true
  [[ "$role" =~ ^(blue|green)$ ]] || role=""
  role_dir="$WATCH_RUN_DIR${role:+/$role}"
  if [ "$1" -gt 128 ]; then
    watch_run_wait "$role" watch_run_foreground_is_running blue green
  fi
  FILESYSTEM_ADAPTER_EXIT_CODE=""
  if [ -n "$role" ] && filesystem_adapter_exit_code_is_present "$role_dir"; then
    if ! filesystem_adapter_read_exit_code "$role_dir" \
      || [ ! -f "$role_dir/$FILESYSTEM_ADAPTER_STDOUT_FILE" ] || [ ! -r "$role_dir/$FILESYSTEM_ADAPTER_STDOUT_FILE" ] \
      || [ ! -f "$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE" ] || [ ! -r "$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE" ]; then
      cli_field_safe_text "$role_dir"
      printf 'error: foreground runner result incomplete run_id=%s role=%s\nartifact_dir: %s\n' "$WATCH_RUN_ID" "$role" "$CLI_FIELD_SAFE_TEXT" >&2 || true
      return "$WATCH_RUN_EXIT_EXECUTION_ERROR"
    fi
    if [ "$FILESYSTEM_ADAPTER_EXIT_CODE" -eq "$1" ]; then
      # 業務処理自身が 128 より大きい値で終わった(facade は最後まで中継した)
      return "$1"
    fi
  fi
  if [ "$1" -eq "$WATCH_RUN_EXIT_TERM" ] && [ "$WATCH_RUN_STOPPING" = true ] && [ -z "$role" ]; then
    # 停止の要求が、受ける準備を終える前の facade に届いた(本番はまだ起動していない)
    watch_run_print_status "$OPERATOR_STATUS_ABORTED"
    return "$WATCH_RUN_EXIT_EXECUTION_ERROR"
  fi
  RUN_STATE_OUTCOME=""
  if [ -n "$role" ]; then
    run_state_repo_read_outcome "$role_dir"
  fi
  if [ -z "$FILESYSTEM_ADAPTER_EXIT_CODE" ] && [ -e "$role_dir/$FILESYSTEM_ADAPTER_ABORTED_FILE" ]; then
    status="$OPERATOR_STATUS_ABORTED"
  elif [ -n "$RUN_STATE_OUTCOME" ]; then
    status="$RUN_STATE_OUTCOME"
  elif [ -n "$FILESYSTEM_ADAPTER_EXIT_CODE" ]; then
    :
  elif [ -n "$WATCH_RUN_STOP_RESULT" ]; then
    # 止めた実装の終了コードは、業務処理の結果として返さない
    status="$WATCH_RUN_STOP_RESULT"
  elif [ -z "$role" ] || ! filesystem_adapter_read_exit_code "$role_dir" "$FILESYSTEM_ADAPTER_IMPL_EXITCODE_FILE"; then
    status="$SLOT_EXECUTION_OUTCOME_RESULT_UNKNOWN"
  fi
  cli_field_safe_text "$role_dir"
  printf '%s\n' "error: relay interrupted; output is kept run_id=$WATCH_RUN_ID path: $CLI_FIELD_SAFE_TEXT" >&2 || true
  if [ -n "$status" ]; then
    watch_run_print_status "$status"
    return "$WATCH_RUN_EXIT_EXECUTION_ERROR"
  fi
  return "$FILESYSTEM_ADAPTER_EXIT_CODE"
}

# WatchRunCommand
# 引数: facade(起動する facade.sh) run_id(空可。facade が引数の誤りで終わるとき) only(foreground | background) facade の引数...
# 戻り値: 番人の終了コード
watch_run() {
  local facade="$1" only="$3" status role warning
  WATCH_RUN_ID="$2"
  shift 3
  # facade.sh と同じく、実行ログを書けなくても続ける(知らせるのは facade)
  execution_log_open "$WATCH_RUN_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR" || true
  job_runtime_config_load "$RELAY_GATE_CONFIG_DIR/$WATCH_RUN_RUNTIME_FILE"
  for warning in ${JOB_RUNTIME_CONFIG_WARNINGS[@]+"${JOB_RUNTIME_CONFIG_WARNINGS[@]}"}; do
    watch_run_log WARN "$warning"
  done
  WATCH_RUN_DIR="$(slot_launch_artifact_dir "$RELAY_GATE_ARTIFACT_ROOT" "$WATCH_RUN_ID")"

  # ジョブ制御を有効にして起動する(別のプロセスグループになり、シグナルの受け方が既定のままになる)
  set -m
  "$facade" "$@" &
  WATCH_RUN_FACADE_PID=$!
  set +m
  watch_run_log INFO "facade started pid=$WATCH_RUN_FACADE_PID only=$only"
  # PID を控える前に停止を求められていたら、控えた直後に渡し直す
  [ "$WATCH_RUN_STOPPING" = false ] || kill -TERM "$WATCH_RUN_FACADE_PID" 2>/dev/null || true
  until runner_process_adapter_wait "$WATCH_RUN_FACADE_PID"; do
    watch_run_log WARN "signal received while facade is running stopping=$WATCH_RUN_STOPPING"
  done
  status="$RUNNER_PROCESS_EXIT_CODE"
  WATCH_RUN_FACADE_PID=""
  watch_run_log INFO "facade finished exit_code=$status"

  if [ "$status" -gt 128 ] && [ -n "$WATCH_RUN_ID" ]; then
    if [ "$only" = background ]; then
      for role in blue green; do
        # 本番の slot(running.lock の role)は、別のコンテナの番人が見届ける
        if ! grep -qx "$role" "$WATCH_RUN_DIR/$RUN_STATE_RUNNING_LOCK_FILE" 2>/dev/null; then
          watch_run_wait "$role" watch_run_background_is_running "$role"
        fi
      done
    else
      status=0
      watch_run_settle_foreground "$RUNNER_PROCESS_EXIT_CODE" || status=$?
    fi
  elif [ "$status" -gt 128 ]; then
    status="$WATCH_RUN_EXIT_EXECUTION_ERROR"
  fi
  watch_run_log INFO "finished exit_code=$status"
  return "$status"
}
