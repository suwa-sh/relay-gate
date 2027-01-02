#!/usr/bin/env bash
# usecase: ValidateHousekeepCommand(validate-config.sh --housekeep の本体。読み取り専用)。
# 検査するのは保持日数 HOUSEKEEP_RETENTION_DAYS の形式だけ。HOUSEKEEP_DB_CONN_REF の要否は housekeep.sh が起動時に検査する。
# 仕様: docs/specs/latest/ハウスキープ業務/ハウスキープフロー/保持日数を過ぎた終了済みの実行と確報比較依頼を判定する/tier-facade.md
# 依存: domain/cli_field.sh, repository/rapid_crosscheck_env.sh, usecase/validate_rapid_crosscheck.sh(env 形式に共通の検査の段)
# 戻り値: 0 … 違反 0 件 / 2 … 検証違反 / 6 … 検証器の内部障害

VALIDATE_HOUSEKEEP_DEFAULT_RETENTION_DAYS=90

validate_housekeep_is_known_key() {
  [ "$1" = HOUSEKEEP_RETENTION_DAYS ] || [ "$1" = HOUSEKEEP_DB_CONN_REF ]
}

# 引数: path retention_days violations(0 なら valid)
validate_housekeep_print() {
  cli_field_line config housekeep
  cli_path_field_line path "$1"
  cli_field_line retention_days "$2"
  if [ "$3" -eq 0 ]; then
    cli_field_line status valid
    return 0
  fi
  cli_field_line status invalid
  cli_field_line violations "$3"
}

# 引数: path verbose(true|false)
validate_housekeep_command() {
  local path="$1" verbose="$2" shown_path status=0 value
  cli_field_safe_text "$path"
  shown_path="$CLI_FIELD_SAFE_TEXT"
  validate_rapid_crosscheck_load_input "$path" "$shown_path" || status=$?
  if [ "$status" -ne 0 ]; then
    if [ -n "$VALIDATE_RAPID_CROSSCHECK_STOPPED_VIOLATIONS" ]; then
      validate_housekeep_print "$path" "-" "$VALIDATE_RAPID_CROSSCHECK_STOPPED_VIOLATIONS"
    fi
    return "$status"
  fi
  validate_rapid_crosscheck_print_notices validate_housekeep_is_known_key "$verbose" "$shown_path"
  value="${RAPID_CROSSCHECK_ENV_VALUES["k:HOUSEKEEP_RETENTION_DAYS"]-$VALIDATE_HOUSEKEEP_DEFAULT_RETENTION_DAYS}"
  if [[ ! "$value" =~ ^[1-9][0-9]{0,8}$ ]]; then
    cli_field_safe_text "$value"
    printf '%s\n' "error: invalid value key=HOUSEKEEP_RETENTION_DAYS value=$CLI_FIELD_SAFE_TEXT path: $shown_path" "hint: use a positive integer" >&2
    validate_housekeep_print "$path" "-" 1
    return 2
  fi
  validate_housekeep_print "$path" "$value" 0
}
