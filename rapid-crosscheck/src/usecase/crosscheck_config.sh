#!/usr/bin/env bash
# usecase: 速報クロスチェック設定(rapid-crosscheck.env)の、管理 DB の接続に使う部分の読み取り。
# 仕様: _cross-cutting/api/cli-command-contract.yaml config_files の rapid-crosscheck.env(note の検査の順)
# 使わないキーと未知のキーは検査しない。認証情報の値は扱わない(参照名だけ)。
# 依存: domain(visible_text)、repository(env_file)、usecase(command_config)

CROSSCHECK_CONFIG_CONN_REF=""

# 引数: config_dir 必須のキー...(RAPID_DB_CONN_REF を含める)
# 戻り値: 0 … ENV_FILE_VALUES に値、CROSSCHECK_CONFIG_CONN_REF に参照名 / 2 … 設定エラー(標準エラーに出した)
crosscheck_config_load() {
  local key
  if ! env_file_load "$1/rapid-crosscheck.env"; then
    command_reject "${ENV_FILE_ERRORS[@]}"
    return 2
  fi
  shift
  for key in "$@"; do
    if [ -z "${ENV_FILE_VALUES["k$key"]-}" ]; then
      command_reject "error: option required option=$key path: $ENV_FILE_SHOWN"
      return 2
    fi
  done
  # shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
  CROSSCHECK_CONFIG_CONN_REF="${ENV_FILE_VALUES[kRAPID_DB_CONN_REF]}"
}
