#!/usr/bin/env bash
# usecase: 中止のコマンドに共通の部分(設定の読み取り、停止確認、結果の出力)。
# 仕様: docs/specs/latest/実行復旧業務/実行中止フロー/現在状態を確認して停止確認に応答する/tier-ops.md
# 依存: domain(visible_text / abort_decision / relay_gate_clock)、repository(env_file)、gateway(execution_log)、usecase(command_config)

# 管理 DB の 1 回の処理を打ち切る秒数(仮置き)
# shellcheck disable=SC2034  # ほかの usecase が読む
CONFIRM_STOP_DB_LIMIT_SEC=30
# 管理 DB の接続の参照名(空なら管理 DB を使わない)と、出力に使う表記
CONFIRM_STOP_CONN_REF=""
CONFIRM_STOP_SHOWN_CONN_REF=""
CONFIRM_STOP_OPERATOR=""
# 実行ログに残す応答(yes / no / yes(--yes))
CONFIRM_STOP_ANSWER=""

# 操作した人を控え、始まりを実行ログに残す
# 引数: run_id role
confirm_stop_begin() {
  CONFIRM_STOP_OPERATOR="$(id -un 2>/dev/null)" || CONFIRM_STOP_OPERATOR="$UID"
  execution_log_write "$1" INFO "abort requested operator=$CONFIRM_STOP_OPERATOR run_id=$1 role=$2"
}

# 接続の参照名を、読み込んだ設定(env_file)から控える
# 引数: key
# 戻り値: 1 … 無い・空
confirm_stop_take_conn_ref() {
  CONFIRM_STOP_CONN_REF="${ENV_FILE_VALUES["k$1"]-}"
  visible_text "$CONFIRM_STOP_CONN_REF"
  # shellcheck disable=SC2034  # ほかの usecase が読む
  CONFIRM_STOP_SHOWN_CONN_REF="$VISIBLE_TEXT"
  [ -n "$CONFIRM_STOP_CONN_REF" ]
}

# 速報クロスチェックの設定を読む。COMMAND_CONFIG_MODE が off なら接続の参照名は空のまま
# 引数: config_dir
# 戻り値: 0 / 2 … 設定エラー
confirm_stop_load_rapid_config() {
  command_config_load_mode "$1/feature-flag.env" || return 2
  if [ "$COMMAND_CONFIG_MODE" = off ]; then
    return 0
  fi
  if ! env_file_load "$1/rapid-crosscheck.env"; then
    command_reject "${ENV_FILE_ERRORS[@]}"
    return 2
  fi
  if ! confirm_stop_take_conn_ref RAPID_DB_CONN_REF; then
    command_reject "error: option required option=RAPID_DB_CONN_REF path: $ENV_FILE_SHOWN"
    return 2
  fi
}

# 停止確認を行う。否定なら、今の状態を出し直す
# 引数: run_id role prompt status yes(true|false。true なら聞かない)
# 戻り値: 0 … 肯定 / 3 … 否定
confirm_stop_ask() {
  local answer=""
  if [ "$5" = true ]; then
    CONFIRM_STOP_ANSWER="yes(--yes)"
  else
    printf '%s' "$3" >&2
    IFS= read -r answer || true
    CONFIRM_STOP_ANSWER=no
    if abort_decision_is_yes "$answer"; then
      CONFIRM_STOP_ANSWER=yes
    fi
  fi
  execution_log_write "$1" INFO "operator answered operator=$CONFIRM_STOP_OPERATOR answer=$CONFIRM_STOP_ANSWER run_id=$1 role=$2"
  if [ "$CONFIRM_STOP_ANSWER" = no ]; then
    printf 'status=%s\n' "$4"
    printf 'info: aborted by operator; status not changed\n' >&2
    execution_log_write "$1" INFO "status not changed"
    return 3
  fi
}

# 状態を変えたことを実行ログに残す
# 引数: run_id role from
confirm_stop_log_changed() {
  execution_log_write "$1" INFO "status changed from=$3 to=ABORTED operator=$CONFIRM_STOP_OPERATOR answer=$CONFIRM_STOP_ANSWER run_id=$1 role=$2"
}

# 引数: aborted_at(ローカル日時)
confirm_stop_print_aborted() {
  printf 'status=ABORTED\naborted_at=%s\n' "$1"
}
