#!/usr/bin/env bash
# repository: JobRuntimeConfig(時間の上限と検証側の順番の設定 job-runtime.env。任意のファイル)。
# 仕様: _cross-cutting/api/cli-command-contract.yaml config_files の job-runtime.env
#   ファイルが無い・キーが無いときは既定値。読めない・値が不正なときは、警告を控えて既定値で続ける(本番を止めない)。
# 警告の行は JOB_RUNTIME_CONFIG_WARNINGS に載せる(facade と runner は標準エラーを汚さないため、呼び出し元が実行ログに出す)。

# 値(秒)
JOB_RUNTIME_STOP_TIMEOUT_SEC=60
JOB_RUNTIME_FOREGROUND_START_LIMIT_SEC=300
JOB_RUNTIME_COMPLETION_NOTICE_LIMIT_SEC=30
JOB_RUNTIME_BACKGROUND_WAIT_LIMIT_SEC=604800
# 検証側の順番(observed … 本番の実績の順 / off … 待たない)
JOB_RUNTIME_BACKGROUND_ORDER=observed
# 警告の本文(`warn: ` を除いたもの)
JOB_RUNTIME_CONFIG_WARNINGS=()

# job-runtime.env を読む。値は正の整数(9 桁まで)。BACKGROUND_ORDER だけは observed か off。同じキーが 2 行以上あれば、最初の正しい値も使わず既定値にする
# 引数: path
job_runtime_config_load() {
  local path="$1" line key value text shown pattern
  local -A seen=()
  # shellcheck disable=SC2034  # ほかの層が読む
  JOB_RUNTIME_STOP_TIMEOUT_SEC=60
  # shellcheck disable=SC2034  # ほかの層が読む
  JOB_RUNTIME_FOREGROUND_START_LIMIT_SEC=300
  # shellcheck disable=SC2034  # ほかの層が読む
  JOB_RUNTIME_COMPLETION_NOTICE_LIMIT_SEC=30
  # shellcheck disable=SC2034  # ほかの層が読む
  JOB_RUNTIME_BACKGROUND_WAIT_LIMIT_SEC=604800
  # shellcheck disable=SC2034  # ほかの層が読む
  JOB_RUNTIME_BACKGROUND_ORDER=observed
  JOB_RUNTIME_CONFIG_WARNINGS=()
  if [ ! -e "$path" ]; then
    return 0
  fi
  cli_field_safe_text "$path"
  shown="$CLI_FIELD_SAFE_TEXT"
  if [ ! -f "$path" ] || ! { text="$(<"$path")"; } 2>/dev/null; then
    JOB_RUNTIME_CONFIG_WARNINGS+=("config file is not readable path: $shown")
    return 0
  fi
  while IFS= read -r line; do
    line="${line#"${line%%[!$' \t']*}"}"
    if [ -z "$line" ] || [ "${line:0:1}" = "#" ] || [[ "$line" != *=* ]]; then
      continue
    fi
    key="${line%%=*}"
    key="${key%"${key##*[!$' \t']}"}"
    value="${line#*=}"
    value="${value#"${value%%[!$' \t']*}"}"
    value="${value%"${value##*[!$' \t']}"}"
    value="${value#[\"\']}"
    value="${value%[\"\']}"
    case "$key" in
      STOP_TIMEOUT_SEC | FOREGROUND_START_LIMIT_SEC | COMPLETION_NOTICE_LIMIT_SEC | BACKGROUND_WAIT_LIMIT_SEC) pattern='^[1-9][0-9]{0,8}$' ;;
      BACKGROUND_ORDER) pattern='^(observed|off)$' ;;
      *)
        cli_field_safe_text "$key"
        JOB_RUNTIME_CONFIG_WARNINGS+=("unknown key key=$CLI_FIELD_SAFE_TEXT path: $shown")
        continue
        ;;
    esac
    if [ -n "${seen[$key]+x}" ]; then
      JOB_RUNTIME_CONFIG_WARNINGS+=("duplicate key key=$key path: $shown")
      seen[$key]=duplicate
      continue
    fi
    if [[ ! "$value" =~ $pattern ]]; then
      cli_field_safe_text "$value"
      JOB_RUNTIME_CONFIG_WARNINGS+=("invalid value key=$key value=${CLI_FIELD_SAFE_TEXT:--} path: $shown")
      seen[$key]=invalid
      continue
    fi
    seen[$key]="$value"
  done <<<"$text"
  for key in ${seen[@]+"${!seen[@]}"}; do
    if [ "${seen[$key]}" != duplicate ] && [ "${seen[$key]}" != invalid ]; then
      printf -v "JOB_RUNTIME_$key" '%s' "${seen[$key]}"
    fi
  done
}
