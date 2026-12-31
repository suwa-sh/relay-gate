#!/usr/bin/env bash
# domain: 中止できるかの判定と、停止確認の文言。
# 仕様: _cross-cutting/api/cli-command-contract.yaml commands の abort-blue.sh / abort-green.sh / abort-rapid-crosscheck.sh /
#       abort-final-crosscheck.sh・shared_rules.stop_processing・conventions(停止確認のプロンプト)
# この層は I/O を持たない。
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

ABORT_NONE="-"
ABORT_PROMPT_STOP='対象ジョブを停止しますか？ [yes/no]: '
ABORT_PROMPT_KILLED='対象ジョブのプロセスは強制終了してありますか？ [yes/no]: '

# slot を中止できるか(動かした slot で、まだ終わっていないものだけ)
# 引数: mode(foreground|background|off) status
abort_decision_slot_is_abortable() {
  { [ "$1" = foreground ] || [ "$1" = background ]; } && [ "$2" = RUNNING ]
}

# 比較の依頼を中止できるか(確報の未着手の依頼は、同じジョブの runner が待っているので中止しない)
# 引数: role(rapid-crosscheck|final-crosscheck) status
abort_decision_request_is_abortable() {
  case "$1:$2" in
    rapid-crosscheck:REQUESTED | rapid-crosscheck:CLAIMED | rapid-crosscheck:RUNNING | final-crosscheck:RUNNING) return 0 ;;
  esac
  return 1
}

# 停止確認の文言を ABORT_PROMPT に載せる。止まったことを確かめられなかった slot と、比較の依頼では、運用者が止めたことを確かめる
# 引数: role outcome(slot の outcome.txt の値。空可)
ABORT_PROMPT=""
abort_decision_prompt() {
  ABORT_PROMPT="$ABORT_PROMPT_STOP"
  if [ "$1" = rapid-crosscheck ] || [ "$1" = final-crosscheck ] || [ "$2" = stop-unconfirmed ]; then
    ABORT_PROMPT="$ABORT_PROMPT_KILLED"
  fi
}

# 肯定の応答か(小文字の yes だけ)
# 引数: answer
abort_decision_is_yes() {
  [ "$1" = yes ]
}
