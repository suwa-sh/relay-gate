#!/usr/bin/env bash
# gateway: FilesystemAdapter(成果物ディレクトリ facade/<run_id>/<role>/ の Runner Result ファイルの読み書き)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/ジョブマップで JOB_ID から実行先を解決する/
#       tier-facade.md「出力契約」(成果物(未定義・解決失敗時))「データモデル変更 / ファイル(失敗時の出力)」/
#       _cross-cutting/api/cli-command-contract.yaml artifact_layout(publish_rule: 一時ファイル <name>.tmp へ書き、確定名へ mv で公開する。
#       exitcode.txt は 3 ファイル契約の完了マーカーで最後に公開する)
# この層はメッセージを出さない(コマンド自身の stderr も出さない。runner はプロセスの stdout / stderr に出さない)。

# shellcheck disable=SC2034  # ほかの層が読む
FILESYSTEM_ADAPTER_STARTED_AT_FILE="started-at.txt"
FILESYSTEM_ADAPTER_STDOUT_FILE="stdout.log"
FILESYSTEM_ADAPTER_STDERR_FILE="stderr.log"
FILESYSTEM_ADAPTER_EXITCODE_FILE="exitcode.txt"
FILESYSTEM_ADAPTER_ABORTED_FILE="aborted.txt"
# shellcheck disable=SC2034  # ほかの層が読む
FILESYSTEM_ADAPTER_OUTCOME_FILE="outcome.txt"
# shellcheck disable=SC2034  # ほかの層が読む
FILESYSTEM_ADAPTER_IMPL_EXITCODE_FILE="impl-exitcode.txt"
FILESYSTEM_ADAPTER_TMP_SUFFIX=".tmp"

# 公開名の有無を確かめる。リンク先が無ければ読み取り時に完備違反とする
# 引数: role_dir
filesystem_adapter_exit_code_is_present() {
  [ -e "$1/$FILESYSTEM_ADAPTER_EXITCODE_FILE" ] || [ -L "$1/$FILESYSTEM_ADAPTER_EXITCODE_FILE" ]
}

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
# 引数: role_dir [file_name](省略時は exitcode.txt。実装の記録の impl-exitcode.txt も同じ形)
# 戻り値: 0 … 読めた / 1 … 無い・読めない・数値でない
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
filesystem_adapter_read_exit_code() {
  filesystem_adapter_read_single_exit_code "$1/${2:-$FILESYSTEM_ADAPTER_EXITCODE_FILE}"
}

# 引数: file。末尾の改行は省略可。単独で配布する bin/relay-gate.sh にも同じ関数を置く
filesystem_adapter_read_single_exit_code() {
  local file="$1" value="" size newline=0
  FILESYSTEM_ADAPTER_EXIT_CODE=""
  [ -f "$file" ] && [ -r "$file" ] || return 1
  if IFS= read -r value 2>/dev/null <"$file"; then
    newline=1
  fi
  if [ "${LC_ALL:-}" != C ]; then
    local LC_ALL=C
  fi
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  # 1 行だけであること(2 行目・NUL などの余りが無い)を、ファイルのバイト数で確かめる
  size="$(wc -c 2>/dev/null <"$file")" || return 1
  size=$((size))
  if [ "$size" -ne $((${#value} + newline)) ]; then
    return 1
  fi
  # 先頭の 0 を外してから範囲を見る(8 進数と解釈させない。桁の多い値で演算を溢れさせない)
  value="${value#"${value%%[!0]*}"}"
  if [ "${#value}" -gt 3 ] || [ "$((10#${value:-0}))" -gt 255 ]; then
    return 1
  fi
  FILESYSTEM_ADAPTER_EXIT_CODE="$((10#${value:-0}))"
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

# ディレクトリに書けるか(64 KiB を書いて消せるか。大きさは仮置き。契約 shared_rules.unwritable_artifact_root)
# 引数: dir
filesystem_adapter_dir_is_writable() {
  local probe="$1/.relay-gate-write-check.$$" status=0
  { head -c 65536 /dev/zero >"$probe"; } 2>/dev/null || status=1
  rm -f -- "$probe" 2>/dev/null || status=1
  return "$status"
}

# 実装を起動せずに終える runner の Runner Result を揃える: stdout.log(空)、
# stderr.log(error 行。hint 行が続くことがある)、exitcode.txt の順に公開する。role ディレクトリが無ければ作る。
# started-at.txt は書かない(実装を起動する直前だけに書く。検証の受け持ちが「始まらなかった」と判断する印。契約 shared_rules.verification_worker)
# 引数: role_dir exit_code stderr_line...
# 戻り値: 0 … 3 ファイルを揃えた / 1 … ディレクトリを作れない・どれかを書けない(exitcode.txt は公開していない)
filesystem_adapter_publish_failure() {
  local role_dir="$1" exit_code="$2"
  shift 2
  mkdir -p -- "$role_dir" 2>/dev/null || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_STDOUT_FILE" || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE" "$@" || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_EXITCODE_FILE" "$exit_code" || return 1
}

# ---- execution-spec.json の排他(facade/<run_id>/execution-spec.lock。flock の排他ロック) ----

# filesystem_adapter_lock_acquire の結果(ロックを持つファイル記述子の番号。取れなければ空)
FILESYSTEM_ADAPTER_LOCK_FD=""

# lock のファイルを開き(無ければ作る)、排他ロックを取る。取れなければ wait_sec 秒まで待つ。
# ロックは、ファイル記述子を閉じるか、持っているプロセスが終わると外れる(残留しない)
# 引数: lock_file wait_sec
# 戻り値: 0 … 取得した / 1 … 開けない(書き込めない・親が無い等。待たない)、または待っても取れない
filesystem_adapter_lock_acquire() {
  FILESYSTEM_ADAPTER_LOCK_FD=""
  { exec {FILESYSTEM_ADAPTER_LOCK_FD}>>"$1"; } 2>/dev/null || {
    FILESYSTEM_ADAPTER_LOCK_FD=""
    return 1
  }
  if ! flock -w "$2" -x "$FILESYSTEM_ADAPTER_LOCK_FD" 2>/dev/null; then
    filesystem_adapter_lock_release
    return 1
  fi
}

# 取得した lock を、ファイル記述子を閉じて解放する(持っていなければ何もしない)。
# ファイルは消さない(消すと、消す前に開いたプロセスと、消した後に作り直したプロセスの両方がロックを取れてしまう)
filesystem_adapter_lock_release() {
  if [ -n "$FILESYSTEM_ADAPTER_LOCK_FD" ]; then
    exec {FILESYSTEM_ADAPTER_LOCK_FD}>&-
    FILESYSTEM_ADAPTER_LOCK_FD=""
  fi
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
