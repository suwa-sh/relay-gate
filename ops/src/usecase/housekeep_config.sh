#!/usr/bin/env bash
# usecase: ハウスキープの設定(housekeep.env / feature-flag.env / final-crosscheck.env)の読み取りと、走査前の検査。
# 仕様: _cross-cutting/api/cli-command-contract.yaml commands[housekeep.sh] processing_order の手順 0・
#       shared_rules.housekeep_rules.db_requirement・config_files の housekeep.env
# 最初の違反だけを標準エラーに出す(FINAL_DB_CONN_REF は有無だけを見て、値を出さない)。
# 依存: domain(visible_text)、repository(env_file)、usecase(command_config)
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

HOUSEKEEP_CONFIG_RETENTION_DAYS=90
# 空なら管理 DB に接続しない
HOUSEKEEP_CONFIG_DB_CONN_REF=""

# 引数: config_dir
# 戻り値: 0 … 確報クロスチェックを使わない設置 / 2 … 使う設置(接続参照名が必須)・設定ファイルの誤り
housekeep_config_check_final() {
  if [ ! -e "$1/final-crosscheck.env" ] && [ ! -L "$1/final-crosscheck.env" ]; then
    return 0
  fi
  if ! env_file_load "$1/final-crosscheck.env"; then
    command_reject "${ENV_FILE_ERRORS[@]}"
    return 2
  fi
  [ -z "${ENV_FILE_VALUES[kFINAL_DB_CONN_REF]-}" ] || return 2
}

# 引数: config_dir artifact_root
# 戻り値: 0 … 使える / 2 … 設定エラー(標準エラーに出した)
housekeep_config_load() {
  local path key required=false
  local -a warnings=()
  if ! env_file_load "$1/housekeep.env"; then
    command_reject "${ENV_FILE_ERRORS[@]}"
    return 2
  fi
  path="$ENV_FILE_SHOWN"
  if [ -n "${ENV_FILE_VALUES[kHOUSEKEEP_RETENTION_DAYS]+x}" ]; then
    HOUSEKEEP_CONFIG_RETENTION_DAYS="${ENV_FILE_VALUES[kHOUSEKEEP_RETENTION_DAYS]}"
    command_config_check_positive HOUSEKEEP_RETENTION_DAYS "$HOUSEKEEP_CONFIG_RETENTION_DAYS" "$path" || return 2
  fi
  HOUSEKEEP_CONFIG_DB_CONN_REF="${ENV_FILE_VALUES[kHOUSEKEEP_DB_CONN_REF]-}"
  for key in ${ENV_FILE_KEYS[@]+"${ENV_FILE_KEYS[@]}"}; do
    if [ "$key" != HOUSEKEEP_RETENTION_DAYS ] && [ "$key" != HOUSEKEEP_DB_CONN_REF ]; then
      visible_text "$key"
      warnings+=("warn: unknown key key=$VISIBLE_TEXT path: $path")
    fi
  done
  command_config_load_mode "$1/feature-flag.env" || return 2
  if [ -z "$HOUSEKEEP_CONFIG_DB_CONN_REF" ]; then
    if [ "$COMMAND_CONFIG_MODE" != off ]; then
      required=true
    elif ! housekeep_config_check_final "$1"; then
      [ "${#ENV_FILE_ERRORS[@]}" -eq 0 ] || return 2
      required=true
    fi
  fi
  if [ "$required" = true ]; then
    command_reject "error: option required option=HOUSEKEEP_DB_CONN_REF path: $path"
    return 2
  fi
  command_config_check_artifact_root "$2" || return 2
  for key in ${warnings[@]+"${warnings[@]}"}; do
    command_report "$EXECUTION_LOG_NO_RUN_ID" "$key"
  done
}
