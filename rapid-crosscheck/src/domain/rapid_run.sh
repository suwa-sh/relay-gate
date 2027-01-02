#!/usr/bin/env bash
# domain: run_id・JOB_ID・終了コードの形式と、終了コードから決まる状態。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.run_id・shared_rules.compare_tool_exit_code
# この層は I/O を持たない。

# 引数: value
rapid_run_is_run_id() {
  local LC_ALL=C
  [[ "$1" =~ ^[0-9]{8}T[0-9]{6}-[A-Za-z0-9_-]+-[0-9a-f]{8}$ ]]
}

# 引数: value
rapid_run_is_job_id() {
  local LC_ALL=C
  [[ "$1" =~ ^[A-Za-z0-9_-]+$ ]]
}

# 引数: value
rapid_run_is_exit_code() {
  local LC_ALL=C
  [[ "$1" =~ ^[0-9]{1,3}$ ]] && [ $((10#$1)) -le 255 ]
}

# 結果は RAPID_RUN_STATUS(0 = SUCCEEDED、非 0 = FAILED)
# 引数: exit_code
RAPID_RUN_STATUS=""
rapid_run_status() {
  if [ $((10#$1)) -eq 0 ]; then
    RAPID_RUN_STATUS=SUCCEEDED
  else
    # shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
    RAPID_RUN_STATUS=FAILED
  fi
}
