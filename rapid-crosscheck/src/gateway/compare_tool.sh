#!/usr/bin/env bash
# gateway: 比較ツールの起動。
# 仕様: _cross-cutting/api/cli-command-contract.yaml external_interfaces「比較ツール(速報)」「比較ツール(確報)」・shared_rules.compare_command_argv.launch
# 引数の並びをそのまま渡す(文字列をシェルに解釈させない)。非 0 の終了は結果であり、失敗として扱わない。
# 依存: repository/env_file.sh(UTF-8 の 1 文字のパターン)

# 出力を受ける一時ファイルの置き場
COMPARE_TOOL_DIR=""
COMPARE_TOOL_FILES=(launch-failed stdout stderr stdout.text stderr.text)
COMPARE_TOOL_EXIT_CODE=""

# 比較ツールに置き換わる。置き換えられなかったときだけ、印のファイルを作る(サブシェルの exec は、execfail でも続行しない)。
# 固定の文字列で、引数の並び($2 以降)はそのまま渡る。値をこの文字列に埋め込まない
# shellcheck disable=SC2016  # 起動した bash が展開する
readonly COMPARE_TOOL_LAUNCH='shopt -s execfail; exec "${@:2}"; : >"$1"'

# 戻り値: 0 … 作った / 1 … 一時ファイルを作れない
compare_tool_open() {
  COMPARE_TOOL_DIR="$(mktemp -d "${TMPDIR:-/tmp}/relay-gate-compare.XXXXXX" 2>/dev/null)"
}

compare_tool_close() {
  local name
  [ -n "$COMPARE_TOOL_DIR" ] || return 0
  for name in "${COMPARE_TOOL_FILES[@]}"; do
    rm -f -- "$COMPARE_TOOL_DIR/$name"
  done
  rmdir -- "$COMPARE_TOOL_DIR" 2>/dev/null || true
  COMPARE_TOOL_DIR=""
}

# 比較ツールを動かし、終わるのを待つ。標準出力と標準エラーは $COMPARE_TOOL_DIR の stdout.text と stderr.text に残す
# 引数: 引数の並び
# 戻り値: 0 … 動いて終わった(COMPARE_TOOL_EXIT_CODE)/ 1 … 起動できなかった
compare_tool_run() {
  local failed="$COMPARE_TOOL_DIR/launch-failed" pid status again
  rm -f -- "$failed"
  bash -c "$COMPARE_TOOL_LAUNCH" launch "$failed" "$@" </dev/null >"$COMPARE_TOOL_DIR/stdout" 2>"$COMPARE_TOOL_DIR/stderr" &
  pid=$!
  # worker がシグナルを受けて待ちが途切れても、比較ツールが終わるまで待つ
  while :; do
    status=0
    { wait "$pid"; } 2>/dev/null || status=$?
    if [ "$status" -gt 128 ] && kill -0 "$pid" 2>/dev/null; then
      continue
    fi
    break
  done
  if [ "$status" -gt 128 ]; then
    # 待ちの中断と終了が重なったときの値を、比較ツールの終了コードと取り違えない
    again=0
    { wait "$pid"; } 2>/dev/null || again=$?
    if [ "$again" -ne 127 ]; then
      status="$again"
    fi
  fi
  if [ -e "$failed" ]; then
    return 1
  fi
  # shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
  COMPARE_TOOL_EXIT_CODE="$status"
  compare_tool_clean stdout
  compare_tool_clean stderr
}

# 管理 DB の文字列に入る形にする(NUL を除く。UTF-8 でない出力は、ASCII 以外のバイトを ? に置き換える)
# 引数: ファイル名
compare_tool_clean() {
  local file="$COMPARE_TOOL_DIR/$1"
  LC_ALL=C tr -d '\000' <"$file" >"$file.text"
  if LC_ALL=C grep -qavxP "(?:$ENV_FILE_UTF8)*+" "$file.text"; then
    LC_ALL=C tr -d '\000' <"$file" | LC_ALL=C tr '\200-\377' '?' >"$file.text"
  fi
}
