#!/usr/bin/env bash
# repository: env 形式の設定ファイルの読み取りと、入力の守備範囲の検査。
# 仕様: _cross-cutting/api/cli-command-contract.yaml config_input_rules.env_files
# 中身をシェルとして読み込まない。違反の行は ENV_FILE_ERRORS に載せる(この層はメッセージを出さない)。
# 依存: domain/visible_text.sh
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# env_file_load の結果。キーは出現順、値の添字は `k<キー>`
ENV_FILE_KEYS=()
declare -gA ENV_FILE_VALUES=()
ENV_FILE_ERRORS=()
# 出力に使うパス
ENV_FILE_SHOWN=""

# UTF-8 として正しい 1 文字(RFC 3629 の範囲。過長形式・サロゲートを含まない)
ENV_FILE_UTF8='[\x00-\x7f]|[\xc2-\xdf][\x80-\xbf]|\xe0[\xa0-\xbf][\x80-\xbf]|[\xe1-\xec\xee\xef][\x80-\xbf]{2}|\xed[\x80-\x9f][\x80-\xbf]'
ENV_FILE_UTF8+='|\xf0[\x90-\xbf][\x80-\xbf]{2}|[\xf1-\xf3][\x80-\xbf]{3}|\xf4[\x80-\x8f][\x80-\xbf]{2}'

# 行ごとの違反を ENV_FILE_ERRORS に足す
# 引数: 文言 行番号...
env_file_add_errors() {
  local message="$1" number
  shift
  for number in "$@"; do
    ENV_FILE_ERRORS+=("error: $message line=$number path: $ENV_FILE_SHOWN")
  done
}

# 引数: path
# 戻り値: 0 … 読めた / 1 … 不在・読めない・守備範囲の違反(ENV_FILE_ERRORS)
env_file_load() {
  local LC_ALL=C text line key value number=0
  local -a nul=() encoding=() carriage=() invalid=()
  local -A lines=()
  ENV_FILE_KEYS=()
  ENV_FILE_VALUES=()
  ENV_FILE_ERRORS=()
  visible_text "$1"
  ENV_FILE_SHOWN="$VISIBLE_TEXT"
  if [ ! -e "$1" ]; then
    ENV_FILE_ERRORS=("error: config file not found path: $ENV_FILE_SHOWN")
    return 1
  fi
  if [ ! -f "$1" ] || [ ! -r "$1" ]; then
    ENV_FILE_ERRORS=("error: config file is not readable path: $ENV_FILE_SHOWN")
    return 1
  fi
  mapfile -t nul < <(LC_ALL=C grep -naP '\x00' "$1" | cut -d: -f1)
  env_file_add_errors "nul byte is not allowed" ${nul[@]+"${nul[@]}"}
  [ "${#ENV_FILE_ERRORS[@]}" -eq 0 ] || return 1
  mapfile -t encoding < <(LC_ALL=C grep -navxP "(?:$ENV_FILE_UTF8)*+" "$1" | cut -d: -f1)
  env_file_add_errors "encoding is not utf-8" ${encoding[@]+"${encoding[@]}"}
  [ "${#ENV_FILE_ERRORS[@]}" -eq 0 ] || return 1
  text="$(<"$1")"
  while IFS= read -r line; do
    number=$((number + 1))
    if [[ "$line" == *$'\r'* ]]; then
      carriage+=("$number")
    fi
    if [ -z "$line" ] || [[ "$line" =~ ^[$' \t']*# ]]; then
      continue
    fi
    key="${line%%=*}"
    key="${key#"${key%%[!$' \t']*}"}"
    key="${key%"${key##*[!$' \t']}"}"
    if [[ "$line" != *=* ]] || [ -z "$key" ]; then
      invalid+=("$number")
      continue
    fi
    if [ -z "${lines["k$key"]-}" ]; then
      ENV_FILE_KEYS+=("$key")
    fi
    lines["k$key"]+="${lines["k$key"]:+,}$number"
    value="${line#*=}"
    value="${value#"${value%%[!$' \t']*}"}"
    value="${value%"${value##*[!$' \t']}"}"
    value="${value#[\"\']}"
    ENV_FILE_VALUES["k$key"]="${value%[\"\']}"
  done <<<"$text"
  if [[ "$text" == $'\xef\xbb\xbf'* ]]; then
    env_file_add_errors "byte order mark is not allowed" 1
    return 1
  fi
  if [ "${#carriage[@]}" -gt 0 ]; then
    env_file_add_errors "carriage return is not allowed" "${carriage[@]}"
    ENV_FILE_ERRORS+=("hint: use LF line endings")
    return 1
  fi
  env_file_add_errors "invalid line" ${invalid[@]+"${invalid[@]}"}
  [ "${#ENV_FILE_ERRORS[@]}" -eq 0 ] || return 1
  for key in ${ENV_FILE_KEYS[@]+"${ENV_FILE_KEYS[@]}"}; do
    if [[ "${lines["k$key"]}" == *,* ]]; then
      visible_text "$key"
      ENV_FILE_ERRORS+=("error: duplicate key key=$VISIBLE_TEXT lines=${lines["k$key"]} path: $ENV_FILE_SHOWN")
    fi
  done
  [ "${#ENV_FILE_ERRORS[@]}" -eq 0 ]
}
