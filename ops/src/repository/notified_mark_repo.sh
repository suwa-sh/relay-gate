#!/usr/bin/env bash
# repository: 通知済みの印($RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified/)と、最後に見回った日時の読み書き。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.hang_alert.notified_mark・shared_rules.artifact_root_entries
# 書くのは見回り(hang-detector.sh)だけで、一覧は読むだけ。この層はメッセージを出さない。

# shellcheck disable=SC2034  # usecase が読む
NOTIFIED_MARK_DIRECTORY="hang-detector-notified"
NOTIFIED_MARK_LAST_RUN_FILE="hang-detector-last-run.txt"

# notified_mark_repo_list の結果(同じ添字。名前の昇順)
NOTIFIED_MARK_NAMES=()
NOTIFIED_MARK_TIMES=()

# 印の置き場のファイル名と更新日時(epoch 秒)を列挙する。置き場が無ければ 0 件
# 引数: directory
# 戻り値: 0 … 列挙した / 1 … 置き場を読めない
notified_mark_repo_list() {
  local LC_ALL=C entry
  NOTIFIED_MARK_NAMES=()
  NOTIFIED_MARK_TIMES=()
  if [ ! -e "$1" ]; then
    return 0
  fi
  { [ -d "$1" ] && [ -r "$1" ] && [ -x "$1" ]; } || return 1
  while IFS= read -r -d '' entry; do
    NOTIFIED_MARK_NAMES+=("${entry%/*}")
    NOTIFIED_MARK_TIMES+=("${entry##*/}")
  done < <(find "$1/" -mindepth 1 -maxdepth 1 -printf '%f/%Ts\0' 2>/dev/null | sort -z)
}

# 印の中身(改行を含む全体)を NOTIFIED_MARK_CONTENT に載せる
# 引数: file
# 戻り値: 0 … 読めた / 1 … 通常のファイルでない・読めない・NUL を含む
NOTIFIED_MARK_CONTENT=""
notified_mark_repo_read() {
  NOTIFIED_MARK_CONTENT=""
  { [ -f "$1" ] && [ -r "$1" ]; } || return 1
  if { IFS= read -r -d '' NOTIFIED_MARK_CONTENT <"$1"; } 2>/dev/null; then
    return 1
  fi
}

# 最後に見回った日時(ローカル時刻)を NOTIFIED_MARK_LAST_RUN に載せる
# 引数: artifact_root
# 戻り値: 0 … 載せた / 1 … 一度も見回っていない(ファイルが無い・日時として読めない)
NOTIFIED_MARK_LAST_RUN=""
notified_mark_repo_last_run() {
  NOTIFIED_MARK_LAST_RUN=""
  { IFS= read -r NOTIFIED_MARK_LAST_RUN <"$1/$NOTIFIED_MARK_LAST_RUN_FILE"; } 2>/dev/null || return 1
  [[ "$NOTIFIED_MARK_LAST_RUN" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]
}

# 1 行のファイルを `<確定名>.tmp` から置き換える。確定名がディレクトリでも、その中へは移さない。.tmp は残さない
# 引数: file line [更新日時にする epoch 秒]
# 戻り値: 0 … 書いた / 1 … 書けない(確定名は変わらない)
notified_mark_repo_write_line() {
  if { printf '%s\n' "$2" >"$1.tmp"; } 2>/dev/null && { [ -z "${3:-}" ] || touch -d "@$3" -- "$1.tmp" 2>/dev/null; } && { [ ! -e "$1" ] || [ -f "$1" ]; } && mv -f -T -- "$1.tmp" "$1" 2>/dev/null; then
    return 0
  fi
  rm -f -- "$1.tmp" 2>/dev/null
  return 1
}

# 印を書く(置き場が無ければ作る)。更新日時は知らせた日時として読むので、判定した日時に合わせる
# 引数: directory name content epoch
notified_mark_repo_save() {
  mkdir -p -- "$1" 2>/dev/null || return 1
  notified_mark_repo_write_line "$1/$2" "$3" "$4"
}

# 印を消す(管理 DB の停止の印だけ)
# 引数: file
notified_mark_repo_remove() {
  rm -f -- "$1" 2>/dev/null
}

# 最後に見回った日時を書く
# 引数: artifact_root ローカル時刻の日時
notified_mark_repo_save_last_run() {
  notified_mark_repo_write_line "$1/$NOTIFIED_MARK_LAST_RUN_FILE" "$2"
}
