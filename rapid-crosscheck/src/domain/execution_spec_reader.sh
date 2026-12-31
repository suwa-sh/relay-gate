#!/usr/bin/env bash
# domain: execution-spec.json の値の読み取り(純粋関数。jq 非依存)。
# 仕様: _cross-cutting/api/cli-command-contract.yaml artifact_layout.execution_spec_rules
# ティアは互いのシェルファイルを読み込まない(arch CTR-007)ため、facade/src/domain/execution_spec_reader.sh の読み取り部分と
# execution_spec.sh の字句のパターンを写して持つ。同じであることは test/domain/shared_copies.bats が確かめる。
# この層は I/O を持たない。結果はグローバル変数で返す(サブシェルを使わない)。
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

EXECUTION_SPEC_WS_PATTERN=$'^[ \t\n\r]+'
# shellcheck disable=SC1003  # ブラケットの中のバックスラッシュは POSIX ERE では文字そのもの
EXECUTION_SPEC_STRING_PATTERN='^"([^"\'$'\x01''-'$'\x1f'']|\\["\/bfnrt]|\\u[0-9a-fA-F]{4})*"'
EXECUTION_SPEC_NUMBER_PATTERN='^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?'
EXECUTION_SPEC_LITERAL_PATTERN='^(true|false|null)'

# execution_spec_read の結果。添字は「キーを区切り文字(US)でつないだ道筋」(配列の要素は 0 からの番号)
# 型: s … 文字列 / n … 数値 / l … true・false / z … null / o … オブジェクト / a … 配列(値は要素数)
declare -gA EXECUTION_SPEC_READ_TYPES=()
declare -gA EXECUTION_SPEC_READ_VALUES=()
EXECUTION_SPEC_READ_SEPARATOR=$'\x1f'

# 走査の作業領域
_EXECUTION_SPEC_READ_REST=""
_EXECUTION_SPEC_READ_TOKEN=""
_EXECUTION_SPEC_READ_STRING=""

_execution_spec_read_skip_ws() {
  if [[ "$_EXECUTION_SPEC_READ_REST" =~ $EXECUTION_SPEC_WS_PATTERN ]]; then
    _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:${#BASH_REMATCH[0]}}"
  fi
}

# 先頭の字句を 1 つ取り出す(パターンに合えば _EXECUTION_SPEC_READ_TOKEN に字面)
# 引数: pattern
_execution_spec_read_take() {
  if [[ "$_EXECUTION_SPEC_READ_REST" =~ $1 ]]; then
    _EXECUTION_SPEC_READ_TOKEN="${BASH_REMATCH[0]}"
    _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:${#_EXECUTION_SPEC_READ_TOKEN}}"
    return 0
  fi
  return 1
}

# Unicode の符号位置を UTF-8 のバイト列にして _EXECUTION_SPEC_READ_STRING の末尾へ足す
# 引数: code_point(1〜0x10FFFF)
_execution_spec_read_append_code_point() {
  local code="$1" escaped char
  if [ "$code" -lt 128 ]; then
    printf -v escaped '\\x%02x' "$code"
  elif [ "$code" -lt 2048 ]; then
    printf -v escaped '\\x%02x\\x%02x' $((192 | (code >> 6))) $((128 | (code & 63)))
  elif [ "$code" -lt 65536 ]; then
    printf -v escaped '\\x%02x\\x%02x\\x%02x' $((224 | (code >> 12))) $((128 | ((code >> 6) & 63))) $((128 | (code & 63)))
  else
    printf -v escaped '\\x%02x\\x%02x\\x%02x\\x%02x' $((240 | (code >> 18))) $((128 | ((code >> 12) & 63))) \
      $((128 | ((code >> 6) & 63))) $((128 | (code & 63)))
  fi
  printf -v char '%b' "$escaped"
  _EXECUTION_SPEC_READ_STRING+="$char"
}

# JSON の文字列の字句(二重引用符つき)を値に戻す。結果は _EXECUTION_SPEC_READ_STRING
# 引数: token
# 戻り値: 0 … 戻した / 1 … シェルの変数で表せない値(U+0000)・対になっていないサロゲート
_execution_spec_read_decode() {
  local body="${1:1:${#1}-2}" char hex code low
  _EXECUTION_SPEC_READ_STRING=""
  while [[ "$body" == *\\* ]]; do
    _EXECUTION_SPEC_READ_STRING+="${body%%\\*}"
    body="${body#*\\}"
    char="${body:0:1}"
    body="${body:1}"
    case "$char" in
      b) _EXECUTION_SPEC_READ_STRING+=$'\b' ;;
      f) _EXECUTION_SPEC_READ_STRING+=$'\f' ;;
      n) _EXECUTION_SPEC_READ_STRING+=$'\n' ;;
      r) _EXECUTION_SPEC_READ_STRING+=$'\r' ;;
      t) _EXECUTION_SPEC_READ_STRING+=$'\t' ;;
      u)
        hex="${body:0:4}"
        body="${body:4}"
        code=$((16#$hex))
        if [ "$code" -ge 55296 ] && [ "$code" -le 56319 ]; then
          # 上位サロゲートは、直後の下位サロゲート(\uDC00〜\uDFFF)と対で 1 文字
          [[ "$body" =~ ^\\u([dD][c-fC-F][0-9a-fA-F]{2}) ]] || return 1
          low=$((16#${BASH_REMATCH[1]}))
          body="${body:6}"
          code=$((65536 + ((code - 55296) << 10) + (low - 56320)))
        elif [ "$code" -ge 56320 ] && [ "$code" -le 57343 ]; then
          return 1
        fi
        [ "$code" -ne 0 ] || return 1
        _execution_spec_read_append_code_point "$code"
        ;;
      *) _EXECUTION_SPEC_READ_STRING+="$char" ;;
    esac
  done
  _EXECUTION_SPEC_READ_STRING+="$body"
}

# 値を 1 つ読み、道筋 path に型と値を控える
# 引数: path
# 戻り値: 0 … 読めた / 1 … JSON として不正・同じ道筋が 2 回現れた
_execution_spec_read_value() {
  local path="$1" key count=0
  [ -z "${EXECUTION_SPEC_READ_TYPES["p$path"]+x}" ] || return 1
  _execution_spec_read_skip_ws
  case "${_EXECUTION_SPEC_READ_REST:0:1}" in
    "{")
      EXECUTION_SPEC_READ_TYPES["p$path"]="o"
      _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:1}"
      _execution_spec_read_skip_ws
      if [ "${_EXECUTION_SPEC_READ_REST:0:1}" = "}" ]; then
        _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:1}"
        return 0
      fi
      while :; do
        _execution_spec_read_skip_ws
        _execution_spec_read_take "$EXECUTION_SPEC_STRING_PATTERN" || return 1
        # execution-spec.json は runner 自身が書くファイルで、キーにエスケープは現れない。含むものは解釈できない文書として扱う
        # (確定保存の走査 execution_spec_scan と同じ扱い)
        case "$_EXECUTION_SPEC_READ_TOKEN" in
          *\\*) return 1 ;;
        esac
        key="${_EXECUTION_SPEC_READ_TOKEN:1:${#_EXECUTION_SPEC_READ_TOKEN}-2}"
        _execution_spec_read_skip_ws
        [ "${_EXECUTION_SPEC_READ_REST:0:1}" = ":" ] || return 1
        _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:1}"
        _execution_spec_read_value "$path$EXECUTION_SPEC_READ_SEPARATOR$key" || return 1
        _execution_spec_read_skip_ws
        case "${_EXECUTION_SPEC_READ_REST:0:1}" in
          ",") _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:1}" ;;
          "}")
            _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:1}"
            return 0
            ;;
          *) return 1 ;;
        esac
      done
      ;;
    "[")
      EXECUTION_SPEC_READ_TYPES["p$path"]="a"
      _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:1}"
      _execution_spec_read_skip_ws
      if [ "${_EXECUTION_SPEC_READ_REST:0:1}" = "]" ]; then
        _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:1}"
        EXECUTION_SPEC_READ_VALUES["p$path"]=0
        return 0
      fi
      while :; do
        _execution_spec_read_value "$path$EXECUTION_SPEC_READ_SEPARATOR$count" || return 1
        count=$((count + 1))
        _execution_spec_read_skip_ws
        case "${_EXECUTION_SPEC_READ_REST:0:1}" in
          ",") _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:1}" ;;
          "]")
            _EXECUTION_SPEC_READ_REST="${_EXECUTION_SPEC_READ_REST:1}"
            EXECUTION_SPEC_READ_VALUES["p$path"]="$count"
            return 0
            ;;
          *) return 1 ;;
        esac
      done
      ;;
    '"')
      _execution_spec_read_take "$EXECUTION_SPEC_STRING_PATTERN" || return 1
      _execution_spec_read_decode "$_EXECUTION_SPEC_READ_TOKEN" || return 1
      EXECUTION_SPEC_READ_TYPES["p$path"]="s"
      EXECUTION_SPEC_READ_VALUES["p$path"]="$_EXECUTION_SPEC_READ_STRING"
      ;;
    *)
      if _execution_spec_read_take "$EXECUTION_SPEC_NUMBER_PATTERN"; then
        EXECUTION_SPEC_READ_TYPES["p$path"]="n"
      elif _execution_spec_read_take "$EXECUTION_SPEC_LITERAL_PATTERN"; then
        if [ "$_EXECUTION_SPEC_READ_TOKEN" = null ]; then
          EXECUTION_SPEC_READ_TYPES["p$path"]="z"
        else
          EXECUTION_SPEC_READ_TYPES["p$path"]="l"
        fi
      else
        return 1
      fi
      EXECUTION_SPEC_READ_VALUES["p$path"]="$_EXECUTION_SPEC_READ_TOKEN"
      ;;
  esac
  return 0
}

# 文書を読み、値を道筋ごとに EXECUTION_SPEC_READ_TYPES / EXECUTION_SPEC_READ_VALUES へ控える
# 引数: document
# 戻り値: 0 … トップレベルがオブジェクトの JSON / 1 … 解析できない
execution_spec_read() {
  local LC_ALL=C
  EXECUTION_SPEC_READ_TYPES=()
  EXECUTION_SPEC_READ_VALUES=()
  _EXECUTION_SPEC_READ_REST="$1"
  _execution_spec_read_skip_ws
  [ "${_EXECUTION_SPEC_READ_REST:0:1}" = "{" ] || return 1
  _execution_spec_read_value "" || return 1
  _execution_spec_read_skip_ws
  [ -z "$_EXECUTION_SPEC_READ_REST" ]
}

# 道筋(キーの並び)の添字を _EXECUTION_SPEC_READ_PATH に載せる
# 引数: key...
_EXECUTION_SPEC_READ_PATH=""
_execution_spec_read_path() {
  local key
  _EXECUTION_SPEC_READ_PATH="p"
  for key in "$@"; do
    _EXECUTION_SPEC_READ_PATH+="$EXECUTION_SPEC_READ_SEPARATOR$key"
  done
}

# 道筋の値の型(無ければ空)と値を EXECUTION_SPEC_READ_TYPE / EXECUTION_SPEC_READ_VALUE に載せる
# 引数: key...
EXECUTION_SPEC_READ_TYPE=""
EXECUTION_SPEC_READ_VALUE=""
execution_spec_read_get() {
  _execution_spec_read_path "$@"
  EXECUTION_SPEC_READ_TYPE="${EXECUTION_SPEC_READ_TYPES["$_EXECUTION_SPEC_READ_PATH"]-}"
  EXECUTION_SPEC_READ_VALUE="${EXECUTION_SPEC_READ_VALUES["$_EXECUTION_SPEC_READ_PATH"]-}"
}
