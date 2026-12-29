#!/usr/bin/env bash
# usecase: 定期起動のコマンド(hang-detector.sh / housekeep.sh)が共有する、行の出力と走査前の検査。
# 仕様: _cross-cutting/api/cli-command-contract.yaml conventions.output_format・config_files の feature-flag.env(reader_scope)・
#       shared_rules.artifact_root_entries.missing_root
# 依存: domain(visible_text)、repository(env_file)、gateway(execution_log)
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 行を標準エラーと実行ログに出す(行は `error: ...` / `warn: ...` / `hint: ...`)
# 引数: run_id line
command_report() {
  printf '%s\n' "$2" >&2
  case "$2" in
    "error: "*) execution_log_write "$1" ERROR "${2#error: }" ;;
    "warn: "*) execution_log_write "$1" WARN "${2#warn: }" ;;
  esac
}

# 走査前の誤りの行を出す
# 引数: line...
# 戻り値: 2(入力・設定エラーの終了コード)
command_reject() {
  local line
  for line in "$@"; do
    command_report "$EXECUTION_LOG_NO_RUN_ID" "$line"
  done
  return 2
}

# 正の整数の値か
# 引数: key value path(出力に使う表記)
command_config_check_positive() {
  if [[ ! "$2" =~ ^[1-9][0-9]{0,8}$ ]]; then
    visible_text "$2"
    command_reject "error: invalid value key=$1 value=$VISIBLE_TEXT path: $3" "hint: use a positive integer"
  fi
}

# feature-flag.env の RAPID_CROSSCHECK_MODE を COMMAND_CONFIG_MODE に載せる(ほかのキーは検査しない)
# 引数: path
COMMAND_CONFIG_MODE=""
command_config_load_mode() {
  if ! env_file_load "$1"; then
    command_reject "${ENV_FILE_ERRORS[@]}"
    return 2
  fi
  COMMAND_CONFIG_MODE="${ENV_FILE_VALUES[kRAPID_CROSSCHECK_MODE]-}"
  case "$COMMAND_CONFIG_MODE" in
    foreground | background | off) ;;
    "") command_reject "error: option required option=RAPID_CROSSCHECK_MODE path: $ENV_FILE_SHOWN" ;;
    *)
      visible_text "$COMMAND_CONFIG_MODE"
      command_reject "error: invalid value key=RAPID_CROSSCHECK_MODE value=$VISIBLE_TEXT" "hint: use foreground, background or off"
      ;;
  esac
}

# 引数: artifact_root
command_config_check_artifact_root() {
  if [ ! -d "$1" ]; then
    visible_text "$1"
    command_reject "error: artifact root not found path: $VISIBLE_TEXT"
  fi
}
