#!/usr/bin/env bash
# domain: 復元起動(--execution-spec)で読む ExecutionSpec の値の取り出しと検証(純粋関数。jq 非依存)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/
#       tier-facade.md「UC ロジック」バリデーション(slots.<role> の必須フィールド mode / host / user / script / work_dir / fixed_params と
#       run 単位の params。host / user はキーが存在し値は null 可。片方だけ null は不正)/
#       spec.md「分岐条件一覧」(リランの実行設定復元 / 引数連結規則)/
#       _cross-cutting/api/cli-command-contract.yaml commands「$BLUE_RUNNER / $GREEN_RUNNER」options
#       (--run-id / --job-id は spec の run_id / job_id と一致必須)、exit_codes の 2(spec なし・run_id 不一致・欠落)、artifact_layout.execution_spec_rules
# この層は I/O を持たない。結果はグローバル変数で返す(サブシェルを使わない)。
# 依存: domain/execution_spec.sh(字句のパターン EXECUTION_SPEC_*_PATTERN)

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

# 道筋の値が文字列だけの配列なら、要素を EXECUTION_SPEC_READ_LIST に載せる
# 引数: key...
# 戻り値: 0 … 載せた / 1 … 配列でない・文字列でない要素がある
EXECUTION_SPEC_READ_LIST=()
execution_spec_read_string_list() {
  local index=0 count
  EXECUTION_SPEC_READ_LIST=()
  execution_spec_read_get "$@"
  [ "$EXECUTION_SPEC_READ_TYPE" = a ] || return 1
  count="$EXECUTION_SPEC_READ_VALUE"
  while [ "$index" -lt "$count" ]; do
    execution_spec_read_get "$@" "$index"
    [ "$EXECUTION_SPEC_READ_TYPE" = s ] || return 1
    EXECUTION_SPEC_READ_LIST+=("$EXECUTION_SPEC_READ_VALUE")
    index=$((index + 1))
  done
  return 0
}

# ---- 復元起動の検証(execution_spec_read の後に呼ぶ) ----

# execution_spec_restore の結果。host / user / parent_run_id の null は空文字
EXECUTION_SPEC_RESTORE_MODE=""
EXECUTION_SPEC_RESTORE_HOST=""
EXECUTION_SPEC_RESTORE_USER=""
EXECUTION_SPEC_RESTORE_SCRIPT=""
EXECUTION_SPEC_RESTORE_WORK_DIR=""
EXECUTION_SPEC_RESTORE_PARENT_RUN_ID=""
EXECUTION_SPEC_RESTORE_FIXED_PARAMS=()
EXECUTION_SPEC_RESTORE_PARAMS=()
# 最初の違反(`missing=<項目>` … 欠落・空・片方だけ null / `mismatch=<項目>` … 引数と一致しない / `invalid=<項目>` … 型・値が違う)
EXECUTION_SPEC_RESTORE_VIOLATION=""

# 違反を控えて 1 を返す
# 引数: kind(missing|mismatch|invalid) field
_execution_spec_restore_violation() {
  EXECUTION_SPEC_RESTORE_VIOLATION="$1=$2"
  return 1
}

# 文字列でなければならない項目を読む(結果は EXECUTION_SPEC_READ_VALUE)
# 引数: field key...
# 戻り値: 0 … 文字列 / 1 … 欠落(missing)・文字列でない(invalid)
_execution_spec_restore_string() {
  local field="$1"
  shift
  execution_spec_read_get "$@"
  case "$EXECUTION_SPEC_READ_TYPE" in
    s) return 0 ;;
    "") _execution_spec_restore_violation missing "$field" ;;
    *) _execution_spec_restore_violation invalid "$field" ;;
  esac
}

# 文字列か null でなければならない項目を読む(null は空文字。空文字の値は受け付けない)
# 引数: field key...
_execution_spec_restore_nullable() {
  local field="$1"
  shift
  execution_spec_read_get "$@"
  case "$EXECUTION_SPEC_READ_TYPE" in
    z) EXECUTION_SPEC_READ_VALUE="" ;;
    s) [ -n "$EXECUTION_SPEC_READ_VALUE" ] || _execution_spec_restore_violation invalid "$field" ;;
    "") _execution_spec_restore_violation missing "$field" ;;
    *) _execution_spec_restore_violation invalid "$field" ;;
  esac
}

# 条件「リランの実行設定復元」: 読んだ文書から、自 slot の mode・実行先・固定引数と run 単位の params・parent_run_id を取り出す。
# 検査の順: run_id → job_id → parent_run_id → params → slots.<role> → mode → host → user → host / user の片方だけ null →
# script → work_dir → fixed_params。最初の違反を EXECUTION_SPEC_RESTORE_VIOLATION に載せる
# 引数: run_id job_id role
# 戻り値: 0 … EXECUTION_SPEC_RESTORE_* に載せた / 1 … 違反
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
execution_spec_restore() {
  local run_id="$1" job_id="$2" role="$3"
  EXECUTION_SPEC_RESTORE_MODE=""
  EXECUTION_SPEC_RESTORE_HOST=""
  EXECUTION_SPEC_RESTORE_USER=""
  EXECUTION_SPEC_RESTORE_SCRIPT=""
  EXECUTION_SPEC_RESTORE_WORK_DIR=""
  EXECUTION_SPEC_RESTORE_PARENT_RUN_ID=""
  EXECUTION_SPEC_RESTORE_FIXED_PARAMS=()
  EXECUTION_SPEC_RESTORE_PARAMS=()
  EXECUTION_SPEC_RESTORE_VIOLATION=""

  _execution_spec_restore_string run_id run_id || return 1
  [ "$EXECUTION_SPEC_READ_VALUE" = "$run_id" ] || _execution_spec_restore_violation mismatch run_id || return 1
  _execution_spec_restore_string job_id job_id || return 1
  [ "$EXECUTION_SPEC_READ_VALUE" = "$job_id" ] || _execution_spec_restore_violation mismatch job_id || return 1

  # parent_run_id はリラン由来の run だけが持つ(通常起動の文書は null)。キーが無い文書は null と同じに扱う
  execution_spec_read_get parent_run_id
  case "$EXECUTION_SPEC_READ_TYPE" in
    "" | z) ;;
    s)
      [ -n "$EXECUTION_SPEC_READ_VALUE" ] || _execution_spec_restore_violation invalid parent_run_id || return 1
      EXECUTION_SPEC_RESTORE_PARENT_RUN_ID="$EXECUTION_SPEC_READ_VALUE"
      ;;
    *) _execution_spec_restore_violation invalid parent_run_id || return 1 ;;
  esac

  execution_spec_read_get params
  [ -n "$EXECUTION_SPEC_READ_TYPE" ] || _execution_spec_restore_violation missing params || return 1
  execution_spec_read_string_list params || _execution_spec_restore_violation invalid params || return 1
  EXECUTION_SPEC_RESTORE_PARAMS=(${EXECUTION_SPEC_READ_LIST[@]+"${EXECUTION_SPEC_READ_LIST[@]}"})

  execution_spec_read_get slots "$role"
  case "$EXECUTION_SPEC_READ_TYPE" in
    o) ;;
    "") _execution_spec_restore_violation missing "slots.$role" || return 1 ;;
    *) _execution_spec_restore_violation invalid "slots.$role" || return 1 ;;
  esac

  _execution_spec_restore_string mode slots "$role" mode || return 1
  case "$EXECUTION_SPEC_READ_VALUE" in
    foreground | background) ;;
    *) _execution_spec_restore_violation invalid mode || return 1 ;;
  esac
  EXECUTION_SPEC_RESTORE_MODE="$EXECUTION_SPEC_READ_VALUE"

  _execution_spec_restore_nullable host slots "$role" host || return 1
  EXECUTION_SPEC_RESTORE_HOST="$EXECUTION_SPEC_READ_VALUE"
  _execution_spec_restore_nullable user slots "$role" user || return 1
  EXECUTION_SPEC_RESTORE_USER="$EXECUTION_SPEC_READ_VALUE"
  # host / user は両方 null(ローカル実行)か両方あり(SSH 実行)。片方だけ null は、null の側を欠落として報告する
  if [ -z "$EXECUTION_SPEC_RESTORE_HOST" ] && [ -n "$EXECUTION_SPEC_RESTORE_USER" ]; then
    _execution_spec_restore_violation missing host || return 1
  fi
  if [ -n "$EXECUTION_SPEC_RESTORE_HOST" ] && [ -z "$EXECUTION_SPEC_RESTORE_USER" ]; then
    _execution_spec_restore_violation missing user || return 1
  fi

  _execution_spec_restore_string script slots "$role" script || return 1
  [ -n "$EXECUTION_SPEC_READ_VALUE" ] || _execution_spec_restore_violation missing script || return 1
  EXECUTION_SPEC_RESTORE_SCRIPT="$EXECUTION_SPEC_READ_VALUE"
  _execution_spec_restore_string work_dir slots "$role" work_dir || return 1
  [ -n "$EXECUTION_SPEC_READ_VALUE" ] || _execution_spec_restore_violation missing work_dir || return 1
  EXECUTION_SPEC_RESTORE_WORK_DIR="$EXECUTION_SPEC_READ_VALUE"

  execution_spec_read_get slots "$role" fixed_params
  [ -n "$EXECUTION_SPEC_READ_TYPE" ] || _execution_spec_restore_violation missing fixed_params || return 1
  execution_spec_read_string_list slots "$role" fixed_params || _execution_spec_restore_violation invalid fixed_params || return 1
  EXECUTION_SPEC_RESTORE_FIXED_PARAMS=(${EXECUTION_SPEC_READ_LIST[@]+"${EXECUTION_SPEC_READ_LIST[@]}"})
  return 0
}
