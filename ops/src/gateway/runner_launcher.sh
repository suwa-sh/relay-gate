#!/usr/bin/env bash
# gateway: リランの slot runner の起動(手元、または検証用のコンテナの中)。
# 仕様: _cross-cutting/api/cli-command-contract.yaml commands の background-rerun.sh(container_launch・feature_flag_reading.launch_failure)
# 起動した runner の終わりは待たない。呼び出し元のセッションから切り離すため、ジョブスケジューラや端末が先に終わっても続く。
# 依存: gateway/pause.sh

# runner へ渡す環境変数(NAME=value の並び。呼び出し元が組み立てる)
RUNNER_LAUNCHER_ENV=()
# 起動した runner の番号(分からなければ空)
RUNNER_LAUNCHER_PID=""
# コンテナを作ってから、runner が動き始めたことを確かめるまで待つ秒数(仮置き)
RUNNER_LAUNCHER_CONTAINER_WAIT_SEC=10
# コンテナの中で runner に置き換わる形。relay-gate のコマンドを同梱した構成では、entrypoint.sh と同じように PATH を足す
# shellcheck disable=SC2016  # コンテナの中のシェルで展開する
RUNNER_LAUNCHER_CONTAINER_SCRIPT='if [ -d /opt/relay-gate/tools/bin ]; then
  RELAY_GATE_JOB_PATH="${PATH:-}"
  PATH="/opt/relay-gate/tools/bin${PATH:+:$PATH}"
  export PATH RELAY_GATE_JOB_PATH
fi
exec "$@"'

# 引数: runner(解決後のパス) runner の引数...
# 戻り値: 0 … 起動した / 1 … 起動できない(パスに何も無い・通常のファイルでない・実行権限が無い)
runner_launcher_start_host() {
  RUNNER_LAUNCHER_PID=""
  { [ -f "$1" ] && [ -x "$1" ]; } || return 1
  # relay-gate の中だけで使う環境変数は渡さない。コマンド置換の中で起動するため、INT / QUIT の受け方は既定のまま
  # shellcheck disable=SC2016  # 起動した側のシェルで展開する
  RUNNER_LAUNCHER_PID="$(env -u RELAY_GATE_HOME -u RAPID_CROSSCHECK_RUNNER -u RELAY_GATE_LAUNCHER -u RELAY_GATE_VERIFICATION -u RELAY_GATE_RECORD \
    -u RELAY_GATE_RUNNING_LOCK_FD -u BLUE_IMPL -u GREEN_IMPL -u BLUE_JOB_MAP_CSV -u GREEN_JOB_MAP_CSV \
    "${RUNNER_LAUNCHER_ENV[@]}" setsid -f sh -c 'echo "$$"; exec "$@" >/dev/null 2>&1' relay-gate-rerun "$@" </dev/null 2>/dev/null)" || return 1
  [ -n "$RUNNER_LAUNCHER_PID" ]
}

# コンテナの作りは relay-gate.sh の検証用のコンテナと同じ(最初のプロセスだけが違い、番人ではなく runner)
# 引数: command(podman|docker) name relay_gate_image job_image stop_timeout_sec role_dir container_arg... -- runner runner の引数...
# 戻り値: 0 … 起動した / 1 … コンテナを作れない・runner が動き始めない
runner_launcher_start_container() {
  local command="$1" name="$2" relay_gate_image="$3" job_image="$4" stop_timeout="$5" role_dir="$6" assignment dir pid deadline
  local -a container_args=() launch=()
  shift 6
  RUNNER_LAUNCHER_PID=""
  while [ "$1" != -- ]; do
    container_args+=("$1")
    shift
  done
  shift
  launch=("$command" run --detach --name "$name" --rm --pull=never "--stop-timeout=$stop_timeout"
    "--mount=type=bind,source=$RELAY_GATE_CONFIG_DIR,destination=$RELAY_GATE_CONFIG_DIR,readonly")
  for dir in "$RELAY_GATE_ARTIFACT_ROOT" "$RELAY_GATE_LOG_DIR"; do
    launch+=("--mount=type=bind,source=$dir,destination=$dir")
  done
  [ "$relay_gate_image" = none ] || launch+=("--mount=type=image,source=$relay_gate_image,destination=/opt/relay-gate")
  for assignment in "${RUNNER_LAUNCHER_ENV[@]}"; do
    launch+=("--env=$assignment")
  done
  launch+=(${container_args[@]+"${container_args[@]}"} --entrypoint=/bin/sh "$job_image")
  "${launch[@]}" -c "$RUNNER_LAUNCHER_CONTAINER_SCRIPT" relay-gate-rerun "$@" </dev/null >/dev/null 2>&1 || return 1
  # コンテナを作れても、中で runner を実行できないことがある。started-at.txt ができるか、コンテナが動き続けていれば起動した
  deadline=$((SECONDS + RUNNER_LAUNCHER_CONTAINER_WAIT_SEC))
  while :; do
    pid="$("$command" inspect --format '{{.State.Pid}}' "$name" 2>/dev/null)" || pid=""
    if [[ "$pid" =~ ^[1-9][0-9]*$ ]]; then
      RUNNER_LAUNCHER_PID="$pid"
    fi
    if [ -e "$role_dir/started-at.txt" ] || [ -e "$role_dir/exitcode.txt" ]; then
      return 0
    elif [ "$pid" = "" ] || [ "$pid" = 0 ]; then
      return 1
    elif [ "$SECONDS" -ge "$deadline" ]; then
      return 0
    fi
    pause_seconds 0.2
  done
}
