#!/usr/bin/env bash
# domain: 確報比較依頼の識別子・終わった状態・終了コードから決まる状態。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.final_crosscheck_id・compare_tool_exit_code・state_codes
# この層は I/O を持たない。
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 結果は FINAL_CROSSCHECK_ID
# 引数: 日時(ローカルの yyyymmddThhmmss) 8 桁の 16 進数
# 戻り値: 1 … 16 進数の形が違う
FINAL_CROSSCHECK_ID=""
final_crosscheck_build_id() {
  local LC_ALL=C
  [[ "$2" =~ ^[0-9a-f]{8}$ ]] || return 1
  FINAL_CROSSCHECK_ID="$1-final-$2"
}

# 引数: status
final_crosscheck_is_terminal() {
  case "$1" in
    SUCCEEDED | FAILED | ABORTED) return 0 ;;
  esac
  return 1
}

# 結果は FINAL_CROSSCHECK_STATUS(0 = SUCCEEDED、非 0 = FAILED)
# 引数: exit_code
FINAL_CROSSCHECK_STATUS=""
final_crosscheck_status() {
  FINAL_CROSSCHECK_STATUS=FAILED
  if [ "$1" -eq 0 ]; then
    FINAL_CROSSCHECK_STATUS=SUCCEEDED
  fi
}

# そのまま終了コードにできる値か
# 引数: value
final_crosscheck_is_exit_code() {
  local LC_ALL=C
  [[ "$1" =~ ^[0-9]{1,3}$ ]] && [ $((10#$1)) -le 255 ]
}
