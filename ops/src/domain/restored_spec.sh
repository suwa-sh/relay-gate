#!/usr/bin/env bash
# domain: 元の execution-spec.json から、新しい run の execution-spec.json を作る(純粋関数。条件「リランの実行設定復元」)。
# 仕様: docs/specs/latest/実行復旧業務/background 側リランフロー/元の execution-spec.json から復元して新しい run_id で起動する/tier-ops.md
# run_id・parent_run_id・restored_at だけを書き換え、ほかは元の文書の字面を変えない(最新のジョブマップは読まない)。
# 文書は execution_spec_read で読み終えていること(字句は正しいことが分かっている)。
# 依存: domain/execution_spec_reader.sh
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 復元に要るキーのうち、無いもの(空白区切り。揃っていれば空)
# 引数: role
RESTORED_SPEC_MISSING=""
restored_spec_check_keys() {
  local key
  RESTORED_SPEC_MISSING=""
  for key in job_id params; do
    execution_spec_read_get "$key"
    [ -n "$EXECUTION_SPEC_READ_TYPE" ] || RESTORED_SPEC_MISSING+=" $key"
  done
  for key in host user script work_dir fixed_params hang_detect_limit_minutes impl_version; do
    execution_spec_read_get slots "$1" "$key"
    [ -n "$EXECUTION_SPEC_READ_TYPE" ] || RESTORED_SPEC_MISSING+=" slots.$1.$key"
  done
  RESTORED_SPEC_MISSING="${RESTORED_SPEC_MISSING# }"
  [ -z "$RESTORED_SPEC_MISSING" ]
}

# 文書の最初の `"key": 値` を、値の前・値・値の後ろに分ける。文字列の中の二重引用符は必ずエスケープされるため、`"key"` に `:` が続く字面はキーにしか現れない
# 引数: document key
# 戻り値: 0 … 分けた(RESTORED_SPEC_BEFORE / _VALUE / _AFTER)/ 1 … キーが無い
RESTORED_SPEC_BEFORE=""
RESTORED_SPEC_VALUE=""
RESTORED_SPEC_AFTER=""
restored_spec_split() {
  local LC_ALL=C document="$1" matched
  [[ "$document" =~ \"$2\"[[:space:]]*:[[:space:]]* ]] || return 1
  matched="${BASH_REMATCH[0]}"
  RESTORED_SPEC_BEFORE="${document%%"$matched"*}$matched"
  document="${document#*"$matched"}"
  _EXECUTION_SPEC_READ_REST="$document"
  _execution_spec_read_value "$EXECUTION_SPEC_READ_SEPARATOR$EXECUTION_SPEC_READ_SEPARATOR$2" || return 1
  RESTORED_SPEC_AFTER="$_EXECUTION_SPEC_READ_REST"
  RESTORED_SPEC_VALUE="${document:0:${#document}-${#RESTORED_SPEC_AFTER}}"
}

# 結果: RESTORED_SPEC_DOCUMENT(末尾の改行を含まない)と RESTORED_SPEC_PARAMS(params の JSON の字面)
# 引数: document new_run_id source_run_id restored_at(UTC、Z 付き)
# 戻り値: 0 … 作った / 1 … 作れない
RESTORED_SPEC_DOCUMENT=""
RESTORED_SPEC_PARAMS=""
restored_spec_build() {
  local document="$1" key value
  local -A values=(["run_id"]="\"$2\"" ["parent_run_id"]="\"$3\"" ["restored_at"]="\"$4\"")
  restored_spec_split "$document" params || return 1
  RESTORED_SPEC_PARAMS="$RESTORED_SPEC_VALUE"
  execution_spec_read "$document" || return 1
  for key in run_id parent_run_id restored_at; do
    value="${values["$key"]}"
    if restored_spec_split "$document" "$key"; then
      document="$RESTORED_SPEC_BEFORE$value$RESTORED_SPEC_AFTER"
    else
      # 初回の実行の文書には restored_at が無い。run_id の直後に足す
      restored_spec_split "$document" run_id || return 1
      document="$RESTORED_SPEC_BEFORE$RESTORED_SPEC_VALUE"$',\n'"  \"$key\": $value$RESTORED_SPEC_AFTER"
    fi
    # 作った文書を読み直して、書き換えた値がトップレベルにあることを確かめる
    execution_spec_read "$document" || return 1
    execution_spec_read_get "$key"
    [ "\"$EXECUTION_SPEC_READ_VALUE\"" = "$value" ] || return 1
  done
  RESTORED_SPEC_DOCUMENT="${document%$'\n'}"
}
