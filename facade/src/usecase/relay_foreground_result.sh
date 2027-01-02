#!/usr/bin/env bash
# usecase: RelayForegroundResultCommand(確定した Runner Result の検証と中継)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/
#       spec.md「処理フロー」「分岐条件一覧」「計算ルール一覧」「状態遷移一覧」/ tier-facade.md「出力契約」「UC ロジック」/
#       _cross-cutting/api/cli-command-contract.yaml commands の facade.sh(exit_codes / execution_log)
# 流れ: 3 ファイルの完備確認 → stdout.log を全量 → stderr.log を全量 → exitcode.txt の値。
# background slot と速報クロスチェックの結果は読まない・待たない。relay-gate 自身の info は実行ログにだけ出す。
# 依存: domain/cli_field.sh, domain/relay_gate_clock.sh, repository/runner_result_repo.sh,
#       gateway/execution_log.sh, presentation/scheduler_response.sh

RELAY_FOREGROUND_RESULT_EXIT_INCOMPLETE=6

# RelayForegroundResultCommand
# 引数: run_id role role_dir
# 戻り値: exitcode.txt の値 / 6(Runner Result が完備していない。何も中継しない)
relay_foreground_result() {
  local run_id="$1" role="$2" role_dir="$3"
  local message exit_code started_ms relayed=true

  RELAY_FOREGROUND_RESULT_RELAYED=false
  RELAY_FOREGROUND_RESULT_VALID=false
  if ! runner_result_repo_load_foreground "$role_dir"; then
    message="foreground runner result incomplete run_id=$run_id role=$role"
    cli_field_safe_text "$role_dir"
    printf 'error: %s\n' "$message" >&2
    printf 'artifact_dir: %s\n' "$CLI_FIELD_SAFE_TEXT" >&2
    execution_log_write "$run_id" ERROR "$message artifact_dir: $CLI_FIELD_SAFE_TEXT"
    return "$RELAY_FOREGROUND_RESULT_EXIT_INCOMPLETE"
  fi
  # shellcheck disable=SC2034  # relay_result.sh が読む
  RELAY_FOREGROUND_RESULT_VALID=true
  exit_code="$RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE"
  execution_log_write "$run_id" INFO "foreground finished slot=$role exit_code=$exit_code"

  execution_log_write "$run_id" INFO "relay started run_id=$run_id role=$role exit_code=$exit_code stdout_bytes=$RUNNER_RESULT_REPO_FOREGROUND_STDOUT_BYTES stderr_bytes=$RUNNER_RESULT_REPO_FOREGROUND_STDERR_BYTES"
  relay_gate_clock_now_ms
  started_ms="$RELAY_GATE_CLOCK_MS"
  # 中継順序: stdout を先に全量、次に stderr を全量。流し始めた後の失敗は取り消せないため、ERROR を残して終了コードは変えない
  if ! relay_stdout "$RUNNER_RESULT_REPO_FOREGROUND_STDOUT"; then
    relayed=false
    execution_log_write "$run_id" ERROR "relay failed run_id=$run_id role=$role file=$FILESYSTEM_ADAPTER_STDOUT_FILE"
  fi
  if ! relay_stderr "$RUNNER_RESULT_REPO_FOREGROUND_STDERR"; then
    relayed=false
    execution_log_write "$run_id" ERROR "relay failed run_id=$run_id role=$role file=$FILESYSTEM_ADAPTER_STDERR_FILE"
  fi
  relay_gate_clock_now_ms
  execution_log_write "$run_id" INFO "relay finished run_id=$run_id duration_ms=$((RELAY_GATE_CLOCK_MS - started_ms))"

  # shellcheck disable=SC2034  # relay_result.sh が読む
  RELAY_FOREGROUND_RESULT_RELAYED="$relayed"
  relay_exit_code "$exit_code"
}
