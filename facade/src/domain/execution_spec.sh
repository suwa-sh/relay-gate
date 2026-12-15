#!/usr/bin/env bash
# domain: ExecutionSpec(run 単位キー + slots.<role> 節)と SlotSpec(自 slot の実行設定)の JSON 化と節追加の純粋関数。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/
#       spec.md「計算ルール一覧」(JSON 組み立て / 節追加。jq 非依存、文字列は JSON エスケープ、配列は要素順保持)
#       「execution-spec.json スキーマ(canonical C1)」/ tier-facade.md「データモデル変更」/
#       spec.md「分岐条件一覧」(認証情報の非保存: credential_ref は値を加工せずに転記する)
# この層は I/O を持たない。結果はグローバル変数で返す(サブシェルを使わない)。

EXECUTION_SPEC_SCHEMA_VERSION="1"

# execution_spec_json_string の結果
EXECUTION_SPEC_JSON=""

# 文字列を JSON の文字列リテラル(二重引用符つき)にする。結果は EXECUTION_SPEC_JSON。
# `"` と `\` と制御文字(U+0000〜U+001F)をエスケープし、ほかのバイトはそのまま残す(値を加工しない)
# 引数: value
execution_spec_json_string() {
  local value="$1" code hex char replacement
  if [ "${LC_ALL:-}" != C ]; then
    local LC_ALL=C
  fi
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  if [[ "$value" =~ [[:cntrl:]] ]]; then
    for code in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31; do
      printf -v hex '%02x' "$code"
      printf -v char '%b' "\\x$hex"
      case "$code" in
        8) replacement='\b' ;;
        9) replacement='\t' ;;
        10) replacement='\n' ;;
        12) replacement='\f' ;;
        13) replacement='\r' ;;
        *) printf -v replacement '\\u%04x' "$code" ;;
      esac
      value="${value//"$char"/$replacement}"
    done
  fi
  EXECUTION_SPEC_JSON="\"$value\""
}

# 空文字を JSON の null、それ以外を文字列にする(host / user / credential_ref / map_version。列が無い・値が空は null)。
# 結果は EXECUTION_SPEC_JSON
# 引数: value
execution_spec_json_nullable() {
  if [ -z "$1" ]; then
    EXECUTION_SPEC_JSON="null"
    return 0
  fi
  execution_spec_json_string "$1"
}

# 文字列の並びを JSON 配列にする(要素順を保つ)。結果は EXECUTION_SPEC_JSON
# 引数: value...
execution_spec_json_array() {
  local value items=""
  for value in "$@"; do
    execution_spec_json_string "$value"
    items+="${items:+, }$EXECUTION_SPEC_JSON"
  done
  EXECUTION_SPEC_JSON="[$items]"
}

# 非負整数の文字列を JSON の数値にする(先頭の 0 を外す。JSON は先頭の 0 を許さない)。結果は EXECUTION_SPEC_JSON
# 引数: digits(job_map_is_valid_hang_detect_limit で検査済みの 0-9 の並び)
execution_spec_json_integer() {
  local digits="$1"
  digits="${digits#"${digits%%[!0]*}"}"
  EXECUTION_SPEC_JSON="${digits:-0}"
}

# run 単位キー rapid_crosscheck_mode の列挙(spec.md「execution-spec.json スキーマ(canonical C1)」: foreground / background / off)。
# 未設定・空・列挙外の値は保存しない(null や既定値で埋めない。呼び出し元が設定エラーにする)
# 引数: value
execution_spec_is_rapid_crosscheck_mode() {
  case "$1" in
    foreground | background | off) return 0 ;;
    *) return 1 ;;
  esac
}

# execution_spec_slot_json の結果(`"<role>": {...}` の 1 行)
EXECUTION_SPEC_SLOT_JSON=""

# SlotSpec を slots.<role> 節にする(キーの並びは canonical C1 の例示の順)。結果は EXECUTION_SPEC_SLOT_JSON
# 引数: role mode host user script work_dir hang_detect_limit_minutes credential_ref map_version impl_version finalized_at
#       [fixed_params の要素...]
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
execution_spec_slot_json() {
  local role="$1" mode="$2" host="$3" user="$4" script="$5" work_dir="$6" hang="$7" credential_ref="$8"
  local map_version="$9" impl_version="${10}" finalized_at="${11}" body
  shift 11
  execution_spec_json_string "$mode"
  body="\"mode\": $EXECUTION_SPEC_JSON"
  execution_spec_json_nullable "$host"
  body+=", \"host\": $EXECUTION_SPEC_JSON"
  execution_spec_json_nullable "$user"
  body+=", \"user\": $EXECUTION_SPEC_JSON"
  execution_spec_json_string "$script"
  body+=", \"script\": $EXECUTION_SPEC_JSON"
  execution_spec_json_string "$work_dir"
  body+=", \"work_dir\": $EXECUTION_SPEC_JSON"
  execution_spec_json_array "$@"
  body+=", \"fixed_params\": $EXECUTION_SPEC_JSON"
  execution_spec_json_integer "$hang"
  body+=", \"hang_detect_limit_minutes\": $EXECUTION_SPEC_JSON"
  execution_spec_json_nullable "$credential_ref"
  body+=", \"credential_ref\": $EXECUTION_SPEC_JSON"
  execution_spec_json_nullable "$map_version"
  body+=", \"map_version\": $EXECUTION_SPEC_JSON"
  execution_spec_json_string "$impl_version"
  body+=", \"impl_version\": $EXECUTION_SPEC_JSON"
  execution_spec_json_string "$finalized_at"
  body+=", \"finalized_at\": $EXECUTION_SPEC_JSON"
  execution_spec_json_string "$role"
  EXECUTION_SPEC_SLOT_JSON="$EXECUTION_SPEC_JSON: {$body}"
}

# execution_spec_new_document の結果(末尾の改行を含まない)
EXECUTION_SPEC_DOCUMENT=""

# run 単位キーと空の slots で新しい文書を作る(ファイルが無いときに最初の runner が書く。parent_run_id は null)。
# rapid_crosscheck_mode は execution_spec_is_rapid_crosscheck_mode で検査済みの値を文字列で転記する。結果は EXECUTION_SPEC_DOCUMENT
# 引数: run_id job_id rapid_crosscheck_mode [PARAM...]
execution_spec_new_document() {
  local run_id="$1" job_id="$2" rapid_crosscheck_mode="$3" document
  shift 3
  execution_spec_json_string "$EXECUTION_SPEC_SCHEMA_VERSION"
  document=$'{\n  "schema_version": '"$EXECUTION_SPEC_JSON"
  execution_spec_json_string "$run_id"
  document+=$',\n  "run_id": '"$EXECUTION_SPEC_JSON"
  document+=$',\n  "parent_run_id": null'
  execution_spec_json_string "$job_id"
  document+=$',\n  "job_id": '"$EXECUTION_SPEC_JSON"
  execution_spec_json_array "$@"
  document+=$',\n  "params": '"$EXECUTION_SPEC_JSON"
  execution_spec_json_string "$rapid_crosscheck_mode"
  document+=$',\n  "rapid_crosscheck_mode": '"$EXECUTION_SPEC_JSON"
  document+=$',\n  "slots": {}\n}'
  EXECUTION_SPEC_DOCUMENT="$document"
}

# ---- 既存の文書の読み取り(節追加の前に、run_id・slots の範囲・slots の直下のキーを調べる) ----

# execution_spec_scan の結果
EXECUTION_SPEC_RUN_ID_TOKEN="" # トップレベルの run_id の値の字面(二重引用符つき。文字列でなければ空)
EXECUTION_SPEC_SLOTS_CLOSE=""  # slots オブジェクトの閉じ括弧 `}` のバイト位置(slots が無ければ空)
EXECUTION_SPEC_SLOTS_MEMBERS=0 # slots の直下の節の数
EXECUTION_SPEC_SLOT_KEYS=()    # slots の直下のキーの字面(二重引用符つき)

# 走査の作業領域
_EXECUTION_SPEC_REST=""
_EXECUTION_SPEC_LENGTH=0
_EXECUTION_SPEC_TOKEN=""
EXECUTION_SPEC_WS_PATTERN=$'^[ \t\n\r]+'
EXECUTION_SPEC_TRAILING_WS_PATTERN=$'[ \t\n\r]+$'
# 文字列の中で生のまま許さないのは JSON の文法と同じく U+0001〜U+001F だけ(DEL は許す。execution_spec_json_string が
# エスケープしない DEL を自分で読み戻せるようにするため)。走査は LC_ALL=C で行い、範囲はバイトで数える
# shellcheck disable=SC1003  # ブラケットの中のバックスラッシュは POSIX ERE では文字そのもの
EXECUTION_SPEC_STRING_PATTERN='^"([^"\'$'\x01''-'$'\x1f'']|\\["\/bfnrt]|\\u[0-9a-fA-F]{4})*"'
EXECUTION_SPEC_NUMBER_PATTERN='^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?'
EXECUTION_SPEC_LITERAL_PATTERN='^(true|false|null)'

# 文字列の字句がエスケープ(バックスラッシュ)を含むか
# 引数: token
_execution_spec_has_escape() {
  case "$1" in
    *\\*) return 0 ;;
    *) return 1 ;;
  esac
}

_execution_spec_skip_ws() {
  if [[ "$_EXECUTION_SPEC_REST" =~ $EXECUTION_SPEC_WS_PATTERN ]]; then
    _EXECUTION_SPEC_REST="${_EXECUTION_SPEC_REST:${#BASH_REMATCH[0]}}"
  fi
}

# 先頭の字句を 1 つ取り出す(パターンに合えば _EXECUTION_SPEC_TOKEN に字面)
# 引数: pattern
_execution_spec_take() {
  if [[ "$_EXECUTION_SPEC_REST" =~ $1 ]]; then
    _EXECUTION_SPEC_TOKEN="${BASH_REMATCH[0]}"
    _EXECUTION_SPEC_REST="${_EXECUTION_SPEC_REST:${#_EXECUTION_SPEC_TOKEN}}"
    return 0
  fi
  return 1
}

# 値を 1 つ読む。depth は値を囲むオブジェクト・配列の深さ、context は slots の値かどうか(slots | 空)
# 戻り値: 0 … 読めた / 1 … JSON として不正
_execution_spec_value() {
  local depth="$1" context="$2"
  _execution_spec_skip_ws
  case "${_EXECUTION_SPEC_REST:0:1}" in
    "{") _execution_spec_object $((depth + 1)) "$context" ;;
    "[") _execution_spec_array $((depth + 1)) ;;
    '"') _execution_spec_take "$EXECUTION_SPEC_STRING_PATTERN" ;;
    *)
      _execution_spec_take "$EXECUTION_SPEC_NUMBER_PATTERN" || _execution_spec_take "$EXECUTION_SPEC_LITERAL_PATTERN"
      ;;
  esac
}

_execution_spec_array() {
  local depth="$1"
  _EXECUTION_SPEC_REST="${_EXECUTION_SPEC_REST:1}"
  _execution_spec_skip_ws
  if [ "${_EXECUTION_SPEC_REST:0:1}" = "]" ]; then
    _EXECUTION_SPEC_REST="${_EXECUTION_SPEC_REST:1}"
    return 0
  fi
  while :; do
    _execution_spec_value "$depth" "" || return 1
    _execution_spec_skip_ws
    case "${_EXECUTION_SPEC_REST:0:1}" in
      ",") _EXECUTION_SPEC_REST="${_EXECUTION_SPEC_REST:1}" ;;
      "]")
        _EXECUTION_SPEC_REST="${_EXECUTION_SPEC_REST:1}"
        return 0
        ;;
      *) return 1 ;;
    esac
  done
}

# オブジェクトを読む。トップレベル(depth 1)の run_id と slots、slots(context=slots の depth 2)の直下のキーと閉じ括弧の位置を控える
_execution_spec_object() {
  local depth="$1" context="$2" key value_context value_first
  _EXECUTION_SPEC_REST="${_EXECUTION_SPEC_REST:1}"
  _execution_spec_skip_ws
  if [ "${_EXECUTION_SPEC_REST:0:1}" != "}" ]; then
    while :; do
      _execution_spec_skip_ws
      _execution_spec_take "$EXECUTION_SPEC_STRING_PATTERN" || return 1
      key="$_EXECUTION_SPEC_TOKEN"
      _execution_spec_skip_ws
      [ "${_EXECUTION_SPEC_REST:0:1}" = ":" ] || return 1
      _EXECUTION_SPEC_REST="${_EXECUTION_SPEC_REST:1}"
      value_context=""
      if [ "$depth" -eq 1 ] && [ "$key" = '"slots"' ]; then
        # slots が 2 つある文書は、どちらに足すか決まらないため不正とする
        [ -z "$EXECUTION_SPEC_SLOTS_CLOSE" ] || return 1
        _execution_spec_skip_ws
        [ "${_EXECUTION_SPEC_REST:0:1}" = "{" ] || return 1
        value_context="slots"
      fi
      # トップレベルのキー(run 単位キーと slots)も runner 自身が書く名前で、エスケープは現れない。
      # 別の表記の slots / run_id を同じキーとみなさず、解釈できない文書として扱う
      if [ "$depth" -eq 1 ] && _execution_spec_has_escape "$key"; then
        return 1
      fi
      if [ "$context" = "slots" ] && [ "$depth" -eq 2 ]; then
        # execution-spec.json は runner 自身が書くファイルで、slots のキー(blue / green)にエスケープは現れない。
        # エスケープを含むキーはデコードして同一視せず、解釈できない文書として扱う(同じ節の重複追加を防ぐ)
        _execution_spec_has_escape "$key" && return 1
        EXECUTION_SPEC_SLOT_KEYS+=("$key")
        EXECUTION_SPEC_SLOTS_MEMBERS=$((EXECUTION_SPEC_SLOTS_MEMBERS + 1))
      fi
      _execution_spec_skip_ws
      value_first="${_EXECUTION_SPEC_REST:0:1}"
      _execution_spec_value "$depth" "$value_context" || return 1
      if [ "$depth" -eq 1 ] && [ "$key" = '"run_id"' ]; then
        # run_id の型は値の先頭の 1 文字で決める(読み終えた後の字句は、配列・オブジェクトなら子要素のもので、親の値ではない)
        EXECUTION_SPEC_RUN_ID_TOKEN=""
        if [ "$value_first" = '"' ]; then
          # run_id(facade が発行する英数字・_・- の並び)にエスケープは現れない。含むものは解釈できない文書とする
          _execution_spec_has_escape "$_EXECUTION_SPEC_TOKEN" && return 1
          EXECUTION_SPEC_RUN_ID_TOKEN="$_EXECUTION_SPEC_TOKEN"
        fi
      fi
      _execution_spec_skip_ws
      case "${_EXECUTION_SPEC_REST:0:1}" in
        ",") _EXECUTION_SPEC_REST="${_EXECUTION_SPEC_REST:1}" ;;
        "}") break ;;
        *) return 1 ;;
      esac
    done
  fi
  if [ "$context" = "slots" ] && [ "$depth" -eq 2 ]; then
    EXECUTION_SPEC_SLOTS_CLOSE=$((_EXECUTION_SPEC_LENGTH - ${#_EXECUTION_SPEC_REST}))
  fi
  _EXECUTION_SPEC_REST="${_EXECUTION_SPEC_REST:1}"
  return 0
}

# 既存の文書を読み、トップレベルがオブジェクトの JSON であること・slots オブジェクトがあること・run_id が期待どおりであることを確かめる。
# 結果は EXECUTION_SPEC_SLOTS_CLOSE / EXECUTION_SPEC_SLOTS_MEMBERS / EXECUTION_SPEC_SLOT_KEYS
# 引数: document run_id(期待する値)
# 戻り値: 0 … 節を足せる文書 / 1 … 解析できない・slots が無い・run_id が一致しない
execution_spec_scan() {
  local document="$1" run_id="$2"
  local LC_ALL=C
  EXECUTION_SPEC_RUN_ID_TOKEN=""
  EXECUTION_SPEC_SLOTS_CLOSE=""
  EXECUTION_SPEC_SLOTS_MEMBERS=0
  EXECUTION_SPEC_SLOT_KEYS=()
  _EXECUTION_SPEC_REST="$document"
  _EXECUTION_SPEC_LENGTH="${#document}"
  _execution_spec_skip_ws
  [ "${_EXECUTION_SPEC_REST:0:1}" = "{" ] || return 1
  _execution_spec_object 1 "" || return 1
  _execution_spec_skip_ws
  [ -z "$_EXECUTION_SPEC_REST" ] || return 1
  [ -n "$EXECUTION_SPEC_SLOTS_CLOSE" ] || return 1
  execution_spec_json_string "$run_id"
  [ "$EXECUTION_SPEC_RUN_ID_TOKEN" = "$EXECUTION_SPEC_JSON" ]
}

# 条件「実行設定の確定条件」: slots の直下に role の節があるか(execution_spec_scan の後に呼ぶ。内容は比較しない)
# 引数: role
execution_spec_has_slot() {
  local key
  for key in ${EXECUTION_SPEC_SLOT_KEYS[@]+"${EXECUTION_SPEC_SLOT_KEYS[@]}"}; do
    if [ "$key" = "\"$1\"" ]; then
      return 0
    fi
  done
  return 1
}

# 計算ルール「節追加」: 既存の slots オブジェクトの末尾に節を足す。閉じ括弧より前(既存の節と run 単位キー)と後ろは
# バイト列のまま残す(閉じ括弧の直前の空白だけを整える)。execution_spec_scan の後に呼ぶ。結果は EXECUTION_SPEC_DOCUMENT
# 引数: document slot_json(execution_spec_slot_json の結果)
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
execution_spec_append_slot() {
  local document="$1" slot_json="$2" head tail separator=""
  local LC_ALL=C
  head="${document:0:EXECUTION_SPEC_SLOTS_CLOSE}"
  tail="${document:EXECUTION_SPEC_SLOTS_CLOSE}"
  # 閉じ括弧の直前の空白(改行・字下げ)を外してから足す
  if [[ "$head" =~ $EXECUTION_SPEC_TRAILING_WS_PATTERN ]]; then
    head="${head:0:${#head}-${#BASH_REMATCH[0]}}"
  fi
  if [ "$EXECUTION_SPEC_SLOTS_MEMBERS" -gt 0 ]; then
    separator=","
  fi
  EXECUTION_SPEC_DOCUMENT="$head$separator"$'\n    '"$slot_json"$'\n  '"$tail"
}
