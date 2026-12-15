# shellcheck shell=bash source-path=SCRIPTDIR
# usecase: 共通ライブラリ lib/runner-result.sh の本体(ExecuteImplementationCommand。Runner Result Contract「Runner Result 公開」)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/
#       spec.md「処理フロー」「分岐条件一覧」「計算ルール一覧」「状態遷移一覧」/ tier-facade.md「コマンド契約」(環境変数 / 読み込む設定)
#       「出力契約」「UC ロジック」(バリデーション / エラーハンドリング / クラッシュ耐性 / 実行ログ)「データモデル変更」/
#       _cross-cutting/api/cli-command-contract.yaml commands「$BLUE_RUNNER / $GREEN_RUNNER」(exit_codes / idempotency / environment /
#       execution_log / notes)、artifact_layout、conventions.datetime_generation
# 流れ: 設定の検査(RAPID_CROSSCHECK_MODE、off 以外なら RAPID_CROSSCHECK_RUNNER と rapid-crosscheck.env の RAPID_DB_CONN_REF)→
#   started-at.txt → 実装の実行(SSH またはローカル。stdout / stderr は一時ファイルへ)→ 3 ファイルの公開(exitcode.txt が最後)→
#   状態導出 → (off 以外)slot_executions の終端の更新 → (off 以外かつリラン由来 run の background slot)parallel_runs を COMPLETED。
# 完了通知の送信は UC「速報クロスチェック runner へ完了通知を送信する」(lib/runner-notify.sh)が行う。ここでは送らない。
#
# 関数(呼び方は契約にまだ定めが無い。standard_runner.custom_runner の「まだ定めていない」。標準の slot runner が使う形):
#   execute_implementation <script> <run_id> <role> <mode> [parent_run_id]
#     mode は自 slot の実行モード(通常起動は --mode。復元起動は execution-spec.json の slots.<role>.mode = RUNNER_RESTORE_SLOT_MODE)、
#     parent_run_id は復元起動で読んだ値(RUNNER_RESTORE_PARENT_RUN_ID。通常起動は渡さない)
#     前提: 同じシェルで実行先が決まっていること(通常起動は resolve_execution_target → runner_resolve_guard_existing_result →
#           finalize_execution_spec、復元起動は restore_execution_target。EXECUTION_TARGET_* と ARGUMENT_LIST を読む)
#     戻り値 0 … 実装を実行し 3 ファイルを公開した / 非 0 … 実装を実行していない、または 3 ファイルを揃えられなかった。
#     どちらの場合も runner は RUNNER_RESULT_EXIT_CODE の値で終える(公開したときは exitcode.txt と同じ値)
#   restore_execution_target <script> <run_id> <job_id> <role> <spec_path>(usecase/runner_restore.sh)
# source した側のシェルの設定(set / trap)を変えず、何も出力しない。プロセスの stdout / stderr には何も出さない(runner IF)。

RUNNER_RESULT_SRC_DIR="${BASH_SOURCE[0]%/*}/.."
# 解決の共通ライブラリ(実行ログ・Runner Result の揃え方を共有する)。既に読まれていれば読み直さない(解決の結果を消さないため)
if ! declare -F resolve_execution_target >/dev/null; then
  # shellcheck source=runner_resolve.sh
  source "$RUNNER_RESULT_SRC_DIR/usecase/runner_resolve.sh"
fi
if ! declare -F execution_spec_scan >/dev/null; then
  # shellcheck source=../domain/execution_spec.sh
  source "$RUNNER_RESULT_SRC_DIR/domain/execution_spec.sh"
fi
# shellcheck source=../domain/execution_spec_reader.sh
source "$RUNNER_RESULT_SRC_DIR/domain/execution_spec_reader.sh"
# shellcheck source=../domain/slot_execution.sh
source "$RUNNER_RESULT_SRC_DIR/domain/slot_execution.sh"
# shellcheck source=../gateway/ssh_adapter.sh
source "$RUNNER_RESULT_SRC_DIR/gateway/ssh_adapter.sh"
# shellcheck source=../gateway/rdb_client.sh
source "$RUNNER_RESULT_SRC_DIR/gateway/rdb_client.sh"
# shellcheck source=../repository/runner_result_repo.sh
source "$RUNNER_RESULT_SRC_DIR/repository/runner_result_repo.sh"
# shellcheck source=../repository/slot_execution_repo.sh
source "$RUNNER_RESULT_SRC_DIR/repository/slot_execution_repo.sh"
# shellcheck source=../repository/parallel_run_repo.sh
source "$RUNNER_RESULT_SRC_DIR/repository/parallel_run_repo.sh"
# shellcheck source=../repository/rapid_crosscheck_env.sh
source "$RUNNER_RESULT_SRC_DIR/repository/rapid_crosscheck_env.sh"
# rapid-crosscheck.env の読み込みと入力の検査(validate_rapid_crosscheck_load_input)を検証コマンド・facade.sh と共有する
# shellcheck source=validate_rapid_crosscheck.sh
source "$RUNNER_RESULT_SRC_DIR/usecase/validate_rapid_crosscheck.sh"
# shellcheck source=runner_restore.sh
source "$RUNNER_RESULT_SRC_DIR/usecase/runner_restore.sh"

RUNNER_RESULT_RAPID_MODE_OFF="off"
RUNNER_RESULT_RAPID_ENV_FILE="rapid-crosscheck.env"

# runner が終える値(3 ファイルを公開したときは exitcode.txt と同じ値)
RUNNER_RESULT_EXIT_CODE=""
# 速報クロスチェックが有効か(条件「速報クロスチェック有効判定」: RAPID_CROSSCHECK_MODE が off 以外)と、管理 DB 接続の参照名
RUNNER_RESULT_RAPID_ACTIVE=false
RUNNER_RESULT_CONN_REF=""
# runner_result_load_conn_ref が受けた報告行(error 行と続く hint 行)
RUNNER_RESULT_REPORT_LINES=()

# 実装を実行せずに終えることを報告する(実行ログに ERROR を 1 回、Runner Result を揃える)。runner が終える値を RUNNER_RESULT_EXIT_CODE に載せる
# 引数: run_id role exit_code stderr_line...
# 戻り値: 非 0
runner_result_fail() {
  local status=0
  runner_resolve_fail "$@" || status=$?
  RUNNER_RESULT_EXIT_CODE="$RUNNER_RESOLVE_EXIT_CODE"
  return "$((status == 0 ? RUNNER_RESOLVE_STATUS_NOT_RESOLVED : status))"
}

# 3 ファイルを揃えられない書き込みの失敗を報告する(実行ログに ERROR。exitcode.txt は無いまま。runner は 6 で終える)
# 引数: role role_dir
# 戻り値: 6
runner_result_write_failed() {
  cli_field_safe_text "$2"
  execution_log_write "$RUNNER_RESOLVE_LOG_RUN_ID" ERROR "runner result write failed run_id=$RUNNER_RESOLVE_LOG_RUN_ID role=$1 path: $CLI_FIELD_SAFE_TEXT"
  RUNNER_RESULT_EXIT_CODE="$RUNNER_RESOLVE_EXIT_EXECUTION_ERROR"
  return "$RUNNER_RESOLVE_EXIT_EXECUTION_ERROR"
}

# rapid-crosscheck.env の RAPID_DB_CONN_REF(管理 DB 接続の参照名)を読む。検査の順と文言は facade.sh と同じ
# (存在・読み取り → 入力の守備範囲 → RAPID_DB_CONN_REF の欠落・空)。共有の検査関数が stderr に出す行は一時ファイルに受けて
# 同じシェルの中で呼ぶ(サブシェルにしない。関数が載せたグローバル変数を残すため。runner はプロセスの stderr に出さない)
# 引数: path
# 戻り値: 0 … RUNNER_RESULT_CONN_REF に参照名 / 2 / 6(RUNNER_RESULT_REPORT_LINES に stderr.log へ書く行)
runner_result_load_conn_ref() {
  local path="$1" shown_path capture="" status=0 line
  RUNNER_RESULT_CONN_REF=""
  RUNNER_RESULT_REPORT_LINES=()
  cli_field_safe_text "$path"
  shown_path="$CLI_FIELD_SAFE_TEXT"
  if ! capture="$(mktemp "${TMPDIR:-/tmp}/relay-gate-runner-report.XXXXXX" 2>/dev/null)" || [ -z "$capture" ]; then
    RUNNER_RESULT_REPORT_LINES=("error: config snapshot failed path: $shown_path" "hint: check TMPDIR is writable")
    return "$RUNNER_RESOLVE_EXIT_EXECUTION_ERROR"
  fi
  validate_rapid_crosscheck_load_input "$path" "$shown_path" 2>"$capture" || status=$?
  while IFS= read -r line || [ -n "$line" ]; do
    RUNNER_RESULT_REPORT_LINES+=("$line")
  done <"$capture"
  rm -f -- "$capture" 2>/dev/null || true
  if [ "$status" -ne 0 ]; then
    return "$status"
  fi
  if [ -z "$RAPID_CROSSCHECK_ENV_DB_CONN_REF" ]; then
    RUNNER_RESULT_REPORT_LINES=("error: option required option=$RAPID_CROSSCHECK_ENV_DB_CONN_REF_KEY path: $shown_path")
    return "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR"
  fi
  RUNNER_RESULT_CONN_REF="$RAPID_CROSSCHECK_ENV_DB_CONN_REF"
  return 0
}

# 実装の起動の前の設定の検査(tier-facade.md「UC ロジック」バリデーション / 契約 runner IF の exit_codes 2)。
# 検査の順: RAPID_CROSSCHECK_MODE(未設定・空・列挙外)→ off 以外なら RAPID_CROSSCHECK_RUNNER(未設定・実行不可)→
# rapid-crosscheck.env(不在・RAPID_DB_CONN_REF の欠落)。最初に当たった 1 つを報告して、実装を起動しない
# 引数: run_id role
# 戻り値: 0 … 続けてよい(RUNNER_RESULT_RAPID_ACTIVE / RUNNER_RESULT_CONN_REF)/ 非 0 … runner は RUNNER_RESULT_EXIT_CODE で終える
runner_result_check_settings() {
  local run_id="$1" role="$2" rapid_mode="${RAPID_CROSSCHECK_MODE:-}" notice_runner="${RAPID_CROSSCHECK_RUNNER:-}" status=0
  RUNNER_RESULT_RAPID_ACTIVE=false
  RUNNER_RESULT_CONN_REF=""
  if [ -z "$rapid_mode" ]; then
    runner_result_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" "error: option required option=RAPID_CROSSCHECK_MODE"
    return
  fi
  if ! execution_spec_is_rapid_crosscheck_mode "$rapid_mode"; then
    cli_field_safe_text "$rapid_mode"
    runner_result_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" \
      "error: invalid value env=RAPID_CROSSCHECK_MODE value=$CLI_FIELD_SAFE_TEXT"
    return
  fi
  if [ "$rapid_mode" = "$RUNNER_RESULT_RAPID_MODE_OFF" ]; then
    return 0
  fi
  # 完了通知の送信先(送信は後続の UC)。facade.sh / background-rerun.sh が解決した後のパスを受け取る(相対パスの解決はしない)
  if [ -z "$notice_runner" ]; then
    runner_result_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" "error: option required option=RAPID_CROSSCHECK_RUNNER"
    return
  fi
  if [ ! -f "$notice_runner" ] || [ ! -x "$notice_runner" ]; then
    cli_field_safe_text "$notice_runner"
    runner_result_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" \
      "error: file not executable key=RAPID_CROSSCHECK_RUNNER path=$CLI_FIELD_SAFE_TEXT"
    return
  fi
  runner_result_load_conn_ref "${RELAY_GATE_CONFIG_DIR:-}/$RUNNER_RESULT_RAPID_ENV_FILE" || status=$?
  if [ "$status" -ne 0 ]; then
    runner_result_fail "$run_id" "$role" "$status" "${RUNNER_RESULT_REPORT_LINES[@]}"
    return
  fi
  RUNNER_RESULT_RAPID_ACTIVE=true
  return 0
}

# 管理 DB の終端の更新(RAPID_CROSSCHECK_MODE が off 以外のときだけ呼ぶ)。成果物は確定済みなので、失敗・0 件は実行ログに残すだけで
# runner の終了コードを変えない(DB の失敗で業務結果を変えない)。日時はホストで作ったローカル日時をバインド値で渡す
# 引数: run_id role mode parent_run_id status(SUCCEEDED|FAILED) exit_code
runner_result_update_management_db() {
  local run_id="$1" role="$2" mode="$3" parent_run_id="$4" slot_status="$5" exit_code="$6" completed_at status=0
  local log_run_id="$RUNNER_RESOLVE_LOG_RUN_ID"
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
  completed_at="$RELAY_GATE_CLOCK_TEXT"

  slot_execution_repo_mark_terminal "$RUNNER_RESULT_CONN_REF" "$run_id" "$role" "$slot_status" "$exit_code" "$completed_at" || status=$?
  case "$status" in
    "$RDB_CLIENT_STATUS_OK") ;;
    # 行が無い・既に RUNNING でない(中止済みで ABORTED の場合を含む)。INSERT はしない
    "$RDB_CLIENT_STATUS_NO_ROWS") execution_log_write "$log_run_id" WARN "management db not updated run_id=$log_run_id role=$role" ;;
    *) execution_log_write "$log_run_id" ERROR "management db update failed table=slot_executions run_id=$log_run_id role=$role" ;;
  esac

  # リラン由来 run(parent_run_id が非 null)の background slot は、slot の終端で並行稼働実行を COMPLETED にする
  # (foreground slot を持たない run の終端。通常起動では facade の中継 UC が行う)
  if ! slot_execution_completes_parallel_run "$parent_run_id" "$mode"; then
    return 0
  fi
  status=0
  parallel_run_repo_mark_completed "$RUNNER_RESULT_CONN_REF" "$run_id" "$completed_at" || status=$?
  case "$status" in
    "$RDB_CLIENT_STATUS_OK")
      execution_log_write "$log_run_id" INFO "parallel_run status changed from=RUNNING to=COMPLETED run_id=$log_run_id"
      ;;
    "$RDB_CLIENT_STATUS_NO_ROWS") execution_log_write "$log_run_id" WARN "management db not updated table=parallel_runs run_id=$log_run_id" ;;
    *) execution_log_write "$log_run_id" ERROR "management db update failed table=parallel_runs run_id=$log_run_id" ;;
  esac
  return 0
}

# ExecuteImplementationCommand
# 引数: script(実行ログの {script}) run_id role(blue | green) mode(自 slot の実行モード。foreground | background)
#       [parent_run_id(復元起動で読んだ値。通常起動は空)]
# 戻り値: 0 … 実装を実行し 3 ファイルを公開した / 非 0 … 実行していない・3 ファイルを揃えられない(どちらも RUNNER_RESULT_EXIT_CODE で終える)
# shellcheck disable=SC2034  # 結果のグローバル(RUNNER_RESULT_EXIT_CODE。呼び出し元が読む)
execute_implementation() {
  local script="$1" run_id="$2" role="$3" mode="$4" parent_run_id="${5:-}"
  local role_dir log_run_id exit_code shown_host shown_user shown_work_dir shown_script ssh_failed=false
  RUNNER_RESULT_EXIT_CODE=""
  runner_resolve_open_log "$script" "$run_id"
  log_run_id="$RUNNER_RESOLVE_LOG_RUN_ID"
  runner_result_check_settings "$run_id" "$role" || return

  runner_resolve_role_dir "$run_id" "$role"
  role_dir="$RUNNER_RESOLVE_ROLE_DIR"
  cli_field_safe_text "$EXECUTION_TARGET_WORK_DIR"
  shown_work_dir="$CLI_FIELD_SAFE_TEXT"
  cli_field_safe_text "$EXECUTION_TARGET_SCRIPT"
  shown_script="$CLI_FIELD_SAFE_TEXT"

  # started-at.txt(UTC ISO 8601 秒精度 Z 付き。RELAY_GATE_NOW 設定時はその値)を実装の実行の直前に公開する
  relay_gate_clock_now
  relay_gate_clock_format_utc "$RELAY_GATE_CLOCK_EPOCH"
  if ! runner_result_repo_open "$role_dir" "$RELAY_GATE_CLOCK_TEXT"; then
    runner_result_write_failed "$role" "$role_dir"
    return
  fi

  if [ "$EXECUTION_TARGET_EXEC" = "$JOB_MAP_EXEC_SSH" ]; then
    cli_field_safe_text "$EXECUTION_TARGET_HOST"
    shown_host="$CLI_FIELD_SAFE_TEXT"
    cli_field_safe_text "$EXECUTION_TARGET_USER"
    shown_user="$CLI_FIELD_SAFE_TEXT"
    execution_log_write "$log_run_id" INFO \
      "ssh exec started run_id=$log_run_id role=$role host=$shown_host user=$shown_user work_dir=$shown_work_dir script=$shown_script"
    if ssh_adapter_is_available; then
      slot_execution_remote_command "$EXECUTION_TARGET_WORK_DIR" "$EXECUTION_TARGET_SCRIPT" ${ARGUMENT_LIST[@]+"${ARGUMENT_LIST[@]}"}
      ssh_adapter_run_remote "$RUNNER_RESULT_REPO_STDOUT_TMP" "$RUNNER_RESULT_REPO_STDERR_TMP" \
        "$EXECUTION_TARGET_USER" "$EXECUTION_TARGET_HOST" "$SLOT_EXECUTION_REMOTE_COMMAND"
      exit_code="$SSH_ADAPTER_EXIT_CODE"
      if slot_execution_is_ssh_failure "$exit_code"; then
        ssh_failed=true
      fi
    else
      # ssh を起動できない(PATH に無い)ときも SSH の失敗として扱う
      ssh_failed=true
    fi
    if [ "$ssh_failed" = true ]; then
      # SSH 接続失敗は実行エラー 6(ssh 自身の 255 を読み替える)。原因の 1 行を stderr.log の末尾に足す
      exit_code="$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
      if ! runner_result_repo_append_stderr "$role_dir" "error: ssh failed host=$shown_host user=$shown_user exit_code=$exit_code"; then
        runner_result_write_failed "$role" "$role_dir"
        return
      fi
    fi
    execution_log_write "$log_run_id" INFO "ssh exec finished run_id=$log_run_id role=$role exit_code=$exit_code"
  else
    execution_log_write "$log_run_id" INFO "local exec started run_id=$log_run_id role=$role work_dir=$shown_work_dir script=$shown_script"
    ssh_adapter_run_local "$RUNNER_RESULT_REPO_STDOUT_TMP" "$RUNNER_RESULT_REPO_STDERR_TMP" \
      "$EXECUTION_TARGET_WORK_DIR" "$EXECUTION_TARGET_SCRIPT" ${ARGUMENT_LIST[@]+"${ARGUMENT_LIST[@]}"}
    exit_code="$SSH_ADAPTER_EXIT_CODE"
    execution_log_write "$log_run_id" INFO "local exec finished run_id=$log_run_id role=$role exit_code=$exit_code"
  fi

  # 3 ファイルを確定名へ公開する(stdout.log → stderr.log → exitcode.txt。exitcode.txt の存在が完備の合図)
  if ! runner_result_repo_publish "$role_dir" "$exit_code"; then
    runner_result_write_failed "$role" "$role_dir"
    return
  fi
  RUNNER_RESULT_EXIT_CODE="$exit_code"
  # 状態導出規則: 公開した exitcode.txt の値で決まる(中止後に終了した場合も exitcode.txt を優先する)
  judge_slot_status true "$exit_code" false
  execution_log_write "$log_run_id" INFO "runner result published run_id=$log_run_id role=$role exit_code=$exit_code status=$SLOT_EXECUTION_STATUS"

  if [ "$RUNNER_RESULT_RAPID_ACTIVE" = true ]; then
    runner_result_update_management_db "$run_id" "$role" "$mode" "$parent_run_id" "$SLOT_EXECUTION_STATUS" "$exit_code"
  fi
  return 0
}
