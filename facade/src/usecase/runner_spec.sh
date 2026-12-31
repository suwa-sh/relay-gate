# shellcheck shell=bash source-path=SCRIPTDIR
# usecase: 共通ライブラリ lib/runner-spec.sh の本体(FinalizeExecutionSpecCommand。Runner Result Contract「execution-spec 保存」)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/
#       spec.md「処理フロー」「分岐条件一覧」「計算ルール一覧」/ tier-facade.md「コマンド契約」(環境変数 RAPID_CROSSCHECK_MODE /
#       BLUE_IMPL / GREEN_IMPL)「出力契約」(終了コード 0 / 2 / 6)「UC ロジック」(バリデーション / エラーハンドリング)/
#       _cross-cutting/api/cli-command-contract.yaml commands「$BLUE_RUNNER / $GREEN_RUNNER」(exit_codes の 6 / idempotency / notes)
# run 開始時(解決の直後、実装の実行の前)に、解決した ExecutionTarget と自 slot の実装版を、run 単位で 1 ファイルの
# facade/<run_id>/execution-spec.json の slots.<role> 節として一度だけ保存する。
# 復元起動(--execution-spec)では呼ばない(条件「リランの実行設定復元」。runner の入口がこの段を飛ばす)。
#
# 関数(呼び方の正本は CLI 契約 runner IF の standard_runner.runner_spec_library。自作の runner へ約束する入口で、後方互換を保つ対象。
# 標準の slot runner も同じ呼び方で使う。下記は読むための要約):
#   finalize_execution_spec <script> <run_id> <job_id> <role> <mode> [PARAM...]
#     前提: 同じシェルで resolve_execution_target が 0 を返し、runner_resolve_guard_existing_result が 0 を返していること
#           (結果の EXECUTION_TARGET_* を読む)。環境変数 RELAY_GATE_CONFIG_DIR / RELAY_GATE_ARTIFACT_ROOT / RELAY_GATE_LOG_DIR、
#           RAPID_CROSSCHECK_MODE、自 slot の BLUE_IMPL / GREEN_IMPL、RELAY_GATE_NOW(設定時)を読む
#     戻り値 0 … 自 slot の節を保存した、または既にあった(何もしていない)。保存先は RUNNER_SPEC_URI
#     戻り値 非 0 … 保存していない。runner は実装を実行せず RUNNER_SPEC_EXIT_CODE の値で終える
#                (2 … 自 slot の *_IMPL が未設定・空、RAPID_CROSSCHECK_MODE が未設定・空・列挙外 / 6 … 書き込みの失敗(lock 取得の
#                タイムアウトを含む)・既存の JSON の解析の失敗・2 を報告する Runner Result の書き込みの失敗。どれも Runner Result を揃え済み)
#     環境変数の検査は *_IMPL → RAPID_CROSSCHECK_MODE の順で、lock を取って既存の execution-spec.json を読むより先に行う
#     (tier-facade.md コマンド契約の環境変数の検査。最初に当たった 1 つだけを stderr.log に出し、hint の行は付けない)
# source した側のシェルの設定(set / trap)を変えず、何も出力しない。プロセスの stdout / stderr には何も出さない(runner IF)。

RUNNER_SPEC_SRC_DIR="${BASH_SOURCE[0]%/*}/.."
# 解決の共通ライブラリ(実行ログ・Runner Result の揃え方を共有する)。既に読まれていれば読み直さない(解決の結果を消さないため)
if ! declare -F resolve_execution_target >/dev/null; then
  # shellcheck source=runner_resolve.sh
  source "$RUNNER_SPEC_SRC_DIR/usecase/runner_resolve.sh"
fi
# shellcheck source=../domain/execution_spec.sh
source "$RUNNER_SPEC_SRC_DIR/domain/execution_spec.sh"
# shellcheck source=../repository/execution_spec_repo.sh
source "$RUNNER_SPEC_SRC_DIR/repository/execution_spec_repo.sh"

# 保存しなかったときに runner が終える値(exitcode.txt と同じ値)。保存した・既にあったときは空
RUNNER_SPEC_EXIT_CODE=""
# 保存先 URI(計算ルール「保存先 URI」: $RELAY_GATE_ARTIFACT_ROOT/facade/<run_id>/execution-spec.json)
RUNNER_SPEC_URI=""

# 自 slot の実装版の環境変数名(tier-facade.md コマンド契約: role=blue は BLUE_IMPL、role=green は GREEN_IMPL)
# 引数: role
RUNNER_SPEC_IMPL_ENV=""
runner_spec_impl_env() {
  if [ "$1" = "$RUNNER_RESOLVE_ROLE_BLUE" ]; then
    RUNNER_SPEC_IMPL_ENV="BLUE_IMPL"
  else
    RUNNER_SPEC_IMPL_ENV="GREEN_IMPL"
  fi
}

# 保存できなかったことを報告する(実行ログに ERROR を 1 回、Runner Result を揃える)。runner が終える値を RUNNER_SPEC_EXIT_CODE に載せる
# 引数: run_id role exit_code stderr_line
# 戻り値: 非 0
runner_spec_fail() {
  local status=0
  runner_resolve_fail "$@" || status=$?
  RUNNER_SPEC_EXIT_CODE="$RUNNER_RESOLVE_EXIT_CODE"
  return "$((status == 0 ? RUNNER_RESOLVE_STATUS_NOT_RESOLVED : status))"
}

# FinalizeExecutionSpecCommand
# 引数: script run_id job_id role(blue | green) mode(foreground | background) [PARAM...]
# 戻り値: 0 … 保存した・既にあった / 非 0 … 保存していない(runner は RUNNER_SPEC_EXIT_CODE で終える)
# shellcheck disable=SC2034  # 結果のグローバル(RUNNER_SPEC_URI。共通ライブラリを使う runner が読む)
finalize_execution_spec() {
  local script="$1" run_id="$2" job_id="$3" role="$4" mode="$5" impl_version run_dir status=0 shown_path
  shift 5
  RUNNER_SPEC_EXIT_CODE=""
  RUNNER_SPEC_URI=""
  runner_resolve_open_log "$script" "$run_id"

  # バリデーション: 自 slot の *_IMPL が非空であること(通常起動。未設定・空は設定検証エラー 2)
  runner_spec_impl_env "$role"
  impl_version="${!RUNNER_SPEC_IMPL_ENV:-}"
  if [ -z "$impl_version" ]; then
    runner_spec_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" "error: option required option=$RUNNER_SPEC_IMPL_ENV"
    return
  fi
  # バリデーション: RAPID_CROSSCHECK_MODE が列挙(foreground / background / off)であること。facade は検査済みの値を必ず渡す。
  # facade を介さない起動で未設定・空・列挙外なら設定検証エラー 2 にし、execution-spec.json を書かない(値が無いことを off とみなさない。
  # tier-facade.md コマンド契約の環境変数の検査 / CLI 契約 runner IF の environment)
  if [ -z "${RAPID_CROSSCHECK_MODE:-}" ]; then
    runner_spec_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" "error: option required option=RAPID_CROSSCHECK_MODE"
    return
  fi
  if ! execution_spec_is_rapid_crosscheck_mode "$RAPID_CROSSCHECK_MODE"; then
    cli_field_safe_text "$RAPID_CROSSCHECK_MODE"
    runner_spec_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_VALIDATION_ERROR" \
      "error: invalid value env=RAPID_CROSSCHECK_MODE value=$CLI_FIELD_SAFE_TEXT"
    return
  fi

  # 記録する実際のモード(foreground の runner には、動きを止めるために RAPID_CROSSCHECK_MODE=off が渡る)。
  # 無い・列挙外なら RAPID_CROSSCHECK_MODE の値を書く(保存は止めない)
  local record_mode="${RELAY_GATE_RECORD_CROSSCHECK_MODE:-$RAPID_CROSSCHECK_MODE}"
  if ! execution_spec_is_rapid_crosscheck_mode "$record_mode"; then
    cli_field_safe_text "$record_mode"
    execution_log_write "$RUNNER_RESOLVE_LOG_RUN_ID" WARN "invalid value env=RELAY_GATE_RECORD_CROSSCHECK_MODE value=$CLI_FIELD_SAFE_TEXT"
    record_mode="$RAPID_CROSSCHECK_MODE"
  fi

  # 計算ルール「JSON 組み立て」: SlotSpec(finalized_at は UTC ISO 8601 秒精度 Z 付き。RELAY_GATE_NOW 設定時はその値)
  relay_gate_clock_now
  relay_gate_clock_format_utc "$RELAY_GATE_CLOCK_EPOCH"
  execution_spec_slot_json "$role" "$mode" "$EXECUTION_TARGET_HOST" "$EXECUTION_TARGET_USER" "$EXECUTION_TARGET_SCRIPT" \
    "$EXECUTION_TARGET_WORK_DIR" "$EXECUTION_TARGET_HANG_DETECT_LIMIT_MINUTES" "$EXECUTION_TARGET_CREDENTIAL_REF" \
    "$EXECUTION_TARGET_MAP_VERSION" "$impl_version" "$RELAY_GATE_CLOCK_TEXT" \
    ${EXECUTION_TARGET_FIXED_PARAMS[@]+"${EXECUTION_TARGET_FIXED_PARAMS[@]}"}
  # run 単位キー(ファイルが無いときだけ使う。parent_run_id は null)
  execution_spec_new_document "$run_id" "$job_id" "$record_mode" "$@"

  run_dir="${RELAY_GATE_ARTIFACT_ROOT:-}/facade/$run_id"
  save_slot_spec_once "$run_dir" "$run_id" "$role" "$EXECUTION_SPEC_SLOT_JSON" "$EXECUTION_SPEC_DOCUMENT" || status=$?
  # 回収のガードの残留を片付けたとき(前提。lock の回収の WARN と区別できる文言にする)
  if [ -n "$EXECUTION_SPEC_REPO_GUARD_RECLAIMED_AGE" ]; then
    execution_log_write "$RUNNER_RESOLVE_LOG_RUN_ID" WARN \
      "stale execution-spec lock reclaim guard removed run_id=$RUNNER_RESOLVE_LOG_RUN_ID age_seconds=$EXECUTION_SPEC_REPO_GUARD_RECLAIMED_AGE"
  fi
  if [ -n "$EXECUTION_SPEC_REPO_RECLAIMED_AGE" ]; then
    execution_log_write "$RUNNER_RESOLVE_LOG_RUN_ID" WARN \
      "stale execution-spec lock reclaimed run_id=$RUNNER_RESOLVE_LOG_RUN_ID age_seconds=$EXECUTION_SPEC_REPO_RECLAIMED_AGE"
  fi
  cli_field_safe_text "$EXECUTION_SPEC_REPO_PATH"
  shown_path="$CLI_FIELD_SAFE_TEXT"
  case "$status" in
    "$EXECUTION_SPEC_REPO_SAVED") ;;
    "$EXECUTION_SPEC_REPO_SLOT_EXISTS")
      execution_log_write "$RUNNER_RESOLVE_LOG_RUN_ID" INFO "execution-spec slot already exists run_id=$RUNNER_RESOLVE_LOG_RUN_ID role=$role"
      ;;
    "$EXECUTION_SPEC_REPO_INVALID")
      runner_spec_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_EXECUTION_ERROR" \
        "error: execution-spec invalid path=$shown_path run_id=$RUNNER_RESOLVE_LOG_RUN_ID"
      return
      ;;
    *)
      runner_spec_fail "$run_id" "$role" "$RUNNER_RESOLVE_EXIT_EXECUTION_ERROR" \
        "error: execution-spec write failed run_id=$RUNNER_RESOLVE_LOG_RUN_ID role=$role path=$shown_path"
      return
      ;;
  esac
  RUNNER_SPEC_URI="$EXECUTION_SPEC_REPO_PATH"
  return 0
}
