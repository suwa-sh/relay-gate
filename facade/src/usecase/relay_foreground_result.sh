#!/usr/bin/env bash
# usecase: RelayForegroundResultCommand(facade.sh の中継の段。foreground の wait が戻った後に続けて実行する)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/
#       spec.md「処理フロー」「分岐条件一覧」「計算ルール一覧」「状態遷移一覧」/ tier-facade.md「出力契約」「UC ロジック」/
#       _cross-cutting/api/cli-command-contract.yaml commands の facade.sh(exit_codes / execution_log)
# 流れ: 3 ファイルの完備確認 → stdout.log を全量 → stderr.log を全量 →(off 以外)parallel_runs を RUNNING → COMPLETED → exitcode.txt の値。
# background slot と速報クロスチェックの結果は読まない・待たない。relay-gate 自身の info は実行ログにだけ出す。
# 依存: domain/cli_field.sh, domain/relay_gate_clock.sh, domain/parallel_run.sh, repository/runner_result_repo.sh,
#       repository/parallel_run_repo.sh, gateway/execution_log.sh, presentation/scheduler_response.sh(spec.md「データフロー」の中継依頼)

RELAY_FOREGROUND_RESULT_EXIT_INCOMPLETE=6

# RelayForegroundResultCommand
# 引数: run_id role role_dir rapid_crosscheck_mode conn_ref(off のときは空)
# 戻り値: exitcode.txt の値 / 6(Runner Result が完備していない。何も中継しない)
relay_foreground_result() {
  local run_id="$1" role="$2" role_dir="$3" rapid_crosscheck_mode="$4" conn_ref="$5"
  local message exit_code started_ms relayed=true

  if ! runner_result_repo_load_foreground "$role_dir"; then
    message="foreground runner result incomplete run_id=$run_id role=$role"
    cli_field_safe_text "$role_dir"
    printf 'error: %s\n' "$message" >&2
    printf 'artifact_dir: %s\n' "$CLI_FIELD_SAFE_TEXT" >&2
    execution_log_write "$run_id" ERROR "$message artifact_dir: $CLI_FIELD_SAFE_TEXT"
    return "$RELAY_FOREGROUND_RESULT_EXIT_INCOMPLETE"
  fi
  exit_code="$RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE"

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

  # 中継完了で RUNNING → COMPLETED(条件付き UPDATE)。失敗・0 件は実行ログ ERROR だけで、終了コードは変えない。
  # 中継が途中で失敗したときは完了していないため遷移させない
  if [ "$relayed" = true ] && parallel_run_completes_on_relay "$rapid_crosscheck_mode"; then
    relay_gate_clock_now
    relay_gate_clock_format_datetime "$RELAY_GATE_CLOCK_EPOCH"
    if parallel_run_repo_mark_completed "$conn_ref" "$run_id" "$RELAY_GATE_CLOCK_TEXT"; then
      execution_log_write "$run_id" INFO "parallel_run status changed from=$PARALLEL_RUN_STATUS_RUNNING to=$PARALLEL_RUN_STATUS_COMPLETED run_id=$run_id"
    else
      execution_log_write "$run_id" ERROR "management db update failed table=parallel_runs run_id=$run_id"
    fi
  fi

  relay_exit_code "$exit_code"
}
