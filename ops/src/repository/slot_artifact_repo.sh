#!/usr/bin/env bash
# repository: run ディレクトリの成果物の読み取り(foreground の role、終わった記録、実装の実行先)。
# 仕様: _cross-cutting/api/cli-command-contract.yaml artifact_layout・shared_rules.running_lock・shared_rules.result_settlement
#       (空のファイルや数値でない終了コードは、無いものとして扱う)
# 書き込まない。この層はメッセージを出さない。
# 依存: domain/execution_spec_reader.sh

# ファイルの先頭の 1 行を SLOT_ARTIFACT_LINE に載せる(無い・読めないときは空)
# 引数: file
SLOT_ARTIFACT_LINE=""
slot_artifact_repo_read_line() {
  SLOT_ARTIFACT_LINE=""
  { IFS= read -r SLOT_ARTIFACT_LINE <"$1"; } 2>/dev/null || true
}

# 終了コードのファイルを SLOT_ARTIFACT_LINE に載せる(数値でなければ空)
# 引数: file
slot_artifact_repo_read_exit_code() {
  slot_artifact_repo_read_line "$1"
  if [[ ! "$SLOT_ARTIFACT_LINE" =~ ^[0-9]{1,3}$ ]]; then
    SLOT_ARTIFACT_LINE=""
  fi
}

# slot_artifact_repo_read_spec / _read の結果
SLOT_ARTIFACT_SPEC_READ=false
SLOT_ARTIFACT_LOCATION=""
SLOT_ARTIFACT_HOST=""
SLOT_ARTIFACT_USER=""
SLOT_ARTIFACT_EXIT_CODE=""
SLOT_ARTIFACT_OUTCOME=""
SLOT_ARTIFACT_IMPL_EXIT_CODE=""

# execution-spec.json を読む
# 引数: run_dir
slot_artifact_repo_read_spec() {
  local document=""
  SLOT_ARTIFACT_SPEC_READ=false
  { IFS= read -r -d '' document <"$1/execution-spec.json"; } 2>/dev/null || true
  if [ -n "$document" ] && execution_spec_read "$document"; then
    SLOT_ARTIFACT_SPEC_READ=true
  fi
}

# foreground の role を SLOT_ARTIFACT_ROLE に載せる。running.lock の中身、無ければ execution-spec.json の mode で決める(分からなければ `-`)
# 引数: run_dir
SLOT_ARTIFACT_ROLE=""
slot_artifact_repo_foreground_role() {
  local role
  slot_artifact_repo_read_line "$1/running.lock"
  SLOT_ARTIFACT_ROLE="$SLOT_ARTIFACT_LINE"
  if [ "$SLOT_ARTIFACT_ROLE" = blue ] || [ "$SLOT_ARTIFACT_ROLE" = green ]; then
    return 0
  fi
  SLOT_ARTIFACT_ROLE="-"
  slot_artifact_repo_read_spec "$1"
  [ "$SLOT_ARTIFACT_SPEC_READ" = true ] || return 0
  for role in blue green; do
    execution_spec_read_get slots "$role" mode
    if [ "$EXECUTION_SPEC_READ_VALUE" = foreground ]; then
      SLOT_ARTIFACT_ROLE="$role"
    fi
  done
}

# ファイルの更新日時(epoch 秒)を SLOT_ARTIFACT_MODIFIED_AT に載せる
# 引数: file
# 戻り値: 0 … 載せた / 1 … 無い
SLOT_ARTIFACT_MODIFIED_AT=0
slot_artifact_repo_modified_at() {
  # shellcheck disable=SC2034  # 結果のグローバル(usecase が読む)
  SLOT_ARTIFACT_MODIFIED_AT="$(find "$1" -maxdepth 0 -printf '%Ts' 2>/dev/null)" && [ -n "$SLOT_ARTIFACT_MODIFIED_AT" ]
}

# 中止を記録した role か
# 引数: role_dir
slot_artifact_repo_is_aborted() {
  [ -e "$1/aborted.txt" ]
}

# リランした先の run_id を、元の slot の成果物ディレクトリに残す(何度もリランしたら最後のもの)。
# 片付いていない異常の一覧が、すべての run を調べずにリランの結果を見るため
SLOT_ARTIFACT_RERUN_FILE=rerun-run-id.txt

# リランの系譜を元の slot から順にたどる上限(記録が輪になっていても終わる)
SLOT_ARTIFACT_RERUN_DEPTH=100

# slot のリラン(リランのリランを含む)が成功しているか。見るのは記録だけで、終わっていなければ成功としない
# 引数: facade_root run_id role
slot_artifact_repo_rerun_succeeded() {
  local depth dir="$1/$2/$3"
  for ((depth = 0; depth < SLOT_ARTIFACT_RERUN_DEPTH; depth++)); do
    slot_artifact_repo_read_line "$dir/$SLOT_ARTIFACT_RERUN_FILE"
    if [[ ! "$SLOT_ARTIFACT_LINE" =~ ^[0-9]{8}T[0-9]{6}-[A-Za-z0-9_-]+-[0-9a-f]{8}$ ]]; then
      return 1
    fi
    dir="$1/$SLOT_ARTIFACT_LINE/$3"
    slot_artifact_repo_read_result "$dir"
    if [ "$SLOT_ARTIFACT_EXIT_CODE" = 0 ] && [ -z "$SLOT_ARTIFACT_OUTCOME" ]; then
      return 0
    fi
  done
  return 1
}

# 終わった記録を読む。outcome.txt は exitcode.txt より先に公開されるため、exitcode.txt を先に読む
# (relay-gate が付けた 6 を、実装の終了コードと取り違えない)
# 引数: role_dir
# shellcheck disable=SC2034  # 結果のグローバル(usecase が読む)
slot_artifact_repo_read_result() {
  slot_artifact_repo_read_exit_code "$1/exitcode.txt"
  SLOT_ARTIFACT_EXIT_CODE="$SLOT_ARTIFACT_LINE"
  slot_artifact_repo_read_line "$1/outcome.txt"
  SLOT_ARTIFACT_OUTCOME="$SLOT_ARTIFACT_LINE"
  slot_artifact_repo_read_exit_code "$1/impl-exitcode.txt"
  SLOT_ARTIFACT_IMPL_EXIT_CODE="$SLOT_ARTIFACT_LINE"
}

# 実装の実行先を読む: SLOT_ARTIFACT_LOCATION = local / remote / 空(分からない)、_HOST(手元は localhost)、_USER
# 引数: run_dir role
# shellcheck disable=SC2034  # 結果のグローバル(usecase が読む)
slot_artifact_repo_read_target() {
  SLOT_ARTIFACT_LOCATION=""
  SLOT_ARTIFACT_HOST=""
  SLOT_ARTIFACT_USER=""
  slot_artifact_repo_read_spec "$1"
  [ "$SLOT_ARTIFACT_SPEC_READ" = true ] || return 0
  execution_spec_read_get slots "$2" user
  SLOT_ARTIFACT_USER="$EXECUTION_SPEC_READ_VALUE"
  execution_spec_read_get slots "$2" host
  case "$EXECUTION_SPEC_READ_TYPE" in
    z)
      SLOT_ARTIFACT_LOCATION=local
      SLOT_ARTIFACT_HOST=localhost
      ;;
    s)
      SLOT_ARTIFACT_LOCATION=remote
      SLOT_ARTIFACT_HOST="$EXECUTION_SPEC_READ_VALUE"
      ;;
  esac
}
