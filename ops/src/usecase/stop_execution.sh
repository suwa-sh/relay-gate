#!/usr/bin/env bash
# usecase: slot の処理を止め、止まったことを確かめて、中止か停止未確認を成果物に残す。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.stop_processing・local_record・remote_record・running_lock
# runner がいれば stop-requested.txt で runner に任せる(別のコンテナで動く実行も、成果物の置き場が同じなら止まる)。
# runner がいなければ、実装の記録の番号で直接止める。確かめられない番号へは、シグナルを送らない。
# 依存: domain(slot_execution / remote_record / execution_spec_reader / relay_gate_clock)、repository(run_state_repo / slot_artifact_repo)、
#       gateway(filesystem_adapter / implementation_process / local_process / ssh_adapter / pause / execution_log)

# TERM を送ってから KILL を送るまでの秒数(job-runtime.env の STOP_TIMEOUT_SEC)
STOP_EXECUTION_TIMEOUT_SEC=60
# runner の停止処理に、結果を残すまでの分を足して待つ秒数(契約 stop_processing.request)
STOP_EXECUTION_GRACE_SEC=30
# SSH 先で止める接続に、停止の待ち時間へ足す秒数(契約 stop_processing.steps。仮置き)
STOP_EXECUTION_SSH_GRACE_SEC=20

# job-runtime.env の STOP_TIMEOUT_SEC を読む。使えない値は、業務ジョブの起動側と同じく既定値で続ける
# 引数: config_dir
stop_execution_load_config() {
  if env_file_load "$1/job-runtime.env" && [[ "${ENV_FILE_VALUES[kSTOP_TIMEOUT_SEC]-}" =~ ^[1-9][0-9]{0,8}$ ]]; then
    STOP_EXECUTION_TIMEOUT_SEC="${ENV_FILE_VALUES[kSTOP_TIMEOUT_SEC]}"
  fi
}

# slot の状態を成果物から決める。結果は SLOT_EXECUTION_STATUS(未起動は空)と SLOT_ARTIFACT_OUTCOME
# 引数: role_dir
stop_execution_read_status() {
  local exited=false aborted=false
  slot_artifact_repo_read_result "$1"
  if [ -n "$SLOT_ARTIFACT_EXIT_CODE" ]; then
    exited=true
  fi
  if slot_artifact_repo_is_aborted "$1"; then
    aborted=true
  fi
  judge_slot_status "$exited" "$SLOT_ARTIFACT_EXIT_CODE" "$aborted" "$SLOT_ARTIFACT_OUTCOME"
  if [ "$SLOT_EXECUTION_STATUS" = RUNNING ] && [ ! -e "$1/$FILESYSTEM_ADAPTER_STARTED_AT_FILE" ]; then
    # shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
    SLOT_EXECUTION_STATUS=""
  fi
}

# runner がもういないと分かるか(分からないときは、いるかもしれないとして待つ)
# 引数: run_dir run_id role is_foreground(true|false)
stop_execution_runner_is_gone() {
  # 結果不明・停止未確認は runner が最後に残す
  if [ -n "$SLOT_ARTIFACT_OUTCOME" ]; then
    return 0
  fi
  if runner_process_adapter_run_is_active "$2" "$3"; then
    return 1
  fi
  # 本番の runner と手元の実装は、終わるまで running.lock を持つ
  if [ "$4" = true ] && [ -e "$1/$RUN_STATE_RUNNING_LOCK_FILE" ]; then
    local_process_check_lock "$1/$RUN_STATE_RUNNING_LOCK_FILE"
    if [ "$LOCAL_PROCESS_STATE" = stopped ]; then
      return 0
    fi
  fi
  # 実装の番号をこのホストで確かめられるなら、runner もこのホストで探せている
  local_process_check_record "$1/$3"
  [ "$LOCAL_PROCESS_STATE" != unknown ]
}

# runner がいない slot を、実装の記録を使って止める
# 引数: run_dir run_id role is_foreground(true|false)
# 戻り値: 0 … 止まったことを確かめた / 1 … 確かめられない
stop_execution_directly() {
  slot_artifact_repo_read_target "$1" "$3"
  case "$SLOT_ARTIFACT_LOCATION" in
    remote)
      ssh_adapter_is_available || return 1
      remote_record_stop_form "$2" "$3" "$STOP_EXECUTION_TIMEOUT_SEC"
      ssh_adapter_run "$((STOP_EXECUTION_TIMEOUT_SEC + STOP_EXECUTION_SSH_GRACE_SEC))" /dev/null \
        "$SLOT_ARTIFACT_USER" "$SLOT_ARTIFACT_HOST" "$REMOTE_RECORD_COMMAND" || true
      ssh_adapter_output_has "$REMOTE_RECORD_LINE_STOPPED"
      ;;
    local)
      if [ "$4" = true ] && [ -e "$1/$RUN_STATE_RUNNING_LOCK_FILE" ]; then
        # 手元の実装は running.lock を持ち続ける。外れていれば動いていない
        local_process_check_lock "$1/$RUN_STATE_RUNNING_LOCK_FILE"
        [ "$LOCAL_PROCESS_STATE" != stopped ] || return 0
      fi
      local_process_check_record "$1/$3"
      [ "$LOCAL_PROCESS_STATE" != stopped ] || return 0
      implementation_process_read_record "$1/$3" \
        && implementation_process_stop_group "$IMPLEMENTATION_PROCESS_GROUP" "$IMPLEMENTATION_PROCESS_START_TIME" "$STOP_EXECUTION_TIMEOUT_SEC"
      ;;
    *) return 1 ;;
  esac
}

# 停止を求め、runner がいる slot の終わりを待つ
# 引数: run_dir run_id foreground_role(空可) role...(動いている slot)
stop_execution_request() {
  local run_dir="$1" run_id="$2" foreground="$3" deadline=$((SECONDS + STOP_EXECUTION_TIMEOUT_SEC + STOP_EXECUTION_GRACE_SEC)) role is_foreground
  shift 3
  run_state_repo_request_stop "$run_dir" "$@"
  execution_log_write "$run_id" INFO "stop requested run_id=$run_id roles=$*"
  for role in "$@"; do
    is_foreground=false
    if [ "$role" = "$foreground" ]; then
      is_foreground=true
    fi
    while [ "$SECONDS" -lt "$deadline" ]; do
      stop_execution_read_status "$run_dir/$role"
      if [ "$SLOT_EXECUTION_STATUS" != RUNNING ] || stop_execution_runner_is_gone "$run_dir" "$run_id" "$role" "$is_foreground"; then
        break
      fi
      pause_seconds 0.5
    done
  done
}

# 停止を求めた slot を片付ける: runner が止めていなければ直接止め、中止か停止未確認を成果物に残す
# 引数: run_dir run_id role is_foreground(true|false) killed(true … 確かめられなくても、運用者が止めたことを確かめてある)
# 戻り値: 0 … 中止した / 1 … 自分で終わっていた / 2 … 止まったことを確かめられない / 3 … 中止の印を書けない
stop_execution_settle() {
  local role_dir="$1/$3"
  stop_execution_read_status "$role_dir"
  case "$SLOT_EXECUTION_STATUS" in
    ABORTED) return 0 ;;
    RUNNING) ;;
    *) return 1 ;;
  esac
  if stop_execution_directly "$1" "$2" "$3" "$4"; then
    execution_log_write "$2" INFO "implementation stopped run_id=$2 role=$3"
  elif [ "$5" = true ]; then
    execution_log_write "$2" WARN "implementation stop is confirmed by operator run_id=$2 role=$3"
  else
    execution_log_write "$2" WARN "implementation stop is not confirmed run_id=$2 role=$3"
    filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_OUTCOME_FILE" "$SLOT_EXECUTION_OUTCOME_STOP_UNCONFIRMED" \
      || execution_log_write "$2" WARN "outcome is not saved run_id=$2 role=$3"
    return 2
  fi
  # 止まるまでの出力を読めるようにする。移せなくても(実行したユーザーが違うなど)、中止は記録する
  run_state_repo_settle_logs "$role_dir" || execution_log_write "$2" WARN "output is not settled run_id=$2 role=$3"
  if ! run_state_repo_publish_time "$role_dir/$FILESYSTEM_ADAPTER_ABORTED_FILE" && ! slot_artifact_repo_is_aborted "$role_dir"; then
    return 3
  fi
}
