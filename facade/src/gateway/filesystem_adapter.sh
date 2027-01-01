#!/usr/bin/env bash
# gateway: FilesystemAdapter(成果物ディレクトリ facade/<run_id>/<role>/ の Runner Result ファイルの読み書き)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/ジョブマップで JOB_ID から実行先を解決する/
#       tier-facade.md「出力契約」(成果物(未定義・解決失敗時))「データモデル変更 / ファイル(失敗時の出力)」/
#       _cross-cutting/api/cli-command-contract.yaml artifact_layout(publish_rule: 一時ファイル <name>.tmp へ書き、確定名へ mv で公開する。
#       exitcode.txt は 3 ファイル契約の完了マーカーで最後に公開する)
# この層はメッセージを出さない(コマンド自身の stderr も出さない。runner はプロセスの stdout / stderr に出さない)。

FILESYSTEM_ADAPTER_STARTED_AT_FILE="started-at.txt"
FILESYSTEM_ADAPTER_STDOUT_FILE="stdout.log"
FILESYSTEM_ADAPTER_STDERR_FILE="stderr.log"
FILESYSTEM_ADAPTER_EXITCODE_FILE="exitcode.txt"
FILESYSTEM_ADAPTER_ABORTED_FILE="aborted.txt"
FILESYSTEM_ADAPTER_TMP_SUFFIX=".tmp"

# filesystem_adapter_slot_state の結果
FILESYSTEM_ADAPTER_SLOT_OPEN="open"
FILESYSTEM_ADAPTER_SLOT_PUBLISHED="published"
FILESYSTEM_ADAPTER_SLOT_ABORTED="aborted"
FILESYSTEM_ADAPTER_SLOT_STATE=""

# 起動時の二重起動判定に使う slot の状態を FILESYSTEM_ADAPTER_SLOT_STATE に載せる
# (契約 runner IF の idempotency / artifact_layout.files の aborted.txt の readers「slot runner」):
#   published … exitcode.txt がある(この run の結果は公開済み。aborted.txt があっても exitcode.txt が優先)
#   aborted   … exitcode.txt が無く aborted.txt がある(中止済みの slot)
#   open      … どちらも無い(started-at.txt だけがある場合を含む。通常起動では上書きしてよい)
# 引数: role_dir
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
filesystem_adapter_slot_state() {
  if [ -e "$1/$FILESYSTEM_ADAPTER_EXITCODE_FILE" ]; then
    FILESYSTEM_ADAPTER_SLOT_STATE="$FILESYSTEM_ADAPTER_SLOT_PUBLISHED"
  elif [ -e "$1/$FILESYSTEM_ADAPTER_ABORTED_FILE" ]; then
    FILESYSTEM_ADAPTER_SLOT_STATE="$FILESYSTEM_ADAPTER_SLOT_ABORTED"
  else
    FILESYSTEM_ADAPTER_SLOT_STATE="$FILESYSTEM_ADAPTER_SLOT_OPEN"
  fi
}

# filesystem_adapter_read_exit_code の結果(0〜255)
FILESYSTEM_ADAPTER_EXIT_CODE=""

# exitcode.txt の値(0〜255 の数値 1 行)を FILESYSTEM_ADAPTER_EXIT_CODE に載せる
# 引数: role_dir
# 戻り値: 0 … 読めた / 1 … 無い・読めない・数値でない
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
filesystem_adapter_read_exit_code() {
  local file="$1/$FILESYSTEM_ADAPTER_EXITCODE_FILE" value=""
  FILESYSTEM_ADAPTER_EXIT_CODE=""
  # 読めないときのエラーも stderr に出さない(リダイレクトは 2>/dev/null を先に置く)。最終行に改行が無くても読む
  if [ ! -f "$file" ] || ! IFS= read -r value 2>/dev/null <"$file"; then
    if [ -z "$value" ]; then
      return 1
    fi
  fi
  if [ "${LC_ALL:-}" != C ]; then
    local LC_ALL=C
  fi
  if [[ ! "$value" =~ ^[0-9]{1,3}$ ]] || [ $((10#$value)) -gt 255 ]; then
    return 1
  fi
  FILESYSTEM_ADAPTER_EXIT_CODE=$((10#$value))
}

# 公開に使ってよい名前かを確かめる: 何も無いか、リンクでない通常のファイル(前回の途中の成果物。置き換えてよい)であること。
# ディレクトリやディレクトリへのリンクへ mv すると、ファイルはその中へ移って mv は成功を返す。リンク越しの書き込みは別の場所を書き換える
# 引数: path
filesystem_adapter_name_is_publishable() {
  [ ! -L "$1" ] && { [ ! -e "$1" ] || [ -f "$1" ]; }
}

# 1 ファイルを一時ファイル(<name>.tmp)へ書いてから確定名へ mv で公開する(書き込み途中の内容を読ませない)。
# 確定名に通常のファイルでないもの(ディレクトリ・リンクなど)が先にあれば公開の失敗にする(mv の終了 0 だけでは、確定名に
# 通常のファイルを置けたことにならない)。確認と mv の間に置かれた場合に備え、mv の後にも「確定名がリンクでない自分の持つ
# 通常のファイル」であることを確かめる(入力の複製 job_map_repo_create_snapshot と同じ考え方)
# 引数: file line...(行が無ければ空のファイル)
# 戻り値: 0 … 公開した / 1 … 書けない・mv できない・確定名に通常のファイルを置けない
#   (一時ファイルは残さない。確定名に先に置かれていたものには触れない)
filesystem_adapter_publish_file() {
  filesystem_adapter_publish_file_with_mode "" "$@"
}

# filesystem_adapter_publish_file と同じ公開を、一時ファイルのパーミッションを mode にしてから行う(mode が空なら umask のまま)
# 引数: mode(例 0640。空可) file line...
# 戻り値: filesystem_adapter_publish_file と同じ(chmod できないときも 1)
filesystem_adapter_publish_file_with_mode() {
  local mode="$1" file="$2" tmp="$2$FILESYSTEM_ADAPTER_TMP_SUFFIX"
  shift 2
  # 一時ファイルの名前に他人の持つファイルが残っていれば、それへ書いて確定名へ移すことはしない(移した後では取り消せない)
  if ! filesystem_adapter_name_is_publishable "$tmp" || ! filesystem_adapter_name_is_publishable "$file" \
    || { [ -e "$tmp" ] && [ ! -O "$tmp" ]; }; then
    # 一時ファイルの名前に残ったリンクは、リンクそのものだけを消す(リンク先には触れない。ディレクトリは消えない)
    rm -f -- "$tmp" 2>/dev/null
    return 1
  fi
  if [ "$#" -eq 0 ]; then
    { : >"$tmp"; } 2>/dev/null || return 1
  else
    { printf '%s\n' "$@" >"$tmp"; } 2>/dev/null || {
      rm -f -- "$tmp" 2>/dev/null
      return 1
    }
  fi
  if [ -n "$mode" ] && ! chmod -- "$mode" "$tmp" 2>/dev/null; then
    rm -f -- "$tmp" 2>/dev/null
    return 1
  fi
  if ! mv -f -- "$tmp" "$file" 2>/dev/null; then
    rm -f -- "$tmp" 2>/dev/null
    return 1
  fi
  if [ -L "$file" ] || [ ! -f "$file" ] || [ ! -O "$file" ]; then
    # 確認の後に置かれたディレクトリの中へ移った一時ファイルは、その中の名前だけで消す
    rm -f -- "$file/${tmp##*/}" "$tmp" 2>/dev/null
    return 1
  fi
}

# 実装の出力を受ける一時ファイル(<name>.tmp)を空で用意する(実装の実行の前。書き込むのは起動した実装)。
# 一時ファイルの名前と確定名が公開に使える名前であることを、実装を起動する前に確かめる(filesystem_adapter_publish_file と同じ条件)
# 引数: file(確定名)
# 戻り値: 0 … 用意した / 1 … 名前を使えない・作れない
filesystem_adapter_prepare_tmp() {
  local file="$1" tmp="$1$FILESYSTEM_ADAPTER_TMP_SUFFIX"
  if ! filesystem_adapter_name_is_publishable "$tmp" || ! filesystem_adapter_name_is_publishable "$file" \
    || { [ -e "$tmp" ] && [ ! -O "$tmp" ]; }; then
    return 1
  fi
  { : >"$tmp"; } 2>/dev/null || return 1
}

# 用意した一時ファイル(<name>.tmp。実装の出力が入っている)を確定名へ mv で公開する。
# mv の前に「一時ファイルがリンクでない自分の持つ通常のファイル」「確定名が公開に使える名前」を、mv の後に「確定名がリンクでない
# 自分の持つ通常のファイル」を確かめる(mv は先がディレクトリだとその中へ移して成功を返す)。
# 公開できなかったとき、一時ファイルは消さない(実装の出力を失わない)。確認の後に置かれたディレクトリの中へ移ったときは元の名前へ戻す
# 引数: file(確定名)
# 戻り値: 0 … 公開した / 1 … 公開できない
filesystem_adapter_publish_tmp() {
  local file="$1" tmp="$1$FILESYSTEM_ADAPTER_TMP_SUFFIX"
  if [ -L "$tmp" ] || [ ! -f "$tmp" ] || [ ! -O "$tmp" ] || ! filesystem_adapter_name_is_publishable "$file"; then
    return 1
  fi
  mv -f -- "$tmp" "$file" 2>/dev/null || return 1
  if [ -L "$file" ] || [ ! -f "$file" ] || [ ! -O "$file" ]; then
    mv -f -- "$file/${tmp##*/}" "$tmp" 2>/dev/null
    return 1
  fi
}

# 一時ファイル(<name>.tmp)の末尾へ行を足す(公開の前。relay-gate 自身の error 行を実装の stderr の後ろへ足す)
# 引数: file(確定名) line...
# 戻り値: 0 … 足した / 1 … 一時ファイルが無い・書けない
filesystem_adapter_append_tmp() {
  local tmp="$1$FILESYSTEM_ADAPTER_TMP_SUFFIX"
  shift
  if [ -L "$tmp" ] || [ ! -f "$tmp" ] || [ ! -O "$tmp" ]; then
    return 1
  fi
  # 実装の出力が改行で終わっていなければ、改行を 1 つ入れてから足す(足す行を 1 行として読めるようにする)
  if [ -s "$tmp" ] && [ -n "$(tail -c 1 <"$tmp" 2>/dev/null)" ]; then
    { printf '\n' >>"$tmp"; } 2>/dev/null || return 1
  fi
  { printf '%s\n' "$@" >>"$tmp"; } 2>/dev/null || return 1
}

# 実装を実行せずに終える runner の Runner Result を揃える: started-at.txt(起動時刻)、stdout.log(空)、
# stderr.log(error 行。hint 行が続くことがある)、exitcode.txt の順に公開する。role ディレクトリが無ければ作る
# 引数: role_dir started_at(UTC ISO 8601 秒精度 Z 付き) exit_code stderr_line...
# 戻り値: 0 … 4 ファイルを揃えた / 1 … ディレクトリを作れない・どれかを書けない(exitcode.txt は公開していない)
filesystem_adapter_publish_failure() {
  local role_dir="$1" started_at="$2" exit_code="$3"
  shift 3
  mkdir -p -- "$role_dir" 2>/dev/null || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_STARTED_AT_FILE" "$started_at" || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_STDOUT_FILE" || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE" "$@" || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_EXITCODE_FILE" "$exit_code" || return 1
}

# ---- execution-spec.json の排他(facade/<run_id>/execution-spec.lock。mkdir による原子的な排他) ----

# filesystem_adapter_lock_acquire の戻り値
FILESYSTEM_ADAPTER_LOCK_ACQUIRED=0
FILESYSTEM_ADAPTER_LOCK_HELD=1
FILESYSTEM_ADAPTER_LOCK_UNAVAILABLE=2

# mkdir に失敗して lock も無いときに取り直す回数の上限(下の filesystem_adapter_lock_acquire を参照)
FILESYSTEM_ADAPTER_LOCK_ACQUIRE_TRIES=3
# lock の持ち主の印(lock ディレクトリの中の空ファイル。仕様に無い。lock を持つ間だけあり、解放で消す)
FILESYSTEM_ADAPTER_LOCK_OWNER_NAME="owner"

# lock ディレクトリを mkdir で取りにいく(待たない)
# 排他の根拠は mkdir の成功ではなく、持ち主の印を置けたこと: mkdir の実装によっては、同時に実行した 2 つが両方とも成功を返す。
# 印は bash 自身の排他的な作成(noclobber)で置くので、外部コマンドの実装に左右されず、置けるのは 1 つだけになる。
# mkdir の失敗と「lock があるか」の確認の間に持ち主が解放すると、lock が無いのに作れなかったように見える。
# これを「作れない」と決めつけず、すぐ取り直す。上限まで取り直しても同じなら、親ディレクトリへ書き込めるかで分ける:
# 書き込める … 競合が続いているだけなので「既にある」(呼び出し元が待って再試行する)/ 書き込めない・親が無い … 「作れない」
# 引数: lock_dir
# 戻り値: 0 … 取得した / 1 … 既にある(他の runner が持っている、または残留)/ 2 … 作れない(書き込めない・親が無い等)
filesystem_adapter_lock_acquire() {
  local tries=0
  while [ "$tries" -lt "$FILESYSTEM_ADAPTER_LOCK_ACQUIRE_TRIES" ]; do
    if mkdir -- "$1" 2>/dev/null; then
      if (
        set -o noclobber
        : >"$1/$FILESYSTEM_ADAPTER_LOCK_OWNER_NAME"
      ) 2>/dev/null; then
        return "$FILESYSTEM_ADAPTER_LOCK_ACQUIRED"
      fi
      # 印を置けず、他の持ち主の印も無い: 自分の作った空の lock を残さない(残すと、持ち主のいない lock を他が待ち続ける)。
      # rmdir は空のときだけ成功するので、その間に他が印を置いた lock は消えない
      if [ ! -e "$1/$FILESYSTEM_ADAPTER_LOCK_OWNER_NAME" ]; then
        rmdir -- "$1" 2>/dev/null || true
        if [ ! -e "$1" ] && [ ! -L "$1" ]; then
          return "$FILESYSTEM_ADAPTER_LOCK_UNAVAILABLE"
        fi
      fi
    fi
    if [ -e "$1" ] || [ -L "$1" ]; then
      return "$FILESYSTEM_ADAPTER_LOCK_HELD"
    fi
    tries=$((tries + 1))
  done
  local parent="${1%/*}"
  if [ "$parent" != "$1" ] && [ -d "$parent" ] && [ -w "$parent" ]; then
    return "$FILESYSTEM_ADAPTER_LOCK_HELD"
  fi
  return "$FILESYSTEM_ADAPTER_LOCK_UNAVAILABLE"
}

# lock ディレクトリを解放する(持ち主の印を消してから rmdir。無ければ何もしない。失敗しても止めない)
# 引数: lock_dir
filesystem_adapter_lock_release() {
  rm -f -- "$1/$FILESYSTEM_ADAPTER_LOCK_OWNER_NAME" 2>/dev/null || true
  rmdir -- "$1" 2>/dev/null || true
}

# filesystem_adapter_mtime の結果(epoch 秒)
FILESYSTEM_ADAPTER_MTIME=""

# パスの更新時刻(epoch 秒)を FILESYSTEM_ADAPTER_MTIME に載せる。GNU の stat(-c %Y)と BSD の stat(-f %m)の両方に対応する
# 引数: path
# 戻り値: 0 … 読めた / 1 … 無い・読めない
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
filesystem_adapter_mtime() {
  local value=""
  FILESYSTEM_ADAPTER_MTIME=""
  value="$(stat -c %Y -- "$1" 2>/dev/null)" || value="$(stat -f %m -- "$1" 2>/dev/null)" || value=""
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  FILESYSTEM_ADAPTER_MTIME="$value"
}

# filesystem_adapter_read_text の結果(ファイルの内容。末尾の改行は除く)
FILESYSTEM_ADAPTER_TEXT=""

# リンクでない通常のファイルの内容を FILESYSTEM_ADAPTER_TEXT に載せる
# 引数: file
# 戻り値: 0 … 読めた / 1 … 通常のファイルでない・読めない・NUL を含む
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
filesystem_adapter_read_text() {
  FILESYSTEM_ADAPTER_TEXT=""
  if [ -L "$1" ] || [ ! -f "$1" ] || [ ! -r "$1" ]; then
    return 1
  fi
  # NUL を含むファイルは扱わない(read はそこで止まり、残りを見ずに上書きしてしまうため)。
  # NUL の有無は、バイト数と NUL を除いたバイト数の比較で判定する(macOS / Linux の標準コマンドだけで済ませる)
  local total without_nul
  total="$(wc -c <"$1" 2>/dev/null)" || return 1
  without_nul="$(LC_ALL=C tr -d '\000' <"$1" 2>/dev/null | wc -c)" || return 1
  if [ "$((total))" -ne "$((without_nul))" ]; then
    return 1
  fi
  # 最後まで読むと read は 1 を返す(内容は載っている)。開けないときは内容が空のまま
  { IFS= read -r -d '' FILESYSTEM_ADAPTER_TEXT <"$1"; } 2>/dev/null || true
  FILESYSTEM_ADAPTER_TEXT="${FILESYSTEM_ADAPTER_TEXT%$'\n'}"
}
