#!/usr/bin/env bash
# usecase: LaunchSlotsCommand(facade.sh の本体。本番の slot を起動し、検証の受け持ちを切り離して起動する)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/slot 実行モードを選択して runner を起動する/
#       spec.md「処理フロー」「分岐条件一覧」「状態遷移一覧」/ tier-facade.md「UC ロジック」「出力契約」/
#       _cross-cutting/api/cli-command-contract.yaml commands の facade.sh(config_violation_report / exit_codes / execution_log / notes)、
#       shared_rules(running_lock / stop_processing / unwritable_artifact_root / verification_worker)
# 流れ(本番): feature-flag.env の検査(検証コマンドと同じ関数。本番に必要なものの違反だけで止める)→ run_id(渡された値、または発行)
#   → 成果物ディレクトリの作成と書き込みの確認(書けなければ記録なしで本番だけを動かす)→ ロック → foreground の runner の起動
#   → 検証の受け持ちを切り離して起動(--only が無いときだけ)→ foreground の PID だけを待つ → 中継(usecase/relay_result.sh)。
# 管理 DB への書き込み、background の起動は、検証の受け持ち(usecase/run_verification.sh)だけが行う。
# エラーは usecase で 1 回だけ実行ログに ERROR を出し、stderr の error 行は 1 行だけ出す(CLR-001)。
# 検証エラー(引数・feature-flag.env・RELAY_GATE_NOW)も、stderr と同じ error 行を run_id 未確定(`-`)の ERROR で残す。
# 依存: domain/feature_flag.sh, domain/cli_field.sh, domain/slot_launch_plan.sh, domain/relay_gate_clock.sh, domain/slot_execution.sh,
#       domain/operator_status_line.sh, repository/feature_flag_config.sh, repository/run_state_repo.sh, repository/job_runtime_config.sh,
#       gateway/runner_process_adapter.sh, gateway/execution_log.sh, gateway/filesystem_adapter.sh, gateway/run_lock.sh, gateway/pause.sh,
#       usecase/validate_feature_flag.sh(validate_feature_flag_load_input / validate_feature_flag_collect_key_errors)、
#       usecase/run_verification.sh, usecase/relay_result.sh

LAUNCH_SLOTS_SCRIPT_NAME="facade.sh"
LAUNCH_SLOTS_EXIT_VALIDATION_ERROR=2
LAUNCH_SLOTS_EXIT_EXECUTION_ERROR=6
LAUNCH_SLOTS_FEATURE_FLAG_FILE="feature-flag.env"
# shellcheck disable=SC2034  # ほかの層が読む
LAUNCH_SLOTS_RAPID_CROSSCHECK_FILE="rapid-crosscheck.env"
LAUNCH_SLOTS_JOB_RUNTIME_FILE="job-runtime.env"
# shellcheck disable=SC2034  # usecase/run_verification.sh が使う定数
LAUNCH_SLOTS_EXECUTION_SPEC_FILE="execution-spec.json"

# 実行中の run の文脈(関数の間で受け渡す)
LAUNCH_SLOTS_RUN_ID=""
# shellcheck disable=SC2034  # ほかの層が読む
LAUNCH_SLOTS_CONN_REF=""
LAUNCH_SLOTS_RUN_DIR=""
# 検証側だけの設定の違反(契約 config_violation_report。error 行の本文)。1 つでもあれば検証の受け持ちを動かさない
LAUNCH_SLOTS_VERIFICATION_ERRORS=()
# TERM / INT を受けたか(presentation の trap が true にする)
LAUNCH_SLOTS_STOP_SIGNALED=false

# 値を実行ログ・stderr に出す表記(制御文字を可視表記にする。空なら `-`)。結果は LAUNCH_SLOTS_SHOWN
LAUNCH_SLOTS_SHOWN=""
launch_slots_shown() {
  if [ -n "${1:-}" ]; then
    cli_field_safe_text "$1"
    LAUNCH_SLOTS_SHOWN="$CLI_FIELD_SAFE_TEXT"
  else
    LAUNCH_SLOTS_SHOWN="$FEATURE_FLAG_EMPTY_VALUE"
  fi
}

# 現在時刻のローカルの日時(管理 DB の *_at 列に渡す値)。結果は RELAY_GATE_CLOCK_TEXT
launch_slots_now_datetime() {
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
}

# 実行ログを開く(1 回の起動で 1 回だけ。書き込めないときは stderr に warn を 1 行出して、実行ログを書かずに続ける)
LAUNCH_SLOTS_LOG_OPENED=false
launch_slots_open_log() {
  if [ "$LAUNCH_SLOTS_LOG_OPENED" = true ]; then
    return 0
  fi
  LAUNCH_SLOTS_LOG_OPENED=true
  if ! execution_log_open "$LAUNCH_SLOTS_SCRIPT_NAME" "$RELAY_GATE_LOG_DIR"; then
    launch_slots_shown "$RELAY_GATE_LOG_DIR"
    printf '%s\n' "warn: log dir is not writable path: $LAUNCH_SLOTS_SHOWN" >&2
  fi
}

# stderr に error 行を 1 行出し、同じ内容を実行ログに ERROR で残す
# 引数: message(`error: ` を除いた本文)
launch_slots_fail() {
  printf 'error: %s\n' "$1" >&2
  execution_log_write "${LAUNCH_SLOTS_RUN_ID:-$EXECUTION_LOG_NO_RUN_ID}" ERROR "$1"
}

# 引数の検証エラー(presentation が見つけたもの)を報告する: stderr に error 行(と hint)を出し、error 行を実行ログに
# run_id 未確定(`-`)の ERROR で残す
# 引数: message(`error: ` を除いた本文) [hint(`hint: ` を除いた本文)]
launch_slots_reject_arguments() {
  launch_slots_open_log
  launch_slots_fail "$1"
  if [ -n "${2:-}" ]; then
    printf 'hint: %s\n' "$2" >&2
  fi
}

# 共有の検証関数(検証コマンドと同じ関数。stderr へ直接書く)を呼び、出した行を変えずに stderr へ出してから、
# error 行を実行ログに ERROR で 1 回ずつ残す(検証コマンドは実行ログを持たないため、記録は facade の usecase だけで行う)。
# stderr は一時ファイルに受けて同じシェルの中で呼ぶ(サブシェルにしない。検証関数が載せたグローバル変数を残すため)。
# 一時ファイルを作れないときは、検証関数の出力をそのまま stderr に出し、失敗の終了コードだけを実行ログに残す
# 引数: command [args...]
# 戻り値: command の戻り値
launch_slots_validate_logging_errors() {
  local status=0 capture="" line
  if ! capture="$(mktemp "${TMPDIR:-/tmp}/relay-gate-facade-report.XXXXXX" 2>/dev/null)" || [ -z "$capture" ]; then
    "$@" || status=$?
    if [ "$status" -ne 0 ]; then
      execution_log_write "$EXECUTION_LOG_NO_RUN_ID" ERROR "config validation failed exit_code=$status"
    fi
    return "$status"
  fi
  "$@" 2>"$capture" || status=$?
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "$line" >&2
    case "$line" in
      "error: "*) execution_log_write "$EXECUTION_LOG_NO_RUN_ID" ERROR "${line#error: }" ;;
    esac
  done <"$capture"
  rm -f -- "$capture"
  return "$status"
}

# feature-flag.env を検査して読み込む(契約 config_violation_report: (i)(ii) は検証コマンドと同じく全件。(iii) は未知キーの warn 行を
# すべて出してから、本番に必要なものの違反のうち、検証コマンドの error 行の順で最初の error 行(と続く hint)だけを出す。
# 検証側だけの違反は stderr に出さず、LAUNCH_SLOTS_VERIFICATION_ERRORS に載せる。対応ジョブマップの所在と runner への --help の問い合わせは行わない)
# 引数: path config_dir verbose
# 戻り値: 0 … 本番に必要なものの違反なし(BLUE_MODE などのグローバル変数と FEATURE_FLAG_BLUE_JOB_MAP / FEATURE_FLAG_GREEN_JOB_MAP に解決済みの値)/
#         2 … 違反あり / 6 … 補助コマンドの失敗
launch_slots_load_feature_flag() {
  local path="$1" config_dir="$2" verbose="$3" shown_path status=0 collect_status=0 index
  local -a shown_keys=()
  cli_field_safe_text "$path"
  shown_path="$CLI_FIELD_SAFE_TEXT"
  validate_feature_flag_load_input "$path" "$shown_path" || return $?

  local saved_sink="$FEATURE_FLAG_REPORT_SINK"
  validate_feature_flag_collect_key_errors "$config_dir" shown_keys || collect_status=$?
  FEATURE_FLAG_REPORT_SINK="$saved_sink"
  if [ "$collect_status" -eq "$FEATURE_FLAG_EXIT_EXECUTION_ERROR" ]; then
    feature_flag_reset_report_lines
    validate_feature_flag_report_escape_failure "$shown_path"
    return "$LAUNCH_SLOTS_EXIT_EXECUTION_ERROR"
  fi
  LAUNCH_SLOTS_VERIFICATION_ERRORS=()
  feature_flag_report_unknown_keys shown_keys >&2
  if [ "$collect_status" -ne 0 ]; then
    if feature_flag_find_production_violation; then
      feature_flag_flush_first_violation "$FEATURE_FLAG_PRODUCTION_VIOLATION_INDEX" >&2
      status="$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
    else
      for index in "${!FEATURE_FLAG_REPORT_LINES[@]}"; do
        case "${FEATURE_FLAG_REPORT_LINES[index]}" in
          "error: "*) LAUNCH_SLOTS_VERIFICATION_ERRORS+=("${FEATURE_FLAG_REPORT_LINES[index]#error: }") ;;
        esac
      done
    fi
  fi
  feature_flag_reset_report_lines
  # --verbose の info は stderr に出さず実行ログにだけ出す(中継経路を汚さない。契約 common_options の --verbose)
  if [ "$verbose" = true ]; then
    for index in ${shown_keys[@]+"${!shown_keys[@]}"}; do
      execution_log_write "$EXECUTION_LOG_NO_RUN_ID" INFO "key loaded key=${shown_keys[index]} path: $shown_path"
    done
  fi
  return "$status"
}

# 計算ルール「run_id 発行」: 起動日時(ローカル)+ job_id + 8 桁 hex 乱数(4 バイトの乱数。/dev/urandom から読む)
# 引数: job_id
# 戻り値: 0 … LAUNCH_SLOTS_RUN_ID に run_id / 1 … 乱数を読めなかった
launch_slots_issue_run_id() {
  local raw hex
  raw="$(LC_ALL=C od -An -N4 -tx1 /dev/urandom 2>/dev/null)" || return 1
  hex="${raw//[$' \t\n']/}"
  if ! slot_launch_hex8_is_valid "$hex"; then
    return 1
  fi
  relay_gate_clock_now
  relay_gate_clock_format_run_id_time "$RELAY_GATE_CLOCK_EPOCH"
  slot_launch_run_id "$RELAY_GATE_CLOCK_TEXT" "$1" "$hex"
  LAUNCH_SLOTS_RUN_ID="$SLOT_LAUNCH_RUN_ID"
}

# `INFO feature flag loaded ...` 行(off の slot の <slot>_impl は `-`。operation_mode は検証コマンドと同じ導出関数)
launch_slots_log_feature_flag_loaded() {
  local blue_impl="" green_impl="" message
  if feature_flag_mode_is_active "$BLUE_MODE"; then
    # shellcheck disable=SC2153  # feature-flag.env のキー(repository/feature_flag_config.sh が載せる)
    blue_impl="$BLUE_IMPL"
  fi
  if feature_flag_mode_is_active "$GREEN_MODE"; then
    # shellcheck disable=SC2153  # feature-flag.env のキー(repository/feature_flag_config.sh が載せる)
    green_impl="$GREEN_IMPL"
  fi
  feature_flag_resolve_operation_mode "$BLUE_MODE" "$GREEN_MODE" "$RAPID_CROSSCHECK_MODE"
  message="feature flag loaded blue_mode=$BLUE_MODE green_mode=$GREEN_MODE rapid_crosscheck_mode=$RAPID_CROSSCHECK_MODE"
  launch_slots_shown "$blue_impl"
  message+=" blue_impl=$LAUNCH_SLOTS_SHOWN"
  launch_slots_shown "$green_impl"
  message+=" green_impl=$LAUNCH_SLOTS_SHOWN operation_mode=$FEATURE_FLAG_OPERATION_MODE"
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" INFO "$message"
}

# runner へ渡す環境変数を組み立てる(契約 commands の facade.sh の notes)。
# 常に RELAY_GATE_CONFIG_DIR / RELAY_GATE_ARTIFACT_ROOT / RELAY_GATE_LOG_DIR / RAPID_CROSSCHECK_MODE と、記録だけに使う実際のモード
# RELAY_GATE_RECORD_CROSSCHECK_MODE、自 slot の <ROLE>_IMPL と <ROLE>_JOB_MAP_CSV(job_map_location で決めた場所。相手 slot の分は渡さない)。
# foreground の runner の RAPID_CROSSCHECK_MODE は常に off(管理 DB への書き込みと完了通知は検証の受け持ちが行う)。
# background の runner には実際のモードと、off 以外なら RAPID_CROSSCHECK_RUNNER(解決後のパス)を渡す。
# RELAY_GATE_HOME と RAPID_DB_CONN_REF は渡さない。feature-flag.env のキーのうち runner IF に無いものと、facade だけが読む環境変数も、
# 親の環境にあっても渡さない。RELAY_GATE_NOW とほかの環境変数(PATH など)は親の環境のまま
# 引数: slot mode crosscheck_mode(この runner に渡す RAPID_CROSSCHECK_MODE)
launch_slots_build_runner_env() {
  local slot="$1" mode="$2" crosscheck_mode="$3" record_mode="${RAPID_CROSSCHECK_MODE:-}"
  # shellcheck disable=SC2034  # gateway/runner_process_adapter.sh が読む
  RUNNER_PROCESS_UNSET=(RELAY_GATE_HOME RAPID_DB_CONN_REF BLUE_MODE GREEN_MODE BLUE_RUNNER GREEN_RUNNER RAPID_CROSSCHECK_WORKER
    BLUE_IMPL GREEN_IMPL BLUE_JOB_MAP_CSV GREEN_JOB_MAP_CSV RAPID_CROSSCHECK_RUNNER
    RELAY_GATE_LAUNCHER RELAY_GATE_VERIFICATION RELAY_GATE_RECORD RELAY_GATE_RUNNING_LOCK_FD)
  # 値が列挙外の設定では off と記録する(契約 artifact_layout.execution_spec_rules)
  if ! feature_flag_is_valid_mode "$record_mode"; then
    record_mode="$FEATURE_FLAG_MODE_OFF"
  fi
  RUNNER_PROCESS_ENV=(
    "RELAY_GATE_CONFIG_DIR=$RELAY_GATE_CONFIG_DIR"
    "RELAY_GATE_ARTIFACT_ROOT=$RELAY_GATE_ARTIFACT_ROOT"
    "RELAY_GATE_LOG_DIR=$RELAY_GATE_LOG_DIR"
    "RAPID_CROSSCHECK_MODE=$crosscheck_mode"
    "RELAY_GATE_RECORD_CROSSCHECK_MODE=$record_mode"
  )
  if [ "$mode" = "$FEATURE_FLAG_MODE_BACKGROUND" ] && feature_flag_mode_is_active "$crosscheck_mode"; then
    RUNNER_PROCESS_ENV+=("RAPID_CROSSCHECK_RUNNER=$RAPID_CROSSCHECK_RUNNER")
  fi
  if [ "$slot" = blue ]; then
    RUNNER_PROCESS_ENV+=("BLUE_IMPL=$BLUE_IMPL" "BLUE_JOB_MAP_CSV=$FEATURE_FLAG_BLUE_JOB_MAP")
  else
    RUNNER_PROCESS_ENV+=("GREEN_IMPL=$GREEN_IMPL" "GREEN_JOB_MAP_CSV=$FEATURE_FLAG_GREEN_JOB_MAP")
  fi
}

# slot の runner を起動する(環境変数は launch_slots_build_runner_env で組み立て済み)
# 引数: slot mode job_id [PARAM...]
# 戻り値: 0 … 起動した(LAUNCH_SLOTS_SLOT_PID に PID)/ 1 … 起動できない(実行ログに ERROR を残し済み。
#         LAUNCH_SLOTS_START_ERROR に stderr へ出すときの本文)
LAUNCH_SLOTS_SLOT_PID=""
LAUNCH_SLOTS_START_ERROR=""
launch_slots_start_runner() {
  local slot="$1" mode="$2" job_id="$3" runner
  shift 3
  LAUNCH_SLOTS_SLOT_PID=""
  LAUNCH_SLOTS_START_ERROR=""
  if [ "$slot" = blue ]; then
    runner="$BLUE_RUNNER"
  else
    runner="$GREEN_RUNNER"
  fi
  if ! runner_process_adapter_launch "$runner" "$LAUNCH_SLOTS_RUN_ID" "$job_id" "$slot" "$mode" "$@"; then
    launch_slots_shown "$runner"
    LAUNCH_SLOTS_START_ERROR="runner failed to start run_id=$LAUNCH_SLOTS_RUN_ID role=$slot runner=$LAUNCH_SLOTS_SHOWN"
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" ERROR "$LAUNCH_SLOTS_START_ERROR"
    return 1
  fi
  LAUNCH_SLOTS_SLOT_PID="$RUNNER_PROCESS_PID"
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" INFO "slot started slot=$slot mode=$mode pid=$LAUNCH_SLOTS_SLOT_PID"
}

# run ディレクトリと foreground の role のディレクトリを作り、書けるかを確かめる(契約 shared_rules.unwritable_artifact_root.at_start)
# 引数: foreground_slot
# 戻り値: 0 … 書ける / 1 … 書けない(記録なしで本番だけを動かす)
launch_slots_prepare_run_dir() {
  local role_dir="$LAUNCH_SLOTS_RUN_DIR/$1"
  mkdir -p -- "$role_dir" 2>/dev/null && filesystem_adapter_dir_is_writable "$LAUNCH_SLOTS_RUN_DIR" \
    && filesystem_adapter_dir_is_writable "$role_dir"
}

# background の role のディレクトリを用意し、検証を動かさない理由があれば残す
# 引数: only(空 | foreground)
# 戻り値: 0 … 検証の受け持ちを起動してよい / 1 … 起動しない
launch_slots_prepare_verification() {
  local only="$1" slot message
  local -a slots=(${SLOT_LAUNCH_PLAN_BACKGROUND[@]+"${SLOT_LAUNCH_PLAN_BACKGROUND[@]}"})
  if [ "$only" = "$FEATURE_FLAG_MODE_FOREGROUND" ]; then
    # 検証は、起動スクリプトが別に起動する(separate)か、起動しない(single-container、または印なし)
    if [ -z "${RELAY_GATE_VERIFICATION:-}" ]; then
      return 1
    fi
    for slot in ${slots[@]+"${slots[@]}"}; do
      mkdir -p -- "$LAUNCH_SLOTS_RUN_DIR/$slot" 2>/dev/null || true
      if [ "$RELAY_GATE_VERIFICATION" = single-container ]; then
        run_state_repo_mark_skipped "$LAUNCH_SLOTS_RUN_DIR/$slot" single-container || true
      fi
    done
    return 1
  fi
  for slot in ${slots[@]+"${slots[@]}"}; do
    mkdir -p -- "$LAUNCH_SLOTS_RUN_DIR/$slot" 2>/dev/null || true
  done
  if [ "${#LAUNCH_SLOTS_VERIFICATION_ERRORS[@]}" -gt 0 ]; then
    for message in "${LAUNCH_SLOTS_VERIFICATION_ERRORS[@]}"; do
      execution_log_write "$LAUNCH_SLOTS_RUN_ID" ERROR "$message"
    done
    launch_slots_skip_verification_for_config "$RELAY_GATE_CONFIG_DIR/$LAUNCH_SLOTS_FEATURE_FLAG_FILE"
    return 1
  fi
  # 起動する background も、管理 DB への登録も無ければ、受け持ちの仕事は無い
  [ "${#slots[@]}" -gt 0 ] || feature_flag_mode_is_active "$RAPID_CROSSCHECK_MODE"
}

# 検証側の設定の不備で検証を行わないことを残す(実行ログの WARN と、background の role の skipped.txt)
# 引数: path(不備のあった設定ファイル)
launch_slots_skip_verification_for_config() {
  local slot
  launch_slots_shown "$1"
  execution_log_write "${LAUNCH_SLOTS_RUN_ID:-$EXECUTION_LOG_NO_RUN_ID}" WARN "verification skipped reason=config path: $LAUNCH_SLOTS_SHOWN"
  for slot in ${SLOT_LAUNCH_PLAN_BACKGROUND[@]+"${SLOT_LAUNCH_PLAN_BACKGROUND[@]}"}; do
    if [ -d "$LAUNCH_SLOTS_RUN_DIR/$slot" ]; then
      run_state_repo_mark_skipped "$LAUNCH_SLOTS_RUN_DIR/$slot" config || true
    fi
  done
}

# 検証の受け持ち(--only background の facade)を、別のセッションに切り離して起動する。起動に失敗しても本番の結果を変えない。
# 渡さないファイル記述子(ロック)は閉じる。標準出力・標準エラーも渡さない(呼び出し元が facade の後に出力の終わりを待たされないため)
# 引数: verbose job_id [PARAM...]
launch_slots_detach_verification() {
  local verbose="$1" fd
  local -a options=(--run-id "$LAUNCH_SLOTS_RUN_ID" --only "$FEATURE_FLAG_MODE_BACKGROUND")
  shift
  if [ "$verbose" = true ]; then
    options+=(--verbose)
  fi
  set -m
  (
    for fd in ${RUNNER_PROCESS_CLOSE_FDS[@]+"${RUNNER_PROCESS_CLOSE_FDS[@]}"}; do
      exec {fd}>&-
    done
    unset RELAY_GATE_LAUNCHER RELAY_GATE_VERIFICATION
    exec setsid "$BASH" "$LAUNCH_SLOTS_SELF" "${options[@]}" "$@"
  ) </dev/null >/dev/null 2>&1 &
  disown "$!" 2>/dev/null || true
  set +m
}

# 停止の要求(TERM / INT)を foreground と background に伝え、foreground の runner が終わるのを待つ(契約 shared_rules.stop_processing)。
# 上限(STOP_TIMEOUT_SEC + 30 秒)を過ぎたら runner のプロセスグループを止め、停止未確認とする
# 引数: pid records(true|false) foreground_slot
launch_slots_stop_foreground() {
  local pid="$1" records="$2" slot="$3" deadline=$((SECONDS + JOB_RUNTIME_STOP_TIMEOUT_SEC + 30))
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" WARN "stop requested run_id=$LAUNCH_SLOTS_RUN_ID"
  if [ "$records" = true ]; then
    run_state_repo_request_stop "$LAUNCH_SLOTS_RUN_DIR" "$slot" ${SLOT_LAUNCH_PLAN_BACKGROUND[@]+"${SLOT_LAUNCH_PLAN_BACKGROUND[@]}"}
  else
    # 記録なしの実行では、停止の要求のファイルが無いため、シグナルを runner へ渡す
    kill -TERM "$pid" 2>/dev/null || true
  fi
  while runner_process_adapter_is_alive "$pid"; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      runner_process_adapter_signal_group KILL "$pid"
      LAUNCH_SLOTS_RUNNER_KILLED=true
      if [ "$records" = true ]; then
        run_state_repo_publish_outcome "$LAUNCH_SLOTS_RUN_DIR/$slot" "$SLOT_EXECUTION_OUTCOME_STOP_UNCONFIRMED" || true
      fi
      break
    fi
    pause_seconds 0.2
  done
}

# job-runtime.env を読み、不正な値の警告を実行ログに残す
launch_slots_load_runtime_config() {
  local warning
  job_runtime_config_load "$RELAY_GATE_CONFIG_DIR/$LAUNCH_SLOTS_JOB_RUNTIME_FILE"
  for warning in ${JOB_RUNTIME_CONFIG_WARNINGS[@]+"${JOB_RUNTIME_CONFIG_WARNINGS[@]}"}; do
    execution_log_write "${LAUNCH_SLOTS_RUN_ID:-$EXECUTION_LOG_NO_RUN_ID}" WARN "$warning"
  done
}

# runner を起動する前に停止を求められていたら、起動せずに中断として終える
# 戻り値: 0 … 求められていない / 6
launch_slots_check_stop_before_start() {
  if [ "$LAUNCH_SLOTS_STOP_SIGNALED" != true ]; then
    return 0
  fi
  execution_log_write "${LAUNCH_SLOTS_RUN_ID:-$EXECUTION_LOG_NO_RUN_ID}" WARN "stop requested before start"
  relay_result_print_status "$OPERATOR_STATUS_ABORTED" "$LAUNCH_SLOTS_RUN_ID"
  return "$LAUNCH_SLOTS_EXIT_EXECUTION_ERROR"
}

# LaunchSlotsCommand
# 引数: verbose(true|false) run_id(空なら発行する) only(空 | foreground | background) job_id [PARAM...]
# 戻り値: foreground の exitcode.txt の値 / 2(入力・設定の検証エラー。runner を起動しない)/ 6(実行エラー・中断・結果不明・停止未確認)/
#         --only background では 0(受け持ちが終わった)/ 2 / 6
launch_slots() {
  local verbose="$1" given_run_id="$2" only="$3" job_id="$4" slot records=true foreground_pid running_lock_fd=""
  shift 4
  local config_dir="$RELAY_GATE_CONFIG_DIR"
  LAUNCH_SLOTS_RUN_ID=""
  LAUNCH_SLOTS_RUN_DIR=""
  LAUNCH_SLOTS_RUNNER_KILLED=false
  RUNNER_PROCESS_CLOSE_FDS=()

  launch_slots_open_log
  if [ "$only" = "$FEATURE_FLAG_MODE_BACKGROUND" ]; then
    LAUNCH_SLOTS_RUN_ID="$given_run_id"
    LAUNCH_SLOTS_RUN_DIR="$(slot_launch_artifact_dir "$RELAY_GATE_ARTIFACT_ROOT" "$LAUNCH_SLOTS_RUN_ID")"
    # 本番が何も起動せずに終わり、起動スクリプトが run ディレクトリを消した後か、置き場に書けないとき
    if [ "${RELAY_GATE_LAUNCHER:-}" = 1 ] && [ ! -d "$LAUNCH_SLOTS_RUN_DIR" ]; then
      return 0
    fi
  fi

  # バリデーション(runner を 1 つも起動する前にすべて実施。検証 NG なら run_id を発行せず成果物ディレクトリも作らない)。
  # 検証エラーは stderr に加えて実行ログに run_id 未確定(`-`)の ERROR で 1 回だけ残す(エラーハンドリング CLR-001)
  launch_slots_validate_logging_errors launch_slots_load_feature_flag "$config_dir/$LAUNCH_SLOTS_FEATURE_FLAG_FILE" "$config_dir" "$verbose" || return $?
  plan_slot_launch "$BLUE_MODE" "$GREEN_MODE"
  if ! relay_gate_clock_injection_is_valid; then
    launch_slots_shown "$RELAY_GATE_NOW"
    launch_slots_fail "invalid value env=$RELAY_GATE_CLOCK_ENV value=$LAUNCH_SLOTS_SHOWN"
    return "$LAUNCH_SLOTS_EXIT_VALIDATION_ERROR"
  fi
  launch_slots_load_runtime_config
  if [ "$only" = "$FEATURE_FLAG_MODE_BACKGROUND" ]; then
    run_verification "$job_id" "$@"
    return
  fi

  # 1. run_id(渡された値、または発行)と、run ディレクトリ・role のディレクトリの作成
  if [ -n "$given_run_id" ]; then
    LAUNCH_SLOTS_RUN_ID="$given_run_id"
  elif ! launch_slots_issue_run_id "$job_id"; then
    launch_slots_fail "run_id issue failed job_id=$job_id"
    return "$LAUNCH_SLOTS_EXIT_EXECUTION_ERROR"
  fi
  if [ -n "${RELAY_GATE_NOW:-}" ]; then
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" WARN "test clock injected now=$RELAY_GATE_NOW"
  fi
  launch_slots_log_feature_flag_loaded
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" INFO "run started run_id=$LAUNCH_SLOTS_RUN_ID job_id=$job_id"
  launch_slots_check_stop_before_start || return $?
  LAUNCH_SLOTS_RUN_DIR="$(slot_launch_artifact_dir "$RELAY_GATE_ARTIFACT_ROOT" "$LAUNCH_SLOTS_RUN_ID")"
  slot="$SLOT_LAUNCH_PLAN_FOREGROUND"
  launch_slots_build_runner_env "$slot" "$FEATURE_FLAG_MODE_FOREGROUND" "$FEATURE_FLAG_MODE_OFF"
  if launch_slots_prepare_run_dir "$slot"; then
    # running.lock は foreground の runner(と実装を包むシェル)に引き継ぐ。1 行目に foreground の role を書く。
    # receiver.lock は受け取り手だけが持ち、子に渡さない(起動スクリプトがあれば、そちらが持つ)
    if run_lock_acquire "$LAUNCH_SLOTS_RUN_DIR/$RUN_STATE_RUNNING_LOCK_FILE" "$slot"; then
      running_lock_fd="$RUN_LOCK_FD"
      RUNNER_PROCESS_ENV+=("RELAY_GATE_RUNNING_LOCK_FD=$running_lock_fd")
    else
      execution_log_write "$LAUNCH_SLOTS_RUN_ID" WARN "running lock is not available run_id=$LAUNCH_SLOTS_RUN_ID"
    fi
    if [ "${RELAY_GATE_LAUNCHER:-}" != 1 ]; then
      if run_lock_acquire "$LAUNCH_SLOTS_RUN_DIR/$RUN_STATE_RECEIVER_LOCK_FILE"; then
        RUNNER_PROCESS_CLOSE_FDS=("$RUN_LOCK_FD")
      else
        execution_log_write "$LAUNCH_SLOTS_RUN_ID" WARN "receiver lock is not available run_id=$LAUNCH_SLOTS_RUN_ID"
      fi
    fi
  else
    # 成果物の置き場に書けなくても本番は止めない(記録はあきらめる。検証も行わない)
    records=false
    launch_slots_shown "$RELAY_GATE_ARTIFACT_ROOT"
    printf '%s\n' "warn: artifact root is not writable; foreground runs without records path: $LAUNCH_SLOTS_SHOWN" >&2
    execution_log_write "$LAUNCH_SLOTS_RUN_ID" WARN "artifact root is not writable; foreground runs without records path: $LAUNCH_SLOTS_SHOWN"
    RUNNER_PROCESS_ENV+=("RELAY_GATE_RECORD=off")
    # shellcheck disable=SC2034  # gateway/runner_process_adapter.sh が読む
    RUNNER_PROCESS_PASS_OUTPUT=true
  fi

  # 2. foreground の slot を最初に起動する(検証側の都合を待たない)
  if ! launch_slots_start_runner "$slot" "$FEATURE_FLAG_MODE_FOREGROUND" "$job_id" "$@"; then
    printf '%s\n' "error: $LAUNCH_SLOTS_START_ERROR" >&2
    return "$LAUNCH_SLOTS_EXIT_EXECUTION_ERROR"
  fi
  foreground_pid="$LAUNCH_SLOTS_SLOT_PID"
  if [ -n "$running_lock_fd" ]; then
    exec {running_lock_fd}>&-
  fi

  # 3. 検証の受け持ちを切り離して起動する(--only foreground では、起動スクリプトが別に起動する)
  if [ "$records" = true ] && launch_slots_prepare_verification "$only"; then
    launch_slots_detach_verification "$verbose" "$job_id" "$@"
  fi

  # 4. foreground の PID だけを待つ(検証の受け持ちは待たない)
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" INFO "waiting foreground slot=$slot pid=$foreground_pid"
  while :; do
    if [ "$LAUNCH_SLOTS_STOP_SIGNALED" = true ]; then
      launch_slots_stop_foreground "$foreground_pid" "$records" "$slot"
    fi
    if runner_process_adapter_wait "$foreground_pid"; then
      break
    fi
  done
  execution_log_write "$LAUNCH_SLOTS_RUN_ID" INFO "foreground finished slot=$slot exit_code=$RUNNER_PROCESS_EXIT_CODE"
  if [ "$records" = false ]; then
    # 記録なしの実行では中継しない(出力は runner がそのまま流した)
    if [ "$LAUNCH_SLOTS_RUNNER_KILLED" = true ]; then
      relay_result_print_status "$OPERATOR_STATUS_STOP_UNCONFIRMED" "$LAUNCH_SLOTS_RUN_ID"
      return "$LAUNCH_SLOTS_EXIT_EXECUTION_ERROR"
    fi
    return "$RUNNER_PROCESS_EXIT_CODE"
  fi

  # 5. 結果を中継する(UC「foreground slot の結果をジョブスケジューラへ中継する」)
  relay_foreground_result "$slot" "$RUNNER_PROCESS_EXIT_CODE"
}
