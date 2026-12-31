#!/usr/bin/env bash
# repository: ハウスキープが見る成果物の列挙と、削除待ちの置き場への移動・削除。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.artifact_root_entries・shared_rules.housekeep_rules.deletion_order
# この層はメッセージを出さない。
# shellcheck disable=SC2034  # 結果のグローバル(usecase が読む)

# housekeep_artifact_repo_scan の結果。facade/ 直下のディレクトリ名と、その下の
# 「<run>/<role>」(ディレクトリ)・「<run>/<role>/<終了ファイル>」の更新日時(epoch 秒)
HOUSEKEEP_ARTIFACT_NAMES=()
declare -gA HOUSEKEEP_ARTIFACT_TIMES=()

# 引数: artifact_root
# 戻り値: 0 … 列挙した(facade/ が無ければ 0 件) / 1 … 読めない
housekeep_artifact_repo_scan() {
  local directory="$1/facade" entry path
  HOUSEKEEP_ARTIFACT_NAMES=()
  HOUSEKEEP_ARTIFACT_TIMES=()
  { [ -r "$1" ] && [ -x "$1" ]; } || return 1
  if [ ! -e "$directory" ]; then
    return 0
  fi
  { [ -d "$directory" ] && [ -r "$directory" ] && [ -x "$directory" ]; } || return 1
  while IFS= read -r -d '' entry; do
    path="${entry#*/}"
    case "$path" in
      */*) HOUSEKEEP_ARTIFACT_TIMES["$path"]="${entry%%/*}" ;;
      *) HOUSEKEEP_ARTIFACT_NAMES+=("$path") ;;
    esac
  done < <(find "$directory/" -mindepth 1 -maxdepth 3 \
    \( -type d -o -name exitcode.txt -o -name aborted.txt -o -name skipped.txt \) -printf '%Ts/%P\0' 2>/dev/null)
}

# 直下のエントリの名前を、昇順(バイト順)に HOUSEKEEP_ARTIFACT_ENTRIES に載せる
# 引数: directory
HOUSEKEEP_ARTIFACT_ENTRIES=()
housekeep_artifact_repo_list() {
  HOUSEKEEP_ARTIFACT_ENTRIES=()
  mapfile -d '' -t HOUSEKEEP_ARTIFACT_ENTRIES < <(find "$1/" -mindepth 1 -maxdepth 1 -printf '%f\0' 2>/dev/null | LC_ALL=C sort -z)
}

# 削除待ちの置き場を使えるようにする(無ければ作る)
# 引数: directory
housekeep_artifact_repo_prepare_pending() {
  mkdir -p -- "$1" 2>/dev/null && [ -d "$1" ] && [ -r "$1" ] && [ -x "$1" ]
}

# 1 回の rename で移す。移動先が既にあれば移さない(上書きも、その中への移動もしない)
# 引数: source destination
# 戻り値: 0 … 移した / 1 … 移せない / 2 … 移動元が無い
housekeep_artifact_repo_move() {
  if [ ! -e "$1" ] && [ ! -L "$1" ]; then
    return 2
  fi
  if [ -e "$2" ] || [ -L "$2" ]; then
    return 1
  fi
  mv -T -- "$1" "$2" 2>/dev/null
}

# 置き場のエントリを、中身ごと消す
# 引数: pending_directory name
housekeep_artifact_repo_delete() {
  rm -rf -- "${1:?}/${2:?}" 2>/dev/null
}

# ファイルの更新日時(epoch 秒)を HOUSEKEEP_ARTIFACT_MTIME に載せる(読めなければ空)
# 引数: file
HOUSEKEEP_ARTIFACT_MTIME=""
housekeep_artifact_repo_mtime() {
  HOUSEKEEP_ARTIFACT_MTIME="$(find "$1" -maxdepth 0 -printf '%Ts' 2>/dev/null)" || HOUSEKEEP_ARTIFACT_MTIME=""
}
