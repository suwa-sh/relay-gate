#!/usr/bin/env bash
# usecase: background-rerun.sh の設定の読み取りと、runner に渡す環境変数。
# 仕様: _cross-cutting/api/cli-command-contract.yaml commands の background-rerun.sh(feature_flag_reading / container_launch)、
#       config_files の relay-gate.env・feature-flag.env.runner_path_resolution
# 依存: domain(visible_text)、repository(env_file)、gateway(runner_launcher)、usecase(command_config / confirm_stop / stop_execution)
# shellcheck disable=SC2034  # 結果のグローバル(ほかの usecase が読む)

# runner の起動先(host | podman | docker)と、relay-gate.env の値
RERUN_CONFIG_LAUNCH_WITH=host
declare -gA RERUN_CONFIG_LAUNCH_VALUES=()
RERUN_CONFIG_LAUNCH_SHOWN=""
RERUN_CONFIG_LAUNCH_ERRORS=()
RERUN_CONFIG_CONTAINER_ARGS=()
# 対象の slot の runner と rapid-crosscheck-runner.sh(解決後のパス)
RERUN_CONFIG_RUNNER=""
RERUN_CONFIG_RAPID_RUNNER=""

# relay-gate.env を読み、設定・成果物・実行ログの場所を環境変数より優先する(relay-gate.sh と同じ)。ファイルが無ければ何もしない。
# 違反は RERUN_CONFIG_LAUNCH_ERRORS に載せ、rerun_config_check_launch が出す(実行ログの場所を決めるため、先に読む)
# 引数: path
rerun_config_read_launch() {
  local key
  { [ -e "$1" ] || [ -L "$1" ]; } || return 0
  if ! env_file_load "$1"; then
    RERUN_CONFIG_LAUNCH_ERRORS=("${ENV_FILE_ERRORS[@]}")
    return 0
  fi
  RERUN_CONFIG_LAUNCH_SHOWN="$ENV_FILE_SHOWN"
  for key in "${ENV_FILE_KEYS[@]}"; do
    RERUN_CONFIG_LAUNCH_VALUES["$key"]="${ENV_FILE_VALUES["k$key"]}"
  done
  for key in RELAY_GATE_CONFIG_DIR RELAY_GATE_ARTIFACT_ROOT RELAY_GATE_LOG_DIR; do
    if [ -n "${RERUN_CONFIG_LAUNCH_VALUES["$key"]-}" ]; then
      printf -v "$key" '%s' "${RERUN_CONFIG_LAUNCH_VALUES["$key"]}"
    fi
  done
}

# relay-gate.env の、runner の起動先に関わる値を確かめる
# 戻り値: 0 / 2 … 設定エラー
rerun_config_check_launch() {
  local key line file
  if [ "${#RERUN_CONFIG_LAUNCH_ERRORS[@]}" -gt 0 ]; then
    command_reject "${RERUN_CONFIG_LAUNCH_ERRORS[@]}"
    return
  fi
  RERUN_CONFIG_LAUNCH_WITH="${RERUN_CONFIG_LAUNCH_VALUES[LAUNCH_WITH]-host}"
  case "$RERUN_CONFIG_LAUNCH_WITH" in
    host) return 0 ;;
    podman | docker) ;;
    *)
      visible_text "$RERUN_CONFIG_LAUNCH_WITH"
      command_reject "error: invalid value key=LAUNCH_WITH value=$VISIBLE_TEXT"
      return
      ;;
  esac
  for key in RELAY_GATE_IMAGE JOB_IMAGE; do
    if [ -z "${RERUN_CONFIG_LAUNCH_VALUES["$key"]-}" ]; then
      command_reject "error: missing key key=$key path: $RERUN_CONFIG_LAUNCH_SHOWN"
      return
    fi
  done
  file="${RERUN_CONFIG_LAUNCH_VALUES[CONTAINER_ARGS_FILE]-}"
  if [ -n "$file" ]; then
    visible_text "$file"
    if [ ! -e "$file" ]; then
      command_reject "error: config file not found path: $VISIBLE_TEXT"
      return
    elif [ ! -f "$file" ] || [ ! -r "$file" ]; then
      command_reject "error: config file is not readable path: $VISIBLE_TEXT"
      return
    fi
    while IFS= read -r line || [ -n "$line" ]; do
      [[ -z "$line" || "$line" == '#'* ]] || RERUN_CONFIG_CONTAINER_ARGS+=("$line")
    done <"$file"
  fi
  # マウントには絶対パスが要る
  for key in RELAY_GATE_CONFIG_DIR RELAY_GATE_ARTIFACT_ROOT RELAY_GATE_LOG_DIR; do
    [[ "${!key}" == /* ]] || printf -v "$key" '%s' "$PWD/${!key}"
  done
}

# runner のキーの値を、feature-flag.env のあるディレクトリを基準に解決する。結果は RERUN_CONFIG_RESOLVED
# 引数: feature_flag_path 値
RERUN_CONFIG_RESOLVED=""
rerun_config_resolve() {
  local base="$1"
  RERUN_CONFIG_RESOLVED="$2"
  if [ "${2:0:1}" != / ]; then
    [[ "$base" == /* ]] || base="${PWD%/}/$base"
    base="${base%/*}"
    [ "$base" != "" ] || base=/
    RERUN_CONFIG_RESOLVED="$base/$2"
    [ "$base" != / ] || RERUN_CONFIG_RESOLVED="/$2"
  fi
}

# 使うキーだけを読む(契約 feature_flag_reading の keys_read / checks)
# 引数: config_dir role
# 戻り値: 0 / 2 … 設定エラー
rerun_config_load() {
  local path="$1/feature-flag.env" key
  command_config_load_mode "$path" || return
  if [ "$2" != rapid-crosscheck ]; then
    for key in "${2^^}_RUNNER" RAPID_CROSSCHECK_RUNNER; do
      if [ "$key" = RAPID_CROSSCHECK_RUNNER ] && [ "$COMMAND_CONFIG_MODE" = off ]; then
        continue
      fi
      if [ -z "${ENV_FILE_VALUES["k$key"]-}" ]; then
        command_reject "error: option required option=$key path: $ENV_FILE_SHOWN"
        return
      fi
      rerun_config_resolve "$path" "${ENV_FILE_VALUES["k$key"]}"
      if [ "$key" = RAPID_CROSSCHECK_RUNNER ]; then
        RERUN_CONFIG_RAPID_RUNNER="$RERUN_CONFIG_RESOLVED"
      else
        RERUN_CONFIG_RUNNER="$RERUN_CONFIG_RESOLVED"
      fi
    done
  fi
  confirm_stop_load_rapid_config "$1"
}

# runner に渡す環境変数を組み立てる
# 引数: config_dir artifact_root log_dir
rerun_config_build_runner_env() {
  RUNNER_LAUNCHER_ENV=("RELAY_GATE_CONFIG_DIR=$1" "RELAY_GATE_ARTIFACT_ROOT=$2" "RELAY_GATE_LOG_DIR=$3" "RAPID_CROSSCHECK_MODE=$COMMAND_CONFIG_MODE")
  if [ "$COMMAND_CONFIG_MODE" != off ]; then
    RUNNER_LAUNCHER_ENV+=("RAPID_CROSSCHECK_RUNNER=$RERUN_CONFIG_RAPID_RUNNER")
  fi
  if [ -n "${RELAY_GATE_NOW:-}" ]; then
    RUNNER_LAUNCHER_ENV+=("RELAY_GATE_NOW=$RELAY_GATE_NOW")
  fi
}

# runner を起動する
# 引数: role new_run_id role_dir runner の引数...
# 戻り値: 0 … 起動した(RUNNER_LAUNCHER_PID)/ 1 … 起動できない
rerun_config_start_runner() {
  local role="$1" run_id="$2" role_dir="$3" image
  shift 3
  if [ "$RERUN_CONFIG_LAUNCH_WITH" = host ]; then
    runner_launcher_start_host "$RERUN_CONFIG_RUNNER" "$@"
    return
  fi
  image="${RERUN_CONFIG_LAUNCH_VALUES["JOB_IMAGE_${role^^}"]-}"
  runner_launcher_start_container "$RERUN_CONFIG_LAUNCH_WITH" "relay-gate-$run_id-verification" "${RERUN_CONFIG_LAUNCH_VALUES[RELAY_GATE_IMAGE]}" \
    "${image:-${RERUN_CONFIG_LAUNCH_VALUES[JOB_IMAGE]}}" "$((STOP_EXECUTION_TIMEOUT_SEC + 60))" "$role_dir" \
    ${RERUN_CONFIG_CONTAINER_ARGS[@]+"${RERUN_CONFIG_CONTAINER_ARGS[@]}"} -- "$RERUN_CONFIG_RUNNER" "$@"
}
