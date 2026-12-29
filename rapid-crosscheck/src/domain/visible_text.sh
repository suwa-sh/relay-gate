#!/usr/bin/env bash
# domain: 出力に使う値の制御文字を可視表記にする。
# 仕様: _cross-cutting/api/cli-command-contract.yaml conventions.output_format.control_chars
#       (改行 → `\n`、タブ → `\t`、ほかの制御文字と C1 制御文字 → `\u00XX`。バックスラッシュはそのまま)

# 引数: text。結果は VISIBLE_TEXT
VISIBLE_TEXT=""
visible_text() {
  local LC_ALL=C code char shown
  VISIBLE_TEXT="$1"
  if [[ "$VISIBLE_TEXT" != *[$'\x01'-$'\x1f'$'\x7f'$'\xc2']* ]]; then
    return 0
  fi
  VISIBLE_TEXT="${VISIBLE_TEXT//$'\n'/\\n}"
  VISIBLE_TEXT="${VISIBLE_TEXT//$'\t'/\\t}"
  for ((code = 1; code < 160; code++)); do
    if [ "$code" -ge 32 ] && [ "$code" -lt 127 ]; then
      continue
    fi
    printf -v shown '\\x%02x' "$code"
    if [ "$code" -ge 128 ]; then
      shown="\\xc2$shown"
    fi
    printf -v char '%b' "$shown"
    printf -v shown '\\u%04x' "$code"
    VISIBLE_TEXT="${VISIBLE_TEXT//"$char"/"$shown"}"
  done
}
