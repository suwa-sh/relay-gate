# shellcheck shell=bash
# usecase: 復元起動(--execution-spec)の実行先の復元(条件「リランの実行設定復元」)。共通ライブラリ lib/runner-result.sh の一部で、
# usecase/runner_result.sh が読み込む(単独では source しない)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/
#       spec.md「処理フロー」(--execution-spec 指定あり)「分岐条件一覧」(リランの実行設定復元 / 引数連結規則)/
#       tier-facade.md「UC ロジック」(バリデーション / 冪等性)/
#       _cross-cutting/api/cli-command-contract.yaml commands「$BLUE_RUNNER / $GREEN_RUNNER」(options / exit_codes の 2 / idempotency)
# ジョブマップを読まず、execution-spec.json の slots.<role> の実行先・固定引数と run 単位の params から、解決の結果と同じ変数
# (EXECUTION_TARGET_* / ARGUMENT_LIST)を組み立てる。execution-spec.json は読むだけで書かない。
# 依存: usecase/runner_resolve.sh, domain/execution_spec.sh, domain/execution_spec_reader.sh, repository/runner_result_repo.sh

# 復元しなかったときに runner が終える値(exitcode.txt と同じ値。二重起動なら既存の exitcode.txt の値)。復元したときは空
RUNNER_RESTORE_EXIT_CODE=""
# 復元した文書の parent_run_id(null・キーなしは空文字)と自 slot の節の mode(どちらもリラン由来 run の終端の判定に使う)
RUNNER_RESTORE_PARENT_RUN_ID=""
RUNNER_RESTORE_SLOT_MODE=""

# 復元できなかったことを報告する(実行ログに ERROR を 1 回、Runner Result を揃える)
# 引数: run_id role exit_code stderr_line
# 戻り値: 非 0
runner_restore_fail() {
  local status=0
  runner_resolve_fail "$@" || status=$?
  RUNNER_RESTORE_EXIT_CODE="$RUNNER_RESOLVE_EXIT_CODE"
  return "$((status == 0 ? RUNNER_RESOLVE_STATUS_NOT_RESOLVED : status))"
}

# 復元起動の二重起動(started-at.txt が既にある)を報告する: 実行ログに ERROR、stdout.log(空)/ stderr.log / exitcode.txt=2 を揃える。
# started-at.txt は先に起動した runner のものなので書き換えない
# 引数: run_id role role_dir
# 戻り値: 非 0
runner_restore_reject_started() {
  local role="$2" role_dir="$3" message shown_dir
  message="restored run already started run_id=$RUNNER_RESOLVE_LOG_RUN_ID role=$role"
  execution_log_write "$RUNNER_RESOLVE_LOG_RUN_ID" ERROR "$message"
  if ! runner_result_repo_publish_rejection "$role_dir" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" "$RUNNER_RESOLVE_ERROR_PREFIX$message"; then
    cli_field_safe_text "$role_dir"
    shown_dir="$CLI_FIELD_SAFE_TEXT"
    execution_log_write "$RUNNER_RESOLVE_LOG_RUN_ID" ERROR "runner result write failed run_id=$RUNNER_RESOLVE_LOG_RUN_ID role=$role path: $shown_dir"
    RUNNER_RESTORE_EXIT_CODE="$RUNNER_RESOLVE_EXIT_EXECUTION_ERROR"
    return "$RUNNER_RESOLVE_EXIT_EXECUTION_ERROR"
  fi
  RUNNER_RESTORE_EXIT_CODE="$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR"
  return "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR"
}

# 復元起動の入口。検査の順: RELAY_GATE_NOW の形式 → 二重起動(exitcode.txt あり = 既存の値 / aborted.txt だけ = 6)→
# started-at.txt あり(復元起動の二重起動 = 2)→ execution-spec.json の存在・読み取り・JSON → 値の検証(domain の execution_spec_restore)
# 引数: script(実行ログの {script}) run_id job_id role(blue | green) spec_path
# 戻り値: 0 … 復元した(EXECUTION_TARGET_* / ARGUMENT_LIST / RUNNER_RESTORE_PARENT_RUN_ID / RUNNER_RESTORE_SLOT_MODE)/
#         非 0 … 復元していない(runner は実装を実行せず RUNNER_RESTORE_EXIT_CODE で終える)
# shellcheck disable=SC2034  # 結果のグローバル(EXECUTION_TARGET_* / ARGUMENT_LIST / RUNNER_RESTORE_*。実行の段と呼び出し元が読む)
restore_execution_target() {
  local script="$1" run_id="$2" job_id="$3" role="$4" spec_path="$5" shown_path role_dir invalid
  RUNNER_RESTORE_EXIT_CODE=""
  RUNNER_RESTORE_PARENT_RUN_ID=""
  RUNNER_RESTORE_SLOT_MODE=""
  execution_target_reset
  runner_resolve_open_log "$script" "$run_id"

  if ! relay_gate_clock_injection_is_valid; then
    cli_field_safe_text "$RELAY_GATE_NOW"
    runner_restore_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" \
      "error: invalid value env=$RELAY_GATE_CLOCK_ENV value=$CLI_FIELD_SAFE_TEXT"
    return
  fi
  runner_resolve_log_injected_clock

  if ! runner_resolve_guard_existing_result "$run_id" "$role"; then
    RUNNER_RESTORE_EXIT_CODE="$RUNNER_RESOLVE_EXIT_CODE"
    return "$RUNNER_RESOLVE_STATUS_NOT_RESOLVED"
  fi
  role_dir="$RUNNER_RESOLVE_ROLE_DIR"
  if runner_result_repo_is_started "$role_dir"; then
    runner_restore_reject_started "$run_id" "$role" "$role_dir"
    return
  fi

  cli_field_safe_text "$spec_path"
  shown_path="$CLI_FIELD_SAFE_TEXT"
  invalid="error: execution-spec invalid path=$shown_path role=$role"
  if [ ! -e "$spec_path" ] && [ ! -L "$spec_path" ]; then
    runner_restore_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" "error: execution-spec not found path=$shown_path role=$role"
    return
  fi
  if ! filesystem_adapter_read_text "$spec_path"; then
    runner_restore_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" "$invalid reason=unreadable"
    return
  fi
  if ! execution_spec_read "$FILESYSTEM_ADAPTER_TEXT"; then
    runner_restore_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" "$invalid reason=not_json"
    return
  fi
  if ! execution_spec_restore "$run_id" "$job_id" "$role"; then
    runner_restore_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" "$invalid $EXECUTION_SPEC_RESTORE_VIOLATION"
    return
  fi

  EXECUTION_TARGET_HOST="$EXECUTION_SPEC_RESTORE_HOST"
  EXECUTION_TARGET_USER="$EXECUTION_SPEC_RESTORE_USER"
  EXECUTION_TARGET_SCRIPT="$EXECUTION_SPEC_RESTORE_SCRIPT"
  EXECUTION_TARGET_WORK_DIR="$EXECUTION_SPEC_RESTORE_WORK_DIR"
  EXECUTION_TARGET_FIXED_PARAMS=(${EXECUTION_SPEC_RESTORE_FIXED_PARAMS[@]+"${EXECUTION_SPEC_RESTORE_FIXED_PARAMS[@]}"})
  if job_map_row_is_local "$EXECUTION_TARGET_HOST" "$EXECUTION_TARGET_USER"; then
    EXECUTION_TARGET_EXEC="$JOB_MAP_EXEC_LOCAL"
  else
    EXECUTION_TARGET_EXEC="$JOB_MAP_EXEC_SSH"
  fi
  # 引数連結規則: slots.<role>.fixed_params の後ろに run 単位の params を順序どおり足す
  ARGUMENT_LIST=(${EXECUTION_SPEC_RESTORE_FIXED_PARAMS[@]+"${EXECUTION_SPEC_RESTORE_FIXED_PARAMS[@]}"}
    ${EXECUTION_SPEC_RESTORE_PARAMS[@]+"${EXECUTION_SPEC_RESTORE_PARAMS[@]}"})
  RUNNER_RESTORE_PARENT_RUN_ID="$EXECUTION_SPEC_RESTORE_PARENT_RUN_ID"
  RUNNER_RESTORE_SLOT_MODE="$EXECUTION_SPEC_RESTORE_MODE"
  return 0
}
