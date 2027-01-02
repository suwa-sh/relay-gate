# shellcheck shell=bash source-path=SCRIPTDIR
# usecase: 共通ライブラリ lib/runner-result.sh の本体(ExecuteImplementationCommand。Runner Result Contract「Runner Result 公開」)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/
#       spec.md「処理フロー」「分岐条件一覧」「計算ルール一覧」「状態遷移一覧」/ tier-facade.md「コマンド契約」(環境変数 / 読み込む設定)
#       「出力契約」「UC ロジック」(バリデーション / エラーハンドリング / クラッシュ耐性 / 実行ログ)「データモデル変更」/
#       _cross-cutting/api/cli-command-contract.yaml commands「$BLUE_RUNNER / $GREEN_RUNNER」(exit_codes / idempotency / environment /
#       execution_log / notes)、artifact_layout、conventions.datetime_generation
# 停止の要求(stop-requested.txt、または呼び出し元の trap が立てる RUNNER_RESULT_STOP_SIGNALED=true)を 1 秒ごとに確かめ、あれば
# 契約 shared_rules.stop_processing の順で実装を止め、停止を確かめたら aborted.txt、確かめられなければ outcome.txt=stop-unconfirmed を残して 6。
# 環境変数 RELAY_GATE_RECORD=off(成果物の置き場に書けない)では、成果物・記録を作らず、出力を受け継いだ標準出力・標準エラーへ流す。
# 流れ: 設定の検査(RAPID_CROSSCHECK_MODE、off 以外なら RAPID_CROSSCHECK_RUNNER と rapid-crosscheck.env の RAPID_DB_CONN_REF)→
#   started-at.txt → 実装の実行(SSH またはローカル。stdout / stderr は一時ファイルへ)→ 3 ファイルの公開(exitcode.txt が最後)→
#   状態導出 → (off 以外)slot_executions の終端の更新 → (off 以外かつリラン由来 run の background slot)parallel_runs を COMPLETED。
# 完了通知の送信は UC「速報クロスチェック runner へ完了通知を送信する」(lib/runner-notify.sh)が、この後に行う。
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
# shellcheck source=../domain/remote_record.sh
source "$RUNNER_RESULT_SRC_DIR/domain/remote_record.sh"
# shellcheck source=../gateway/pause.sh
source "$RUNNER_RESULT_SRC_DIR/gateway/pause.sh"
# shellcheck source=../gateway/implementation_process.sh
source "$RUNNER_RESULT_SRC_DIR/gateway/implementation_process.sh"
# shellcheck source=../domain/operator_status_line.sh
source "$RUNNER_RESULT_SRC_DIR/domain/operator_status_line.sh"
# shellcheck source=../repository/run_state_repo.sh
source "$RUNNER_RESULT_SRC_DIR/repository/run_state_repo.sh"
# shellcheck source=../repository/job_runtime_config.sh
source "$RUNNER_RESULT_SRC_DIR/repository/job_runtime_config.sh"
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

# SSH が切れたときに、stderr.log の末尾へ足す行
RUNNER_RESULT_WARN_DISCONNECTED="warn: output may be incomplete after ssh disconnect"

# runner が終える値(3 ファイルを公開したときは exitcode.txt と同じ値)
RUNNER_RESULT_EXIT_CODE=""
# TERM / INT を受けたか(標準の slot runner の trap が true にする。ライブラリは trap を設定しない)
RUNNER_RESULT_STOP_SIGNALED=false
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

# 接続先に実装の記録を残せるか(yes … 残す / no … 残せない / 空 … SSH でない、または確かめていない)
RUNNER_RESULT_REMOTE_RECORD=""
# 記録の片づけの接続を打ち切る秒数(仮置き)と、停止の接続に足す秒数(止める側は STOP_TIMEOUT_SEC + 30 秒で待つのをやめる)
RUNNER_RESULT_REMOTE_CLEANUP_LIMIT_SEC=10
RUNNER_RESULT_REMOTE_STOP_MARGIN_SEC=20

# 実装を起動する前に、接続先が記録を残せるかを確かめる(契約 shared_rules.remote_record.steps の 1 と 2)
# 引数: run_id role mode parent_run_id role_dir shown_host shown_user
# 戻り値: 0 … 起動してよい(RUNNER_RESULT_REMOTE_RECORD)/ 非 0 … 起動しない(runner は RUNNER_RESULT_EXIT_CODE で終える)
runner_result_prepare_remote() {
  local run_id="$1" role="$2" mode="$3" parent_run_id="$4" role_dir="$5" shown_host="$6" shown_user="$7"
  local log_run_id="$RUNNER_RESOLVE_LOG_RUN_ID" capture status=0 line
  local -a lines=()
  capture="$(mktemp "${TMPDIR:-/tmp}/relay-gate-ssh.XXXXXX" 2>/dev/null)" || capture=/dev/null
  if ssh_adapter_is_available; then
    remote_record_prepare_form "$run_id" "$role"
    ssh_adapter_run 0 "$capture" "$EXECUTION_TARGET_USER" "$EXECUTION_TARGET_HOST" "$REMOTE_RECORD_COMMAND" || status=$?
  else
    status="$SLOT_EXECUTION_SSH_OWN_FAILURE"
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    lines+=("$line")
  done <"$capture"
  [ "$capture" = /dev/null ] || rm -f -- "$capture" 2>/dev/null || true
  if slot_execution_is_ssh_failure "$status"; then
    # 実装は起動していない(started-at.txt も書かない)。stderr.log は、ssh が出した原因、error 行の順
    RUNNER_RESULT_EXIT_CODE="$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
    line="ssh failed host=$shown_host user=$shown_user exit_code=$RUNNER_RESULT_EXIT_CODE"
    execution_log_write "$log_run_id" ERROR "$line"
    if ! filesystem_adapter_publish_failure "$role_dir" "$RUNNER_RESULT_EXIT_CODE" ${lines[@]+"${lines[@]}"} "error: $line"; then
      runner_result_write_failed "$role" "$role_dir"
      return
    fi
    execution_log_write "$log_run_id" INFO \
      "runner result published run_id=$log_run_id role=$role exit_code=$RUNNER_RESULT_EXIT_CODE status=$SLOT_EXECUTION_STATUS_FAILED"
    if [ "$RUNNER_RESULT_RAPID_ACTIVE" = true ]; then
      runner_result_update_management_db "$run_id" "$role" "$mode" "$parent_run_id" "$SLOT_EXECUTION_STATUS_FAILED" "$RUNNER_RESULT_EXIT_CODE"
    fi
    return 1
  fi
  if ssh_adapter_output_has "$REMOTE_RECORD_LINE_EXISTS"; then
    # 同じ run の再起動: 前の実装の終わりを待たず、起動もせずに結果不明とする
    runner_result_settle_previous "$role" "$role_dir"
    return
  fi
  RUNNER_RESULT_REMOTE_RECORD=no
  if ssh_adapter_output_has "$REMOTE_RECORD_LINE_YES"; then
    RUNNER_RESULT_REMOTE_RECORD=yes
  else
    execution_log_write "$log_run_id" WARN "remote implementation record is not available run_id=$log_run_id role=$role host=$shown_host"
  fi
}

# 結果を受け取り終えた実装の記録を、接続先から消す(消せなくても結果は変えない)
# 引数: run_id role
runner_result_cleanup_remote() {
  remote_record_cleanup_form "$1" "$2"
  if ! ssh_adapter_run "$RUNNER_RESULT_REMOTE_CLEANUP_LIMIT_SEC" /dev/null "$EXECUTION_TARGET_USER" "$EXECUTION_TARGET_HOST" "$REMOTE_RECORD_COMMAND"; then
    execution_log_write "$RUNNER_RESOLVE_LOG_RUN_ID" WARN "remote implementation record is not removed run_id=$RUNNER_RESOLVE_LOG_RUN_ID role=$2"
  fi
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
# 引数: run_id role mode parent_run_id status(SUCCEEDED|FAILED|ABORTED) exit_code(ABORTED は空)
runner_result_update_management_db() {
  local run_id="$1" role="$2" mode="$3" parent_run_id="$4" slot_status="$5" exit_code="$6" completed_at status=0
  local log_run_id="$RUNNER_RESOLVE_LOG_RUN_ID"
  relay_gate_clock_now
  relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
  completed_at="$RELAY_GATE_CLOCK_TEXT"
  rdb_client_begin_limit "$JOB_RUNTIME_COMPLETION_NOTICE_LIMIT_SEC"

  if [ "$slot_status" = "$SLOT_EXECUTION_STATUS_ABORTED" ]; then
    slot_execution_repo_mark_aborted "$RUNNER_RESULT_CONN_REF" "$run_id" "$role" "$completed_at" || status=$?
  else
    slot_execution_repo_mark_terminal "$RUNNER_RESULT_CONN_REF" "$run_id" "$role" "$slot_status" "$exit_code" "$completed_at" || status=$?
  fi
  case "$status" in
    "$RDB_CLIENT_STATUS_OK") ;;
    # 行が無い・既に RUNNING でない(中止済みで ABORTED の場合を含む)。INSERT はしない
    "$RDB_CLIENT_STATUS_NO_ROWS") execution_log_write "$log_run_id" WARN "management db not updated run_id=$log_run_id role=$role" ;;
    *) execution_log_write "$log_run_id" ERROR "management db update failed table=slot_executions run_id=$log_run_id role=$role" ;;
  esac

  # リラン由来 run(parent_run_id が非 null)の background slot は、slot の終端で並行稼働実行を COMPLETED にする
  # (foreground slot を持たない run の終端。通常起動では facade の中継 UC が行う)
  if [ "$slot_status" = "$SLOT_EXECUTION_STATUS_ABORTED" ] || ! slot_execution_completes_parallel_run "$parent_run_id" "$mode"; then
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

# 停止の要求があるか
# 引数: role_dir
runner_result_stop_is_requested() {
  [ "$RUNNER_RESULT_STOP_SIGNALED" = true ] || { runner_resolve_records_are_enabled && run_state_repo_stop_is_requested "$1"; }
}

# 起動した実装を止める(契約 shared_rules.stop_processing.steps)。SSH 先の実装は、記録があれば別の接続から止めて確かめる。
# 記録が無ければ、手元の ssh を止めるだけで、止まったことを確かめられない
# 引数: role_dir recorded(true … 手元の包むシェルの記録がある) run_id role
# 戻り値: 0 … 止まったことを確かめた / 1 … 確かめられない
runner_result_stop_implementation() {
  local role_dir="$1" recorded="$2" group="$IMPLEMENTATION_PROCESS_PID" start="" tries confirmed=1
  if [ "$recorded" = true ]; then
    # 起動の直後は、包むシェルがまだ番号を書いていないことがある
    for ((tries = 0; tries < 20; tries++)); do
      if implementation_process_read_record "$role_dir"; then
        break
      fi
      pause_seconds 0.1
    done
    if [ -z "$IMPLEMENTATION_PROCESS_GROUP" ]; then
      return 1
    fi
    group="$IMPLEMENTATION_PROCESS_GROUP"
    start="$IMPLEMENTATION_PROCESS_START_TIME"
  fi
  if [ "$EXECUTION_TARGET_EXEC" = "$JOB_MAP_EXEC_SSH" ]; then
    if [ "$RUNNER_RESULT_REMOTE_RECORD" = yes ]; then
      remote_record_stop_form "$3" "$4" "$JOB_RUNTIME_STOP_TIMEOUT_SEC"
      ssh_adapter_run "$((JOB_RUNTIME_STOP_TIMEOUT_SEC + RUNNER_RESULT_REMOTE_STOP_MARGIN_SEC))" /dev/null \
        "$EXECUTION_TARGET_USER" "$EXECUTION_TARGET_HOST" "$REMOTE_RECORD_COMMAND" || true
      if ssh_adapter_output_has "$REMOTE_RECORD_LINE_STOPPED"; then
        confirmed=0
        # 止まるまでの出力が届き終わるのを、少しだけ待つ
        implementation_process_wait 3 || true
      fi
    fi
    implementation_process_stop_group "$group" "" 1 || true
    return "$confirmed"
  fi
  implementation_process_stop_group "$group" "$start" "$JOB_RUNTIME_STOP_TIMEOUT_SEC"
}

# 停止の要求を受けた実装を止めて、結果を残す(停止を確かめた … aborted.txt、確かめられない … outcome.txt と exitcode.txt=6)
# 引数: run_id role mode parent_run_id role_dir recorded
# 戻り値: 6(RUNNER_RESULT_EXIT_CODE)
runner_result_stop() {
  local run_id="$1" role="$2" mode="$3" parent_run_id="$4" role_dir="$5" recorded="$6"
  local log_run_id="$RUNNER_RESOLVE_LOG_RUN_ID" status="$SLOT_EXECUTION_STATUS_ABORTED" outcome="$OPERATOR_STATUS_ABORTED" published=true
  RUNNER_RESULT_EXIT_CODE="$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
  execution_log_write "$log_run_id" WARN "stop requested run_id=$log_run_id role=$role"
  if ! runner_result_stop_implementation "$role_dir" "$recorded" "$run_id" "$role"; then
    outcome="$OPERATOR_STATUS_STOP_UNCONFIRMED"
    status="$SLOT_EXECUTION_STATUS_FAILED"
  fi
  execution_log_write "$log_run_id" WARN "implementation stopped run_id=$log_run_id role=$role status=$outcome"
  if ! runner_resolve_records_are_enabled; then
    # 記録なしの実行では、facade は中継しない。状態行は runner が標準エラーの最後に出す
    operator_status_line "$outcome" "$log_run_id"
    printf '%s\n' "$OPERATOR_STATUS_LINE" >&2
    return "$RUNNER_RESULT_EXIT_CODE"
  fi
  if [ "$outcome" = "$OPERATOR_STATUS_ABORTED" ]; then
    run_state_repo_publish_aborted "$role_dir" || published=false
  else
    run_state_repo_publish_outcome "$role_dir" "$outcome" || published=false
  fi
  if [ "$published" = false ]; then
    runner_result_write_failed "$role" "$role_dir"
    return
  fi
  if [ "$RUNNER_RESULT_RAPID_ACTIVE" = true ]; then
    runner_result_update_management_db "$run_id" "$role" "$mode" "$parent_run_id" "$status" "$RUNNER_RESULT_EXIT_CODE"
  fi
  return "$RUNNER_RESULT_EXIT_CODE"
}

# 実装を起動する前に停止の要求が届いていたとき: 起動せずに中断とする
# 引数: run_id role mode parent_run_id role_dir
# 戻り値: 6(RUNNER_RESULT_EXIT_CODE)
runner_result_stop_before_start() {
  local log_run_id="$RUNNER_RESOLVE_LOG_RUN_ID"
  RUNNER_RESULT_EXIT_CODE="$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
  execution_log_write "$log_run_id" WARN "stop requested before start run_id=$log_run_id role=$2"
  if ! run_state_repo_publish_aborted "$5"; then
    runner_result_write_failed "$2" "$5"
    return
  fi
  if [ "$RUNNER_RESULT_RAPID_ACTIVE" = true ]; then
    runner_result_update_management_db "$1" "$2" "$3" "$4" "$SLOT_EXECUTION_STATUS_ABORTED" ""
  fi
  return "$RUNNER_RESULT_EXIT_CODE"
}

# 同じ run の再起動で、前に起動した実装の記録(impl-process.txt)が残っているとき、実装を起動せずに結果を決める
# (契約 shared_rules.local_record.writer: 終了コードの記録があればその値、無ければ結果不明)
# 引数: role role_dir
# 戻り値: 非 0(runner は RUNNER_RESULT_EXIT_CODE で終える)
runner_result_settle_previous() {
  local role="$1" role_dir="$2" log_run_id="$RUNNER_RESOLVE_LOG_RUN_ID"
  execution_log_write "$log_run_id" WARN "implementation already started run_id=$log_run_id role=$role"
  if filesystem_adapter_read_exit_code "$role_dir" "$FILESYSTEM_ADAPTER_IMPL_EXITCODE_FILE"; then
    if ! run_state_repo_logs_are_recoverable "$role_dir"; then
      RUNNER_RESULT_EXIT_CODE="$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
      execution_log_write "$log_run_id" ERROR "implementation output is missing run_id=$log_run_id role=$role"
      return 1
    fi
    RUNNER_RESULT_EXIT_CODE="$FILESYSTEM_ADAPTER_EXIT_CODE"
    if ! run_state_repo_settle_logs "$role_dir" \
      || ! filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_EXITCODE_FILE" "$RUNNER_RESULT_EXIT_CODE"; then
      runner_result_write_failed "$role" "$role_dir"
      return
    fi
  else
    RUNNER_RESULT_EXIT_CODE="$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
    if ! run_state_repo_publish_outcome "$role_dir" "$SLOT_EXECUTION_OUTCOME_RESULT_UNKNOWN"; then
      runner_result_write_failed "$role" "$role_dir"
      return
    fi
  fi
  return 1
}

# ExecuteImplementationCommand
# 引数: script(実行ログの {script}) run_id role(blue | green) mode(自 slot の実行モード。foreground | background)
#       [parent_run_id(復元起動で読んだ値。通常起動は空)]
# 戻り値: 0 … 実装を実行し 3 ファイルを公開した / 非 0 … 実行していない・3 ファイルを揃えられない・止めた(どちらも RUNNER_RESULT_EXIT_CODE で終える)
# shellcheck disable=SC2034  # 結果のグローバル(RUNNER_RESULT_EXIT_CODE。呼び出し元が読む)
execute_implementation() {
  local script="$1" run_id="$2" role="$3" mode="$4" parent_run_id="${5:-}"
  local role_dir log_run_id exit_code shown_host="" shown_user="" shown_work_dir shown_script record_dir="" work_dir="" kind=local
  local stdout_file=- stderr_file=- lock_fd="${RELAY_GATE_RUNNING_LOCK_FD:-}" keep_records=true recorded=false warning outcome=""
  local -a command=()
  RUNNER_RESULT_EXIT_CODE=""
  RUNNER_RESULT_REMOTE_RECORD=""
  IMPLEMENTATION_PROCESS_CLOSE_FDS=()
  runner_resolve_open_log "$script" "$run_id"
  log_run_id="$RUNNER_RESOLVE_LOG_RUN_ID"
  runner_resolve_records_are_enabled || keep_records=false
  runner_result_check_settings "$run_id" "$role" || return
  job_runtime_config_load "${RELAY_GATE_CONFIG_DIR:-}/job-runtime.env"
  for warning in ${JOB_RUNTIME_CONFIG_WARNINGS[@]+"${JOB_RUNTIME_CONFIG_WARNINGS[@]}"}; do
    execution_log_write "$log_run_id" WARN "$warning"
  done

  runner_resolve_role_dir "$run_id" "$role"
  role_dir="$RUNNER_RESOLVE_ROLE_DIR"
  cli_field_safe_text "$EXECUTION_TARGET_WORK_DIR"
  shown_work_dir="$CLI_FIELD_SAFE_TEXT"
  cli_field_safe_text "$EXECUTION_TARGET_SCRIPT"
  shown_script="$CLI_FIELD_SAFE_TEXT"
  if [ "$EXECUTION_TARGET_EXEC" = "$JOB_MAP_EXEC_SSH" ]; then
    kind=ssh
    cli_field_safe_text "$EXECUTION_TARGET_HOST"
    shown_host="$CLI_FIELD_SAFE_TEXT"
    cli_field_safe_text "$EXECUTION_TARGET_USER"
    shown_user="$CLI_FIELD_SAFE_TEXT"
  fi

  if [ "$keep_records" = true ]; then
    if [ -e "$role_dir/$IMPLEMENTATION_PROCESS_RECORD_FILE" ]; then
      runner_result_settle_previous "$role" "$role_dir"
      return
    fi
    if [ "$kind" = ssh ]; then
      runner_result_prepare_remote "$run_id" "$role" "$mode" "$parent_run_id" "$role_dir" "$shown_host" "$shown_user" || return
    fi
    # 停止の要求が起動の前に届いていれば、実装を起動せずに中断とする
    if runner_result_stop_is_requested "$role_dir"; then
      runner_result_stop_before_start "$run_id" "$role" "$mode" "$parent_run_id" "$role_dir"
      return
    fi
    # started-at.txt(UTC ISO 8601 秒精度 Z 付き。RELAY_GATE_NOW 設定時はその値)を実装の実行の直前に公開する
    relay_gate_clock_now
    relay_gate_clock_format_utc "$RELAY_GATE_CLOCK_EPOCH"
    if ! runner_result_repo_open "$role_dir" "$RELAY_GATE_CLOCK_TEXT"; then
      runner_result_write_failed "$role" "$role_dir"
      return
    fi
    stdout_file="$RUNNER_RESULT_REPO_STDOUT_TMP"
    stderr_file="$RUNNER_RESULT_REPO_STDERR_TMP"
  fi

  if [ "$kind" = ssh ]; then
    # SSH では runner だけが running.lock を持つ(手元の ssh には渡さない)
    if [ -n "$lock_fd" ]; then
      IMPLEMENTATION_PROCESS_CLOSE_FDS=("$lock_fd")
      lock_fd=""
    fi
    if [ "$RUNNER_RESULT_REMOTE_RECORD" = yes ]; then
      remote_record_launch_form "$run_id" "$role" "$EXECUTION_TARGET_WORK_DIR" "$EXECUTION_TARGET_SCRIPT" ${ARGUMENT_LIST[@]+"${ARGUMENT_LIST[@]}"}
      ssh_adapter_build_argv "$EXECUTION_TARGET_USER" "$EXECUTION_TARGET_HOST" "$REMOTE_RECORD_COMMAND"
    else
      slot_execution_remote_command "$EXECUTION_TARGET_WORK_DIR" "$EXECUTION_TARGET_SCRIPT" ${ARGUMENT_LIST[@]+"${ARGUMENT_LIST[@]}"}
      ssh_adapter_build_argv "$EXECUTION_TARGET_USER" "$EXECUTION_TARGET_HOST" "$SLOT_EXECUTION_REMOTE_COMMAND"
    fi
    command=("${SSH_ADAPTER_ARGV[@]}")
    execution_log_write "$log_run_id" INFO \
      "ssh exec started run_id=$log_run_id role=$role host=$shown_host user=$shown_user work_dir=$shown_work_dir script=$shown_script"
  else
    work_dir="$EXECUTION_TARGET_WORK_DIR"
    command=("$EXECUTION_TARGET_SCRIPT" ${ARGUMENT_LIST[@]+"${ARGUMENT_LIST[@]}"})
    if [ "$keep_records" = true ]; then
      if implementation_process_can_record; then
        recorded=true
        # 包むシェルは作業ディレクトリを移してから書くため、絶対パスで渡す
        case "$role_dir" in
          /*) record_dir="$role_dir" ;;
          *) record_dir="$PWD/$role_dir" ;;
        esac
      else
        execution_log_write "$log_run_id" WARN "implementation record is not available run_id=$log_run_id role=$role"
      fi
    fi
    execution_log_write "$log_run_id" INFO "local exec started run_id=$log_run_id role=$role work_dir=$shown_work_dir script=$shown_script"
  fi

  if ! implementation_process_launch "$record_dir" "$work_dir" "$lock_fd" "$stdout_file" "$stderr_file" "${command[@]}"; then
    runner_result_write_failed "$role" "$role_dir"
    return
  fi
  while ! implementation_process_wait 1; do
    if runner_result_stop_is_requested "$role_dir"; then
      runner_result_stop "$run_id" "$role" "$mode" "$parent_run_id" "$role_dir" "$recorded"
      return
    fi
  done
  exit_code="$IMPLEMENTATION_PROCESS_EXIT_CODE"

  if [ "$recorded" = true ]; then
    # 終了コードの正本は包むシェルの記録(包むシェルを待つ setsid が先に消えた場合に備える)
    if filesystem_adapter_read_exit_code "$role_dir" "$FILESYSTEM_ADAPTER_IMPL_EXITCODE_FILE"; then
      exit_code="$FILESYSTEM_ADAPTER_EXIT_CODE"
    else
      execution_log_write "$log_run_id" WARN "implementation record is not written run_id=$log_run_id role=$role"
    fi
  fi
  # 起動の ssh が 255 で終わったら、切断か実装自身の 255 かを区別できない。つなぎ直さずに結果不明とする
  if [ "$kind" = ssh ] && slot_execution_is_ssh_failure "$exit_code"; then
    outcome="$SLOT_EXECUTION_OUTCOME_RESULT_UNKNOWN"
    exit_code="$SLOT_EXECUTION_EXIT_EXECUTION_ERROR"
    execution_log_write "$log_run_id" WARN "ssh disconnected; result unknown run_id=$log_run_id role=$role host=$shown_host user=$shown_user"
    if [ "$keep_records" = false ]; then
      printf '%s\n' "$RUNNER_RESULT_WARN_DISCONNECTED" >&2
      operator_status_line "$outcome" "$log_run_id"
      printf '%s\n' "$OPERATOR_STATUS_LINE" >&2
    elif ! runner_result_repo_append_stderr "$role_dir" "$RUNNER_RESULT_WARN_DISCONNECTED" \
      || ! run_state_repo_publish_outcome "$role_dir" "$outcome"; then
      runner_result_write_failed "$role" "$role_dir"
      return
    fi
  fi
  execution_log_write "$log_run_id" INFO "$kind exec finished run_id=$log_run_id role=$role exit_code=$exit_code"
  RUNNER_RESULT_EXIT_CODE="$exit_code"
  if [ "$keep_records" = false ]; then
    return 0
  fi

  # 3 ファイルを確定名へ公開する(stdout.log → stderr.log → exitcode.txt。exitcode.txt の存在が完備の合図)
  if [ -z "$outcome" ] && ! runner_result_repo_publish "$role_dir" "$exit_code"; then
    runner_result_write_failed "$role" "$role_dir" || true
    # 本番は、記録を残せなくても実装の終了コードで終わる(契約 shared_rules.unwritable_artifact_root.during_run)
    if [ "$mode" = foreground ]; then
      RUNNER_RESULT_EXIT_CODE="$exit_code"
    fi
    return 1
  fi
  # 管理 DB には公開した exitcode.txt の値で決まる状態を書く(中止後に終了した場合も exitcode.txt を優先する。結果不明の 6 は FAILED)
  judge_slot_status true "$exit_code" false
  execution_log_write "$log_run_id" INFO "runner result published run_id=$log_run_id role=$role exit_code=$exit_code status=$SLOT_EXECUTION_STATUS"

  if [ "$RUNNER_RESULT_RAPID_ACTIVE" = true ]; then
    runner_result_update_management_db "$run_id" "$role" "$mode" "$parent_run_id" "$SLOT_EXECUTION_STATUS" "$exit_code"
  fi
  if [ "$RUNNER_RESULT_REMOTE_RECORD" = yes ] && [ -z "$outcome" ]; then
    runner_result_cleanup_remote "$run_id" "$role"
  fi
  return 0
}
