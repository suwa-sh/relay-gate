#!/usr/bin/env bash
# domain: 比較ツール起動コマンドの引数の並び(argv)を組み立てる。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.compare_command_argv
# この層は I/O を持たない。シェルの記法は解釈しない(eval・引用符なしの展開を使わない)。
# 依存: domain/{rapid_run,execution_spec_reader}.sh
# shellcheck disable=SC2034,SC2153  # 結果のグローバル(ほかの層が読む・execution_spec_reader.sh が載せる)

COMPARE_COMMAND_ARGV=()

# 依頼の parameters(文字列の JSON 配列)を COMPARE_COMMAND_PARAMS に載せる
# 引数: parameters
# 戻り値: 0 … 読めた / 1 … 文字列の JSON 配列でない
COMPARE_COMMAND_PARAMS=()
compare_command_parse_params() {
  local LC_ALL=C index count
  COMPARE_COMMAND_PARAMS=()
  EXECUTION_SPEC_READ_TYPES=()
  EXECUTION_SPEC_READ_VALUES=()
  _EXECUTION_SPEC_READ_REST="$1"
  _execution_spec_read_value "" || return 1
  _execution_spec_read_skip_ws
  [ -z "$_EXECUTION_SPEC_READ_REST" ] || return 1
  execution_spec_read_get
  [ "$EXECUTION_SPEC_READ_TYPE" = a ] || return 1
  count="$EXECUTION_SPEC_READ_VALUE"
  for ((index = 0; index < count; index++)); do
    execution_spec_read_get "$index"
    [ "$EXECUTION_SPEC_READ_TYPE" = s ] || return 1
    COMPARE_COMMAND_PARAMS+=("$EXECUTION_SPEC_READ_VALUE")
  done
}

# 依頼の値の形式を検査し、設定の値から COMPARE_COMMAND_ARGV を組み立てる
# 引数: 設定の値 run_id job_id parameters blue_exit_code green_exit_code
# 戻り値: 0 … 組み立てた / 1 … 形式に合わない値がある(COMPARE_COMMAND_INVALID_FIELD にその名前)
COMPARE_COMMAND_INVALID_FIELD=""
compare_command_build() {
  local argument
  local -a words=()
  COMPARE_COMMAND_ARGV=()
  COMPARE_COMMAND_INVALID_FIELD=""
  if ! rapid_run_is_job_id "$3"; then
    COMPARE_COMMAND_INVALID_FIELD=job_id
  elif ! rapid_run_is_run_id "$2"; then
    COMPARE_COMMAND_INVALID_FIELD=run_id
  elif ! compare_command_parse_params "$4"; then
    COMPARE_COMMAND_INVALID_FIELD=parameters
  fi
  [ -z "$COMPARE_COMMAND_INVALID_FIELD" ] || return 1
  IFS=$' \t' read -r -a words <<<"$1"
  for argument in ${words[@]+"${words[@]}"}; do
    if [ "$argument" = "{params}" ]; then
      COMPARE_COMMAND_ARGV+=(${COMPARE_COMMAND_PARAMS[@]+"${COMPARE_COMMAND_PARAMS[@]}"})
      continue
    fi
    # 置き換える値はどれも { を含まないので、置き換えた結果をもう一度置き換えることはない
    argument="${argument//"{job_id}"/"$3"}"
    argument="${argument//"{run_id}"/"$2"}"
    argument="${argument//"{blue_exit_code}"/"$5"}"
    COMPARE_COMMAND_ARGV+=("${argument//"{green_exit_code}"/"$6"}")
  done
}
