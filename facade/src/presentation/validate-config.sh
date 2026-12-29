#!/usr/bin/env bash
# presentation: validate-config.sh(ValidateConfigRequest)。
# 書式: validate-config.sh (--feature-flag <path> | --job-map <path> | --rapid-crosscheck <path> | --final-crosscheck <path> | --housekeep <path>) [--verbose] [--help]
# 仕様: _cross-cutting/api/cli-command-contract.yaml commands[validate-config.sh](検証種別オプションはちょうど 1 つ)、
#       _cross-cutting/ux-ui/ui-design.md 共通オプション(`--key value` 形式 / 未知オプションは終了コード 2 / --help)
# 終了コード: 0 検証 OK / 2 引数不正・ファイルなし・検証違反(入力の守備範囲の違反を含む)/ 6 実行エラー
#             (runner --help 問い合わせの準備失敗。契約 runner_help_probe.preparation_failure。--job-map の入力の複製の失敗と
#             補助コマンド tr / sed / sort の失敗。契約 config_input_rules.internal_failure。1 は set -e の予期しない終了として区別する)
# 検証種別ごとの usecase は `validate_config_<kind>` 関数へ委譲する(--feature-flag は UC「feature flag を設定する」、
# --job-map は UC「slot ごとのジョブマップを定義する」、--rapid-crosscheck は UC「クロスチェックのジョブマップと比較定義を定義する」。
# --housekeep は UC「保持日数を過ぎた終了済みの実行と確報比較依頼を判定する」、
# --final-crosscheck は UC「比較ツールで日次全量比較を実行して結果を保存する」が追加する)。
# 全検証種別を facade ティア自身の関数で検証し、他ティアのシェルファイルを source しない(arch CTR-007)
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

VALIDATE_CONFIG_SCRIPT_NAME="validate-config.sh"
VALIDATE_CONFIG_SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# RELAY_GATE_HOME の既定はスクリプト自身のディレクトリ(bin/ の wrapper から起動される場合は wrapper が設定する)
RELAY_GATE_HOME="${RELAY_GATE_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$RELAY_GATE_HOME/config}"
export RELAY_GATE_HOME RELAY_GATE_CONFIG_DIR

# shellcheck source=../domain/feature_flag.sh
source "$VALIDATE_CONFIG_SRC_DIR/domain/feature_flag.sh"
# shellcheck source=../domain/cli_field.sh
source "$VALIDATE_CONFIG_SRC_DIR/domain/cli_field.sh"
# shellcheck source=../repository/feature_flag_config.sh
source "$VALIDATE_CONFIG_SRC_DIR/repository/feature_flag_config.sh"
# shellcheck source=../gateway/runner_probe.sh
source "$VALIDATE_CONFIG_SRC_DIR/gateway/runner_probe.sh"
# shellcheck source=../usecase/validate_feature_flag.sh
source "$VALIDATE_CONFIG_SRC_DIR/usecase/validate_feature_flag.sh"
# shellcheck source=../domain/job_map.sh
source "$VALIDATE_CONFIG_SRC_DIR/domain/job_map.sh"
# shellcheck source=../repository/job_map_repo.sh
source "$VALIDATE_CONFIG_SRC_DIR/repository/job_map_repo.sh"
# shellcheck source=../usecase/validate_job_map.sh
source "$VALIDATE_CONFIG_SRC_DIR/usecase/validate_job_map.sh"

# shellcheck source=../domain/launch_command.sh
source "$VALIDATE_CONFIG_SRC_DIR/domain/launch_command.sh"
# shellcheck source=../repository/rapid_crosscheck_env.sh
source "$VALIDATE_CONFIG_SRC_DIR/repository/rapid_crosscheck_env.sh"
# shellcheck source=../usecase/validate_rapid_crosscheck.sh
source "$VALIDATE_CONFIG_SRC_DIR/usecase/validate_rapid_crosscheck.sh"
# shellcheck source=../usecase/validate_final_crosscheck.sh
source "$VALIDATE_CONFIG_SRC_DIR/usecase/validate_final_crosscheck.sh"
# shellcheck source=../usecase/validate_housekeep.sh
source "$VALIDATE_CONFIG_SRC_DIR/usecase/validate_housekeep.sh"

VALIDATE_CONFIG_KIND_OPTIONS="--feature-flag|--job-map|--rapid-crosscheck|--final-crosscheck|--housekeep"

validate_config_usage() {
  cat <<USAGE
usage: $VALIDATE_CONFIG_SCRIPT_NAME (--feature-flag <path> | --job-map <path> | --rapid-crosscheck <path> | --final-crosscheck <path> | --housekeep <path>) [--verbose] [--help]

options:
  --feature-flag <path>         validate a feature flag env file (exactly one validation option is required)
  --job-map <path>              validate a slot job map CSV
  --rapid-crosscheck <path>     validate a rapid crosscheck env file (RAPID_COMPARE_COMMAND)
  --final-crosscheck <path>     validate a final crosscheck env file (FINAL_COMPARE_COMMAND)
  --housekeep <path>            validate a housekeep env file (HOUSEKEEP_RETENTION_DAYS)
  --verbose                     print info: lines to stderr
  --help                        print this usage and exit 0

exit codes:
  0  validation ok
  2  invalid arguments / config file not found / validation error
  6  execution error (runner --help probe could not be prepared / internal command failed)
USAGE
}

# --feature-flag の usecase 委譲(本 UC「feature flag を設定する」)
validate_config_feature_flag() {
  local path="$1" verbose="$2"
  validate_feature_flag_query "$path" "$RELAY_GATE_CONFIG_DIR" "$verbose"
}

# --job-map の usecase 委譲(UC「slot ごとのジョブマップを定義する」。slot はファイル名から推定しない)
validate_config_job_map() {
  local path="$1" verbose="$2"
  validate_job_map_query "$path" "$verbose"
}

# --rapid-crosscheck の usecase 委譲(UC「クロスチェックのジョブマップと比較定義を定義する」)
validate_config_rapid_crosscheck() {
  local path="$1" verbose="$2"
  validate_rapid_crosscheck_command "$path" "$verbose"
}

# --final-crosscheck の usecase 委譲(UC「比較ツールで日次全量比較を実行して結果を保存する」)
validate_config_final_crosscheck() {
  local path="$1" verbose="$2"
  validate_final_crosscheck_command "$path" "$verbose"
}

# --housekeep の usecase 委譲(UC「保持日数を過ぎた終了済みの実行と確報比較依頼を判定する」)
validate_config_housekeep() {
  local path="$1" verbose="$2"
  validate_housekeep_command "$path" "$verbose"
}

validate_config_main() {
  local kinds=() kind="" path="" verbose=false
  while [ $# -gt 0 ]; do
    case "$1" in
      --help)
        validate_config_usage
        return 0
        ;;
      --verbose)
        verbose=true
        shift
        ;;
      --feature-flag | --job-map | --rapid-crosscheck | --final-crosscheck | --housekeep)
        if [ $# -lt 2 ] || [[ "$2" == --* ]]; then
          printf '%s\n' "error: option required option=$1" >&2
          return 2
        fi
        kinds+=("$1")
        kind="${1#--}"
        path="$2"
        shift 2
        ;;
      --*)
        # 引数は任意のバイト列(表示用に制御文字を可視表記にする。ANSI を出さず 1 行 1 事実を保つ)
        cli_field_safe_text "$1"
        printf '%s\n' "error: unknown option option=$CLI_FIELD_SAFE_TEXT" >&2
        return 2
        ;;
      *)
        cli_field_safe_text "$1"
        printf '%s\n' "error: unexpected argument value=$CLI_FIELD_SAFE_TEXT" >&2
        return 2
        ;;
    esac
  done

  # 検証種別オプションはちょうど 1 つ(0 個・2 個以上は終了コード 2)
  if [ "${#kinds[@]}" -eq 0 ]; then
    printf '%s\n' "error: option required option=$VALIDATE_CONFIG_KIND_OPTIONS" >&2
    printf '%s\n' "hint: specify exactly one validation option" >&2
    return 2
  fi
  if [ "${#kinds[@]}" -gt 1 ]; then
    local joined
    joined="$(
      IFS=,
      printf '%s\n' "${kinds[*]}"
    )"
    printf '%s\n' "error: options are exclusive options=$joined" >&2
    printf '%s\n' "hint: specify exactly one validation option" >&2
    return 2
  fi

  "validate_config_${kind//-/_}" "$path" "$verbose"
}

validate_config_main "$@"
