#!/usr/bin/env bash
# usecase: 確報クロスチェックの設定(final-crosscheck.env)の読み取り。
# 仕様: _cross-cutting/api/cli-command-contract.yaml config_files の final-crosscheck.env(note の検査の順)
# 使わないキーと未知のキーは検査しない。認証情報の値は扱わない(参照名だけ)。
# 依存: domain(visible_text)、repository(env_file)、usecase(command_config)

# 管理 DB の 1 回の処理を打ち切る秒数(仮置き)
# shellcheck disable=SC2034  # ほかの usecase が読む
FINAL_CONFIG_DB_LIMIT_SEC=30
# 管理 DB の接続の参照名と、出力に使う表記
FINAL_CONFIG_CONN_REF=""
FINAL_CONFIG_SHOWN_CONN_REF=""

# 引数: config_dir 必須のキー...(FINAL_DB_CONN_REF を含める)
# 戻り値: 0 / 2 … 設定エラー(標準エラーに出した)
final_config_load() {
  local key
  if ! env_file_load "$1/final-crosscheck.env"; then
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
  # shellcheck disable=SC2034  # ほかの usecase が読む
  FINAL_CONFIG_CONN_REF="${ENV_FILE_VALUES[kFINAL_DB_CONN_REF]}"
  visible_text "$FINAL_CONFIG_CONN_REF"
  # shellcheck disable=SC2034  # ほかの usecase が読む
  FINAL_CONFIG_SHOWN_CONN_REF="$VISIBLE_TEXT"
}

# 正の整数のキーがあれば、検査して変数に載せる(無ければ変数は既定値のまま)
# 引数: key 変数の名前
final_config_positive() {
  if [ -n "${ENV_FILE_VALUES["k$1"]+x}" ]; then
    command_config_check_positive "$1" "${ENV_FILE_VALUES["k$1"]}" "$ENV_FILE_SHOWN" || return 2
    printf -v "$2" '%s' "${ENV_FILE_VALUES["k$1"]}"
  fi
}
