#!/usr/bin/env bash
# repository: 検証側(background)の実行の進み具合を、run ディレクトリの記録だけから読む(管理 DB が止まっていても使える)。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules.background_order(targets / results)
# 検証の順番を決める facade と、検証の終わりを待つ確報が、同じファイルを写して持つ(ティアは互いのシェルファイルを読み込まない。
# arch CTR-007。同じであることは test/domain/shared_copies.bats が確かめる)。
# 書き込まない。この層はメッセージを出さない。
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

BACKGROUND_PROGRESS_RUN_ID_PATTERN='^[0-9]{8}T[0-9]{6}-[A-Za-z0-9_-]+-[0-9a-f]{8}$'
# リランの記録をたどる上限(記録が輪になっていても終わる)
BACKGROUND_PROGRESS_RERUN_DEPTH=100

BACKGROUND_PROGRESS_LINE=""
# 引数: file
background_progress_read_line() {
  BACKGROUND_PROGRESS_LINE=""
  { IFS= read -r BACKGROUND_PROGRESS_LINE <"$1"; } 2>/dev/null || true
}

# 本番が始まっている run を run_id の昇順に集める。リランで作られた run は本番が無いため入らない
# (リランの結果は、元の run から rerun-run-id.txt をたどって読む)
# 引数: facade_dir oldest(この文字列より前の run_id は見ない)
# 結果: BACKGROUND_PROGRESS_RUN_IDS と、同じ添字の _FOREGROUNDS(blue | green)
BACKGROUND_PROGRESS_RUN_IDS=()
BACKGROUND_PROGRESS_FOREGROUNDS=()
background_progress_scan() {
  local path run_id
  BACKGROUND_PROGRESS_RUN_IDS=()
  BACKGROUND_PROGRESS_FOREGROUNDS=()
  for path in "$1"/*; do
    run_id="${path##*/}"
    if [[ "$run_id" < "$2" ]] || [[ ! "$run_id" =~ $BACKGROUND_PROGRESS_RUN_ID_PATTERN ]]; then
      continue
    fi
    background_progress_read_line "$path/running.lock"
    if { [ "$BACKGROUND_PROGRESS_LINE" = blue ] || [ "$BACKGROUND_PROGRESS_LINE" = green ]; } \
      && [ -e "$path/$BACKGROUND_PROGRESS_LINE/started-at.txt" ]; then
      BACKGROUND_PROGRESS_RUN_IDS+=("$run_id")
      BACKGROUND_PROGRESS_FOREGROUNDS+=("$BACKGROUND_PROGRESS_LINE")
    fi
  done
}

# 1 つの検証側の結果を読む。リランがあれば最後のリランまでたどり、動いていれば running、途中のどれかが成功していれば succeeded とする
# 引数: facade_dir run_id role start_limit_sec(role のディレクトリができてから、何も始まらないと判断するまでの秒数)
# 結果: BACKGROUND_PROGRESS_RESULT = succeeded | failed | aborted | skipped | not-started | running
BACKGROUND_PROGRESS_RESULT=""
background_progress_read() {
  local dir="$1/$2/$3" depth succeeded=false
  for ((depth = 0; depth < BACKGROUND_PROGRESS_RERUN_DEPTH; depth++)); do
    background_progress_read_role "$dir" "$4"
    if [ "$BACKGROUND_PROGRESS_RESULT" = succeeded ]; then
      succeeded=true
    fi
    background_progress_read_line "$dir/rerun-run-id.txt"
    if [[ ! "$BACKGROUND_PROGRESS_LINE" =~ $BACKGROUND_PROGRESS_RUN_ID_PATTERN ]]; then
      break
    fi
    dir="$1/$BACKGROUND_PROGRESS_LINE/$3"
  done
  if [ "$BACKGROUND_PROGRESS_RESULT" != running ] && [ "$succeeded" = true ]; then
    BACKGROUND_PROGRESS_RESULT=succeeded
  fi
}

# 引数: role_dir start_limit_sec
background_progress_read_role() {
  local modified
  if [ -e "$1/aborted.txt" ]; then
    BACKGROUND_PROGRESS_RESULT=aborted
  elif [ -e "$1/exitcode.txt" ]; then
    BACKGROUND_PROGRESS_RESULT=failed
    background_progress_read_line "$1/exitcode.txt"
    if [ "$BACKGROUND_PROGRESS_LINE" = 0 ] && [ ! -e "$1/outcome.txt" ]; then
      BACKGROUND_PROGRESS_RESULT=succeeded
    fi
  elif [ -e "$1/skipped.txt" ]; then
    BACKGROUND_PROGRESS_RESULT=skipped
  elif [ -e "$1/started-at.txt" ] || [ -e "$1/waiting.txt" ]; then
    BACKGROUND_PROGRESS_RESULT=running
  else
    # 始める側が消えた run を、上限いっぱいまで待たない
    BACKGROUND_PROGRESS_RESULT=not-started
    if modified="$(stat -c %Y -- "$1" 2>/dev/null)" && [ $((EPOCHSECONDS - modified)) -le "$2" ]; then
      BACKGROUND_PROGRESS_RESULT=running
    fi
  fi
}
