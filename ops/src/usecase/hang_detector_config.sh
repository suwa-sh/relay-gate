#!/usr/bin/env bash
# usecase: 見回りの設定(hang-detector.env / feature-flag.env / job-runtime.env)の読み取りと、走査前の検査。
# 仕様: _cross-cutting/api/cli-command-contract.yaml commands[hang-detector.sh](走査前の検査の順)・config_files の各ファイル
# 最初の違反だけを標準エラーに出す(値の認証情報は扱わない。接続は参照名だけ)。
# 依存: domain(visible_text)、repository(env_file)、gateway(execution_log)
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

HANG_CONFIG_MODE=""
HANG_CONFIG_DB_CONN_REF=""
HANG_CONFIG_WINDOW_HOURS=72
HANG_CONFIG_NOTIFY_COMMAND=""
HANG_CONFIG_ALERT_EXIT_CODE=0
HANG_CONFIG_FOREGROUND_START_LIMIT_SEC=300
# hang-detector.env の未知のキーの warn 行(走査を始めるときに出す)
HANG_CONFIG_WARNINGS=()
# hang-detector.env の中身(キーは出現順、値の添字は `k<キー>`)と、出力に使うパス
HANG_CONFIG_KEYS=()
declare -gA HANG_CONFIG_VALUES=()
HANG_CONFIG_PATH=""

# 行を標準エラーと実行ログに出す(行は `error: ...` / `warn: ...` / `hint: ...`)
# 引数: run_id line
hang_detector_report() {
  printf '%s\n' "$2" >&2
  case "$2" in
    "error: "*) execution_log_write "$1" ERROR "${2#error: }" ;;
    "warn: "*) execution_log_write "$1" WARN "${2#warn: }" ;;
  esac
}

# 引数: line...
hang_detector_config_reject() {
  local line
  for line in "$@"; do
    hang_detector_report "$EXECUTION_LOG_NO_RUN_ID" "$line"
  done
  return 2
}

# 正の整数のキーを検査する。キーが無ければ既定値のまま
# 引数: key 結果の変数名(空なら検査だけ)
hang_detector_config_positive() {
  if [ -z "${HANG_CONFIG_VALUES["k$1"]+x}" ]; then
    return 0
  fi
  if [[ ! "${HANG_CONFIG_VALUES["k$1"]}" =~ ^[1-9][0-9]{0,8}$ ]]; then
    visible_text "${HANG_CONFIG_VALUES["k$1"]}"
    hang_detector_config_reject "error: invalid value key=$1 value=$VISIBLE_TEXT path: $HANG_CONFIG_PATH" "hint: use a positive integer"
    return 2
  fi
  if [ -n "$2" ]; then
    printf -v "$2" '%s' "${HANG_CONFIG_VALUES["k$1"]}"
  fi
}

# feature-flag.env は RAPID_CROSSCHECK_MODE だけを使う(ほかのキーは検査しない)
# 引数: path
hang_detector_config_load_mode() {
  if ! env_file_load "$1"; then
    hang_detector_config_reject "${ENV_FILE_ERRORS[@]}"
    return 2
  fi
  HANG_CONFIG_MODE="${ENV_FILE_VALUES[kRAPID_CROSSCHECK_MODE]-}"
  case "$HANG_CONFIG_MODE" in
    foreground | background | off) ;;
    "") hang_detector_config_reject "error: option required option=RAPID_CROSSCHECK_MODE path: $ENV_FILE_SHOWN" ;;
    *)
      visible_text "$HANG_CONFIG_MODE"
      hang_detector_config_reject "error: invalid value key=RAPID_CROSSCHECK_MODE value=$VISIBLE_TEXT" "hint: use foreground, background or off"
      ;;
  esac
}

# hang-detector.env のキーの検査
hang_detector_config_check_keys() {
  local key
  if [ "$HANG_CONFIG_MODE" != off ]; then
    HANG_CONFIG_DB_CONN_REF="${HANG_CONFIG_VALUES[kHANG_DB_CONN_REF]-}"
    if [ -z "$HANG_CONFIG_DB_CONN_REF" ]; then
      hang_detector_config_reject "error: option required option=HANG_DB_CONN_REF path: $HANG_CONFIG_PATH"
      return 2
    fi
  fi
  hang_detector_config_positive RAPID_HANG_DETECT_LIMIT_MINUTES "" || return 2
  hang_detector_config_positive HANG_SCAN_WINDOW_HOURS HANG_CONFIG_WINDOW_HOURS || return 2
  if [ -n "${HANG_CONFIG_VALUES[kNOTIFY_COMMAND]+x}" ]; then
    HANG_CONFIG_NOTIFY_COMMAND="${HANG_CONFIG_VALUES[kNOTIFY_COMMAND]}"
    if [[ "$HANG_CONFIG_NOTIFY_COMMAND" != /* ]] || [ ! -f "$HANG_CONFIG_NOTIFY_COMMAND" ] || [ ! -x "$HANG_CONFIG_NOTIFY_COMMAND" ]; then
      visible_text "$HANG_CONFIG_NOTIFY_COMMAND"
      hang_detector_config_reject "error: file not executable key=NOTIFY_COMMAND path=$VISIBLE_TEXT"
      return 2
    fi
  fi
  if [ -n "${HANG_CONFIG_VALUES[kBACKGROUND_ALERT_EXIT_CODE]+x}" ]; then
    HANG_CONFIG_ALERT_EXIT_CODE="${HANG_CONFIG_VALUES[kBACKGROUND_ALERT_EXIT_CODE]}"
    if [ "$HANG_CONFIG_ALERT_EXIT_CODE" != 0 ] && [ "$HANG_CONFIG_ALERT_EXIT_CODE" != 3 ]; then
      visible_text "$HANG_CONFIG_ALERT_EXIT_CODE"
      hang_detector_config_reject "error: invalid value key=BACKGROUND_ALERT_EXIT_CODE value=$VISIBLE_TEXT path: $HANG_CONFIG_PATH" "hint: use 0 or 3"
      return 2
    fi
  fi
  for key in ${HANG_CONFIG_KEYS[@]+"${HANG_CONFIG_KEYS[@]}"}; do
    case "$key" in
      HANG_DB_CONN_REF | RAPID_HANG_DETECT_LIMIT_MINUTES | HANG_SCAN_WINDOW_HOURS | NOTIFY_COMMAND | BACKGROUND_ALERT_EXIT_CODE) ;;
      *)
        visible_text "$key"
        HANG_CONFIG_WARNINGS+=("warn: unknown key key=$VISIBLE_TEXT path: $HANG_CONFIG_PATH")
        ;;
    esac
  done
}

# 走査前の検査。hang-detector.env の守備範囲 → feature-flag.env → hang-detector.env のキー → 成果物ルートの順
# 引数: config_dir artifact_root
# 戻り値: 0 … 使える / 2 … 設定エラー(標準エラーに出した)
hang_detector_config_load() {
  local key
  # 任意のファイル。使えない値は、業務ジョブの起動側と同じく既定値で続ける(知らせるのは起動側と validate-config.sh)
  if env_file_load "$1/job-runtime.env" && [[ "${ENV_FILE_VALUES[kFOREGROUND_START_LIMIT_SEC]-}" =~ ^[1-9][0-9]{0,8}$ ]]; then
    HANG_CONFIG_FOREGROUND_START_LIMIT_SEC="${ENV_FILE_VALUES[kFOREGROUND_START_LIMIT_SEC]}"
  fi
  if ! env_file_load "$1/hang-detector.env"; then
    hang_detector_config_reject "${ENV_FILE_ERRORS[@]}"
    return 2
  fi
  HANG_CONFIG_PATH="$ENV_FILE_SHOWN"
  HANG_CONFIG_KEYS=(${ENV_FILE_KEYS[@]+"${ENV_FILE_KEYS[@]}"})
  for key in ${HANG_CONFIG_KEYS[@]+"${HANG_CONFIG_KEYS[@]}"}; do
    HANG_CONFIG_VALUES["k$key"]="${ENV_FILE_VALUES["k$key"]}"
  done
  hang_detector_config_load_mode "$1/feature-flag.env" || return 2
  hang_detector_config_check_keys || return 2
  if [ ! -d "$2" ]; then
    visible_text "$2"
    hang_detector_config_reject "error: artifact root not found path: $VISIBLE_TEXT"
    return 2
  fi
}
