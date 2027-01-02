#!/usr/bin/env bash
# usecase: RelayForegroundResultCommand(foreground slot の結果をジョブスケジューラへ中継する)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/
#       spec.md「処理フロー」「分岐条件一覧」/ tier-facade.md「出力契約」「UC ロジック」/
#       _cross-cutting/api/cli-command-contract.yaml shared_rules(result_settlement / unwritable_artifact_root.during_run /
#       operator_status_line / stop_processing)
# runner が終わった後に呼ばれ、結果を確定し(exitcode.txt が無ければ実装の記録から)、stdout.log / stderr.log をバイト単位で流し、
# relay-gate の都合で終わるときだけ状態行を標準エラーの最後に 1 行出して、返す終了コードを決める。
# 状態行を出すかは outcome.txt と aborted.txt で決める(終了コードの値では決めない)。管理 DB には触れない。
# 依存: usecase/launch_slots.sh(LAUNCH_SLOTS_RUN_ID / LAUNCH_SLOTS_RUN_DIR / LAUNCH_SLOTS_STOP_SIGNALED / launch_slots_shown)、
#       domain/operator_status_line.sh, domain/slot_execution.sh, repository/run_state_repo.sh, gateway/filesystem_adapter.sh,
#       gateway/implementation_process.sh(runner がいないときの停止)、gateway/run_lock.sh, gateway/pause.sh, gateway/execution_log.sh

# 状態行を標準エラーに出す(受け取り手が閉じていても、終了コードを変えない)
# 引数: status run_id
relay_result_print_status() {
  operator_status_line "$1" "$2"
  printf '%s\n' "$OPERATOR_STATUS_LINE" >&2 || true
}

# 停止を求められたが runner がもういないとき: 実装の記録の番号を使って直接止める(契約 shared_rules.stop_processing.request)
# 引数: role_dir
# 戻り値: 0 … 止まったことを確かめて aborted.txt を公開した / 1 … 確かめられない
relay_result_stop_orphan() {
  if ! implementation_process_read_record "$1" \
    || ! implementation_process_stop_group "$IMPLEMENTATION_PROCESS_GROUP" "$IMPLEMENTATION_PROCESS_START_TIME" "$JOB_RUNTIME_STOP_TIMEOUT_SEC"; then
    return 1
  fi
  run_state_repo_publish_aborted "$1"
}

# 手元の実装を包むシェルが終わる(running.lock が外れる)のを待つ。SSH では runner だけがロックを持つため、すぐに戻る。
# 待つ間に停止を求められたら、実装を直接止める
# 引数: slot role_dir
# 戻り値: 0 … ロックが外れた・止めた / 1 … 停止を確かめられなかった
relay_result_wait_implementation() {
  while ! run_lock_is_released "$LAUNCH_SLOTS_RUN_DIR/$RUN_STATE_RUNNING_LOCK_FILE"; do
    if [ "$LAUNCH_SLOTS_STOP_SIGNALED" = true ]; then
      run_state_repo_request_stop "$LAUNCH_SLOTS_RUN_DIR" blue green
      relay_result_stop_orphan "$2"
      return
    fi
    pause_seconds 0.5
  done
}

# 結果の確定(契約 shared_rules.result_settlement): runner が exitcode.txt を公開しないまま消えたときだけ呼ぶ
# 引数: slot role_dir
relay_result_settle() {
  local role_dir="$2" outcome="$SLOT_EXECUTION_OUTCOME_RESULT_UNKNOWN"
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" WARN "runner ended without exitcode run_id=$LAUNCH_SLOTS_RUN_ID role=$1"
  if ! relay_result_wait_implementation "$1" "$role_dir"; then
    outcome="$SLOT_EXECUTION_OUTCOME_STOP_UNCONFIRMED"
  elif [ -e "$role_dir/$FILESYSTEM_ADAPTER_ABORTED_FILE" ] || filesystem_adapter_exit_code_is_present "$role_dir"; then
    return 0
  elif filesystem_adapter_read_exit_code "$role_dir" "$FILESYSTEM_ADAPTER_IMPL_EXITCODE_FILE"; then
    if ! run_state_repo_logs_are_recoverable "$role_dir"; then
      # 公開しないで戻り、後段の完備条件に 2 行と終了コード 6 を出させる
      return 0
    fi
    run_state_repo_settle_logs "$role_dir" \
      && filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_EXITCODE_FILE" "$FILESYSTEM_ADAPTER_EXIT_CODE"
    return
  fi
  run_state_repo_publish_outcome "$role_dir" "$outcome"
}

# ファイルを 1 つ、変換せずに流す。受け取り手が閉じていて書けなくても続ける(終了コードは変えない)
# 引数: file fd(1 | 2)
relay_result_stream() {
  local status=0
  if [ "$2" -eq 1 ]; then
    cat -- "$1" 2>/dev/null || status=$?
  else
    cat -- "$1" >&2 || status=$?
  fi
  if [ "$status" -ne 0 ]; then
    launch_slots_shown "$1"
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" ERROR "relay failed run_id=$LAUNCH_SLOTS_RUN_ID path: $LAUNCH_SLOTS_SHOWN"
  fi
}

# stdout.log / stderr.log を標準出力・標準エラーへ流す
# 引数: slot stdout_file stderr_file exit_code(実行ログに残す値)
relay_result_stream_logs() {
  local started="$EPOCHREALTIME" finished stdout_bytes stderr_bytes
  stdout_bytes="$(wc -c <"$2" 2>/dev/null)" || stdout_bytes=0
  stderr_bytes="$(wc -c <"$3" 2>/dev/null)" || stderr_bytes=0
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" INFO \
    "relay started run_id=$LAUNCH_SLOTS_RUN_ID role=$1 exit_code=$4 stdout_bytes=$((stdout_bytes)) stderr_bytes=$((stderr_bytes))"
  relay_result_stream "$2" 1
  relay_result_stream "$3" 2
  finished="$EPOCHREALTIME"
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" INFO \
    "relay finished run_id=$LAUNCH_SLOTS_RUN_ID duration_ms=$(((${finished/[.,]/} - ${started/[.,]/}) / 1000))"
}

# 受け取り手へ返し終えた印を残す(起動スクリプトから呼ばれたときは、起動スクリプトが残す)
relay_result_mark_received() {
  if [ "${RELAY_GATE_LAUNCHER:-}" != 1 ]; then
    run_state_repo_publish_time "$LAUNCH_SLOTS_RUN_DIR/$RUN_STATE_RECEIVED_FILE" || true
  fi
}

# 結果を公開できなかった(置き場に書けなくなった)とき: 保存できた分を流し、実装の終了コードを返す
# (契約 shared_rules.unwritable_artifact_root.during_run)
# 引数: slot role_dir runner_exit_code
# 戻り値: 実装の終了コード / 6(結果不明・停止未確認)
relay_result_unsaved() {
  local slot="$1" role_dir="$2" exit_code="$3" name status=""
  local -a files=()
  relay_result_wait_implementation "$slot" "$role_dir" || status="$SLOT_EXECUTION_OUTCOME_STOP_UNCONFIRMED"
  for name in "$FILESYSTEM_ADAPTER_STDOUT_FILE" "$FILESYSTEM_ADAPTER_STDERR_FILE"; do
    if [ -f "$role_dir/$name" ]; then
      files+=("$role_dir/$name")
    elif [ -f "$role_dir/$name$FILESYSTEM_ADAPTER_TMP_SUFFIX" ]; then
      files+=("$role_dir/$name$FILESYSTEM_ADAPTER_TMP_SUFFIX")
    else
      files+=(/dev/null)
    fi
  done
  if [ -n "$status" ]; then
    exit_code="$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
  elif filesystem_adapter_read_exit_code "$role_dir" "$FILESYSTEM_ADAPTER_IMPL_EXITCODE_FILE"; then
    exit_code="$FILESYSTEM_ADAPTER_EXIT_CODE"
  elif [ "$exit_code" -gt 128 ]; then
    # runner がシグナルで消えて、実装の終了コードの記録も無い
    status="$SLOT_EXECUTION_OUTCOME_RESULT_UNKNOWN"
    exit_code="$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
  fi
  relay_result_stream_logs "$slot" "${files[0]}" "${files[1]}" "$exit_code"
  launch_slots_shown "$role_dir"
  printf '%s\n' "warn: runner result is not saved; output may be incomplete path: $LAUNCH_SLOTS_SHOWN" >&2 || true
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" WARN "runner result is not saved; output may be incomplete path: $LAUNCH_SLOTS_SHOWN"
  if [ -n "$status" ]; then
    relay_result_print_status "$status" "$LAUNCH_SLOTS_RUN_ID"
  fi
  return "$exit_code"
}

# RelayForegroundResultCommand
# 引数: slot runner_exit_code
# 戻り値: foreground の exitcode.txt の値 / 6(結果不明・停止未確認・中断・3 ファイルの不備)
relay_result_foreground() {
  local slot="$1" runner_exit_code="$2" role_dir="$LAUNCH_SLOTS_RUN_DIR/$1" exit_code=0
  if ! filesystem_adapter_exit_code_is_present "$role_dir" && [ ! -e "$role_dir/$FILESYSTEM_ADAPTER_ABORTED_FILE" ]; then
    if ! filesystem_adapter_dir_is_writable "$role_dir"; then
      relay_result_unsaved "$slot" "$role_dir" "$runner_exit_code"
      return
    fi
    # シグナルで消えた runner、または実装の記録があるときは結果の確定を試みる
    if [ "$runner_exit_code" -gt 128 ] || implementation_process_read_record "$role_dir" \
      || [ -f "$role_dir/$FILESYSTEM_ADAPTER_IMPL_EXITCODE_FILE" ] || [ "$LAUNCH_SLOTS_STOP_SIGNALED" = true ]; then
      if ! relay_result_settle "$slot" "$role_dir"; then
        relay_result_unsaved "$slot" "$role_dir" "$runner_exit_code"
        return
      fi
    fi
  fi

  if [ -e "$role_dir/$FILESYSTEM_ADAPTER_ABORTED_FILE" ] && ! filesystem_adapter_exit_code_is_present "$role_dir"; then
    if [ -f "$role_dir/$FILESYSTEM_ADAPTER_STDOUT_FILE" ] && [ -f "$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE" ]; then
      relay_result_stream_logs "$slot" "$role_dir/$FILESYSTEM_ADAPTER_STDOUT_FILE" "$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE" "$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
      relay_result_print_status "$OPERATOR_STATUS_ABORTED" "$LAUNCH_SLOTS_RUN_ID"
      relay_result_mark_received
      return "$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
    fi
  fi

  relay_foreground_result "$LAUNCH_SLOTS_RUN_ID" "$slot" "$role_dir" || exit_code=$?
  if [ "$RELAY_FOREGROUND_RESULT_VALID" = true ]; then
    run_state_repo_read_outcome "$role_dir"
    if [ -n "$RUN_STATE_OUTCOME" ]; then
      relay_result_print_status "$RUN_STATE_OUTCOME" "$LAUNCH_SLOTS_RUN_ID"
    fi
  fi
  if [ "$RELAY_FOREGROUND_RESULT_RELAYED" = true ] && parallel_run_completes_on_relay "${RAPID_CROSSCHECK_MODE:-}"; then
    run_state_repo_publish_time "$LAUNCH_SLOTS_RUN_DIR/$RUN_STATE_RELAYED_FILE" || true
  fi
  relay_result_mark_received
  return "$exit_code"
}
