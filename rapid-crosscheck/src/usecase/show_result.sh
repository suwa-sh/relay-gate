#!/usr/bin/env bash
# usecase: 速報比較の結果を run_id で読む。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報比較結果を参照する/tier-rapid-crosscheck.md
# 依存: repository(rapid_request_repo)、gateway(rdb_client)、usecase(command_config / crosscheck_config)

# 管理 DB の応答を待つ上限(仮置き)
SHOW_RESULT_DB_LIMIT_SEC=30

# 引数: run_id with_output(true|false)
# 戻り値: 0 … 標準出力に出した / 3 … 依頼が無い / 6 … 管理 DB の失敗
show_result() {
  local status=0
  rdb_client_begin_limit "$SHOW_RESULT_DB_LIMIT_SEC"
  rapid_request_repo_show "$CROSSCHECK_CONFIG_CONN_REF" "$1" "$2" || status=$?
  if [ "$status" -eq "$RDB_CLIENT_STATUS_NO_ROWS" ]; then
    command_report "$1" "error: rapid crosscheck request not found run_id=$1"
    command_report "$1" "hint: check run_id in facade artifact dir or run-lineage.sh --run-id $1"
    return 3
  elif [ "$status" -ne 0 ]; then
    command_report "$1" "error: management db query failed run_id=$1"
    return 6
  fi
  printf '%s\n' "$RAPID_REQUEST_REPO_LINES"
}
