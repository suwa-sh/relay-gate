#!/usr/bin/env bash
# domain: background-rerun.sh のリランの可否(条件「リラン事前検証」)と、不可のときの理由・対処の文言。
# 仕様: docs/specs/latest/実行復旧業務/background 側リランフロー/リラン対象を検証する/tier-ops.md「事前検証表」「出力契約」
# この層は I/O を持たない。
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 不可の理由コード(可なら空)と、対処の 1 行
RERUN_DECISION_REASON=""
RERUN_DECISION_HINT=""
RERUN_DECISION_HINT_SCHEDULER="hint: rerun the scheduler job instead (foreground slot / final crosscheck are not handled by background-rerun.sh)"

# 引数: run_id role mode(foreground|background|off) status(SUCCEEDED|FAILED|ABORTED|RUNNING。未起動・off は `-`)
# 戻り値: 0 … リランできる / 1 … できない
rerun_decision_check_slot() {
  RERUN_DECISION_REASON=""
  RERUN_DECISION_HINT=""
  if [ "$3" != background ]; then
    RERUN_DECISION_REASON=mode_not_background
    RERUN_DECISION_HINT="$RERUN_DECISION_HINT_SCHEDULER"
    return 1
  fi
  case "$4" in
    SUCCEEDED | FAILED | ABORTED) return 0 ;;
    RUNNING)
      RERUN_DECISION_REASON=source_running
      RERUN_DECISION_HINT="hint: abort the run with abort-$2.sh --run-id $1 before rerun"
      ;;
    *)
      RERUN_DECISION_REASON=source_not_started
      RERUN_DECISION_HINT="hint: source run has not started; rerun the scheduler job instead"
      ;;
  esac
  return 1
}

# 引数: run_id status(速報比較の依頼の状態。依頼が無ければ空)
# 戻り値: 0 … リランできる / 1 … できない
rerun_decision_check_request() {
  RERUN_DECISION_REASON=""
  RERUN_DECISION_HINT=""
  case "$2" in
    SUCCEEDED | FAILED | ABORTED) return 0 ;;
    RUNNING)
      RERUN_DECISION_REASON=request_running
      RERUN_DECISION_HINT="hint: abort the request with abort-rapid-crosscheck.sh --run-id $1 before rerun"
      ;;
    "")
      RERUN_DECISION_REASON=request_not_found
      RERUN_DECISION_HINT="hint: rapid crosscheck request is created only when both slots succeeded"
      ;;
    *)
      RERUN_DECISION_REASON=request_not_terminal
      RERUN_DECISION_HINT="hint: request is still queued; wait for the worker or abort it with abort-rapid-crosscheck.sh --run-id $1 before rerun"
      ;;
  esac
  return 1
}
