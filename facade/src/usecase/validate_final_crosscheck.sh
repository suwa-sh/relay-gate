#!/usr/bin/env bash
# usecase: ValidateFinalCrosscheckCommand(validate-config.sh --final-crosscheck の本体。読み取り専用)。
# 検査するのは FINAL_COMPARE_COMMAND のコマンド部分だけ(プレースホルダは無い)。ほかのキーの値は、使うコマンドが起動時に検査する。
# 仕様: docs/specs/latest/クロスチェック業務/確報クロスチェックフロー/比較ツールで日次全量比較を実行して結果を保存する/tier-final-crosscheck.md
#       「validate-config.sh --final-crosscheck(確報の起動コマンドの検証)」
# 依存: domain/{cli_field,launch_command}.sh, repository/rapid_crosscheck_env.sh, usecase/validate_rapid_crosscheck.sh(env 形式に共通の検査の段)
# 戻り値: 0 … 違反 0 件 / 2 … 検証違反 / 6 … 検証器の内部障害

VALIDATE_FINAL_CROSSCHECK_COMMAND_KEY="FINAL_COMPARE_COMMAND"

validate_final_crosscheck_is_known_key() {
  case "$1" in
    FINAL_DB_CONN_REF | FINAL_COMPARE_COMMAND | FINAL_POLL_INTERVAL_SEC | FINAL_POLL_LIMIT_SEC | FINAL_WAIT_BACKGROUND_LIMIT_SEC | FINAL_LEASE_MINUTES | FINAL_WORKER_POLL_INTERVAL_SEC) return 0 ;;
  esac
  return 1
}

# 引数: path command_path violations(0 なら valid)
validate_final_crosscheck_print() {
  cli_field_line config final-crosscheck
  cli_path_field_line path "$1"
  cli_path_field_line command_path "$2"
  if [ "$3" -eq 0 ]; then
    cli_field_line status valid
    return 0
  fi
  cli_field_line status invalid
  cli_field_line violations "$3"
}

# 引数: path verbose(true|false)
validate_final_crosscheck_command() {
  local path="$1" verbose="$2" shown_path status=0 key="k:$VALIDATE_FINAL_CROSSCHECK_COMMAND_KEY" present=false
  cli_field_safe_text "$path"
  shown_path="$CLI_FIELD_SAFE_TEXT"
  validate_rapid_crosscheck_load_input "$path" "$shown_path" || status=$?
  if [ "$status" -ne 0 ]; then
    if [ -n "$VALIDATE_RAPID_CROSSCHECK_STOPPED_VIOLATIONS" ]; then
      validate_final_crosscheck_print "$path" "-" "$VALIDATE_RAPID_CROSSCHECK_STOPPED_VIOLATIONS"
    fi
    return "$status"
  fi
  validate_rapid_crosscheck_print_notices validate_final_crosscheck_is_known_key "$verbose" "$shown_path"
  if [ -n "${RAPID_CROSSCHECK_ENV_VALUES["$key"]+x}" ]; then
    present=true
  fi
  launch_command_path_rules "$VALIDATE_FINAL_CROSSCHECK_COMMAND_KEY" "$present" "${RAPID_CROSSCHECK_ENV_VALUES["$key"]-}" "$shown_path" || true
  if [ "$LAUNCH_COMMAND_VIOLATIONS" -gt 0 ]; then
    printf '%s\n' "${LAUNCH_COMMAND_REPORT_LINES[@]}" >&2
    status=2
  fi
  validate_final_crosscheck_print "$path" "$LAUNCH_COMMAND_PATH" "$LAUNCH_COMMAND_VIOLATIONS"
  return "$status"
}
