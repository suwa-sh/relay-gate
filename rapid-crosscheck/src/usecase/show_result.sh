#!/usr/bin/env bash
# usecase: 速報比較の結果を run_id で読む。
# 仕様: docs/specs/latest/クロスチェック業務/速報クロスチェックフロー/速報比較結果を参照する/tier-rapid-crosscheck.md
# 依存: repository(rapid_request_repo)、gateway(rdb_client)、usecase(command_config / crosscheck_config)

# 管理 DB の応答を待つ上限(仮置き)
SHOW_RESULT_DB_LIMIT_SEC=30

# 検証側を動かしたときに、成功していなかった前の実行を読む(契約 shared_rules.background_order.records の predecessors.txt)
# 引数: run_dir
# 結果: SHOW_RESULT_PREDECESSORS = run_id のカンマ区切り / `-`(無い)/ unknown(実行記録の置き場が見えない)
SHOW_RESULT_PREDECESSORS=""
show_result_read_predecessors() {
  local file line
  SHOW_RESULT_PREDECESSORS=unknown
  if [ ! -r "$1" ] || [ ! -x "$1" ]; then
    return 0
  fi
  SHOW_RESULT_PREDECESSORS=""
  for file in "$1"/blue/predecessors.txt "$1"/green/predecessors.txt; do
    if [ ! -e "$file" ]; then
      continue
    elif [ ! -r "$file" ]; then
      SHOW_RESULT_PREDECESSORS=unknown
      return 0
    fi
    while IFS= read -r line; do
      if [[ "$line" =~ ^run_id=([A-Za-z0-9_-]+)\ result= ]]; then
        SHOW_RESULT_PREDECESSORS+="${SHOW_RESULT_PREDECESSORS:+,}${BASH_REMATCH[1]}"
      fi
    done <"$file"
  done
  SHOW_RESULT_PREDECESSORS="${SHOW_RESULT_PREDECESSORS:--}"
}

# 引数: run_id with_output(true|false) artifact_root
# 戻り値: 0 … 標準出力に出した / 3 … 依頼が無い / 6 … 管理 DB の失敗
show_result() {
  local status=0 separator=$'\n\n--- stdout ---\n' head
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
  show_result_read_predecessors "$3/facade/$1"
  # 項目の行の最後に足す(比較ツールの出力はその後)
  head="${RAPID_REQUEST_REPO_LINES%%"$separator"*}"
  printf '%s\n' "$head"$'\n'"predecessors_failed=$SHOW_RESULT_PREDECESSORS${RAPID_REQUEST_REPO_LINES:${#head}}"
}
