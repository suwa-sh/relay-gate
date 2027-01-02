#!/usr/bin/env bash
# 業務ジョブの入口(cli-command-contract.yaml: relay-gate.sh)。ジョブスケジューラの業務ジョブ定義と、運用者の手作業から
# `relay-gate.sh JOB_ID [PARAM...]` で起動する。環境の差は同じディレクトリの relay-gate.env で合わせ、このスクリプトは直さない。
# 行うのは、run_id の発行、本番(facade.sh --only foreground)と検証(--only background)の別々の起動、本番の終わりの待ち、
# 停止の要求の受け渡し、終了コードの返却だけ。facade が先に消えても、本番の終わりを待って本当の終了コードを返す。
# relay-gate のほかのファイルが壊れていても待ちと返却を続けられるように、ほかのファイルを読み込まない(source しない)。
# LAUNCH_WITH=podman / docker のときは、業務処理のイメージに relay-gate のイメージを重ねたコンテナの中で、番人 entrypoint.sh を動かす。
# このスクリプトだけは実行ホストの任意の場所に置けるように、relay-gate のほかのファイルに頼らない。
# 途中のコマンドの失敗では終わらない(本番の結果を返し損ねないため、errexit を使わない)
set -uo pipefail

LAUNCHER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 6
LAUNCHER_ENV="$LAUNCHER_DIR/relay-gate.env"
launch_with=host
verification=on
relay_gate_image=""
job_image=""
declare -A slot_images=()
container_args_file=""
container_args=()
run_id=""
run_dir=""
facade_pid=""
container=""
resender=""
stopping=false

fail() {
  printf 'error: %s\n' "$2" >&2
  exit "$1"
}

# 表示に使う値の制御文字を `?` に置き換える
shown() { printf '%s' "${1//[[:cntrl:]]/?}"; }

# 行ごとの違反(`行番号` の並び)を 1 行ずつ出し、1 つでもあれば終わる
# 引数: 違反の説明 path 行番号(改行区切り)
reject_lines() {
  local line
  [ -n "$3" ] || return 0
  while IFS= read -r line; do
    printf 'error: %s line=%s path: %s\n' "$1" "$line" "$2" >&2
  done <<<"$3"
  exit 2
}

# relay-gate.env を読む。値はシェルとして解釈しない(契約 config_input_rules.env_files。検査の順は byte_checks)
load_env() {
  local text line key value number=0 file invalid="" carriage="" utf8
  local -a order=() warnings=()
  local -A lines=() values=()
  file="$(shown "$LAUNCHER_ENV")"
  [ -e "$LAUNCHER_ENV" ] || fail 2 "config file not found path: $file"
  { [ -f "$LAUNCHER_ENV" ] && [ -r "$LAUNCHER_ENV" ]; } || fail 2 "config file is not readable path: $file"
  reject_lines "nul byte is not allowed" "$file" "$(LC_ALL=C grep -naP '\x00' "$LAUNCHER_ENV" | cut -d: -f1)"
  utf8='[\x00-\x7f]|[\xc2-\xdf][\x80-\xbf]|\xe0[\xa0-\xbf][\x80-\xbf]|[\xe1-\xec\xee\xef][\x80-\xbf]{2}|\xed[\x80-\x9f][\x80-\xbf]'
  utf8+='|\xf0[\x90-\xbf][\x80-\xbf]{2}|[\xf1-\xf3][\x80-\xbf]{3}|\xf4[\x80-\x8f][\x80-\xbf]{2}'
  reject_lines "encoding is not utf-8" "$file" "$(LC_ALL=C grep -navxP "(?:$utf8)*+" "$LAUNCHER_ENV" | cut -d: -f1)"
  text="$(<"$LAUNCHER_ENV")"
  while IFS= read -r line; do
    number=$((number + 1))
    [[ "$line" != *$'\r'* ]] || carriage+="${carriage:+$'\n'}$number"
    [[ -n "$line" && ! "$line" =~ ^[$' \t']*# ]] || continue
    key="${line%%=*}"
    key="${key#"${key%%[!$' \t']*}"}"
    key="${key%"${key##*[!$' \t']}"}"
    if [[ "$line" != *=* || -z "$key" ]]; then
      invalid+="${invalid:+$'\n'}$number"
      continue
    fi
    [ -n "${lines["k$key"]-}" ] || order+=("$key")
    lines["k$key"]+="${lines["k$key"]:+,}$number"
    value="${line#*=}"
    value="${value#"${value%%[!$' \t']*}"}"
    value="${value%"${value##*[!$' \t']}"}"
    value="${value#[\"\']}"
    values["k$key"]="${value%[\"\']}"
  done <<<"$text"
  [[ "$text" != $'\xef\xbb\xbf'* ]] || fail 2 "byte order mark is not allowed line=1 path: $file"
  if [ -n "$carriage" ]; then
    (reject_lines "carriage return is not allowed" "$file" "$carriage") || true
    printf 'hint: use LF line endings\n' >&2
    exit 2
  fi
  reject_lines "invalid line" "$file" "$invalid"
  invalid=""
  for key in ${order[@]+"${order[@]}"}; do
    [[ "${lines["k$key"]}" != *,* ]] || {
      printf 'error: duplicate key key=%s lines=%s path: %s\n' "$(shown "$key")" "${lines["k$key"]}" "$file" >&2
      invalid=true
    }
  done
  [ -z "$invalid" ] || exit 2
  for key in ${order[@]+"${order[@]}"}; do
    value="${values["k$key"]}"
    case "$key" in
      LAUNCH_WITH)
        [[ "$value" =~ ^(host|podman|docker)$ ]] || fail 2 "invalid value key=$key value=$(shown "$value")"
        launch_with="$value"
        ;;
      VERIFICATION)
        [[ "$value" =~ ^(on|off)$ ]] || fail 2 "invalid value key=$key value=$(shown "$value")"
        verification="$value"
        ;;
      RELAY_GATE_CONFIG_DIR | RELAY_GATE_ARTIFACT_ROOT | RELAY_GATE_LOG_DIR)
        # 空の値は、キーが無いのと同じに扱う
        [ -z "$value" ] || export "$key=$value"
        ;;
      RELAY_GATE_IMAGE) relay_gate_image="$value" ;;
      JOB_IMAGE) job_image="$value" ;;
      JOB_IMAGE_BLUE) slot_images[blue]="$value" ;;
      JOB_IMAGE_GREEN) slot_images[green]="$value" ;;
      CONTAINER_ARGS_FILE) container_args_file="$value" ;;
      *) warnings+=("$(shown "$key")") ;;
    esac
  done
  for key in ${warnings[@]+"${warnings[@]}"}; do
    printf 'warn: unknown key key=%s path: %s\n' "$key" "$file" >&2
  done
}

# コンテナで動かすときの設定を確かめて、引数のファイルを読む(1 行 1 引数。シェルとして解釈しない。空行と # で始まる行は飛ばす)
load_container_settings() {
  local name line
  for name in relay_gate_image job_image; do
    [ -n "${!name}" ] || fail 2 "missing key key=${name^^} path: $(shown "$LAUNCHER_ENV")"
  done
  if [ -n "$container_args_file" ]; then
    [ -e "$container_args_file" ] || fail 2 "config file not found path: $(shown "$container_args_file")"
    { [ -f "$container_args_file" ] && [ -r "$container_args_file" ]; } \
      || fail 2 "config file is not readable path: $(shown "$container_args_file")"
    while IFS= read -r line || [ -n "$line" ]; do
      [[ -z "$line" || "$line" == '#'* ]] || container_args+=("$line")
    done <"$container_args_file"
  fi
  # マウントには絶対パスが要る
  for name in RELAY_GATE_CONFIG_DIR RELAY_GATE_ARTIFACT_ROOT RELAY_GATE_LOG_DIR; do
    [[ "${!name}" == /* ]] || export "$name=$PWD/${!name}"
  done
  [ -d "$RELAY_GATE_CONFIG_DIR" ] || fail 2 "config file not found path: $(shown "$RELAY_GATE_CONFIG_DIR/feature-flag.env")"
}

# 停止を待つ秒数(job-runtime.env の STOP_TIMEOUT_SEC)
stop_timeout() {
  local value
  value="$(sed -n 's/^[[:blank:]]*STOP_TIMEOUT_SEC[[:blank:]]*=[[:blank:]]*["'\'']\{0,1\}\([1-9][0-9]\{0,8\}\)["'\'']\{0,1\}[[:blank:]]*$/\1/p' \
    "$RELAY_GATE_CONFIG_DIR/job-runtime.env" 2>/dev/null | head -n 1)" || value=""
  printf '%s' "${value:-60}"
}

# mode の slot の業務処理のイメージ(slot ごとの指定が無ければ JOB_IMAGE)
# 引数: mode(foreground | background)
image_of() {
  local slot
  for slot in blue green; do
    if [ -n "${slot_images[$slot]:-}" ] && grep -Eq "^[[:blank:]]*${slot^^}_MODE[[:blank:]]*=[[:blank:]]*[\"']?$1[\"']?[[:blank:]]*\$" \
      "$RELAY_GATE_CONFIG_DIR/feature-flag.env" 2>/dev/null; then
      printf '%s' "${slot_images[$slot]}"
      return 0
    fi
  done
  printf '%s' "$job_image"
}

# 起動のコマンドを組み立てる(結果は launch。続けて entrypoint.sh / facade.sh の引数を付ける)
# 引数: mode(foreground | background)
build_launch() {
  local dir name
  if [ "$launch_with" = host ]; then
    launch=("$facade")
    [ "$1" = foreground ] || launch=(setsid "$facade")
    return 0
  fi
  name="relay-gate-$run_id"
  if [ "$1" = foreground ]; then
    launch=("$launch_with" run --name "$name")
  else
    launch=(setsid "$launch_with" run --detach --name "$name-verification")
  fi
  launch+=(--rm --pull=never "--stop-timeout=$(($(stop_timeout) + 60))")
  launch+=("--mount=type=bind,source=$RELAY_GATE_CONFIG_DIR,destination=$RELAY_GATE_CONFIG_DIR,readonly")
  for dir in "$RELAY_GATE_ARTIFACT_ROOT" "$RELAY_GATE_LOG_DIR"; do
    # 用意できない置き場はマウントせずに、本番を動かす(記録は残らない)
    if mkdir -p -- "$dir" 2>/dev/null; then
      launch+=("--mount=type=bind,source=$dir,destination=$dir")
    elif [ "$1" = foreground ]; then
      printf 'warn: directory is not available; records are not kept path: %s\n' "$(shown "$dir")" >&2
    fi
  done
  # none は、業務処理のイメージに relay-gate を合成してあるとき(重ねない)
  [ "$relay_gate_image" = none ] \
    || launch+=("--mount=type=image,source=$relay_gate_image,destination=/opt/relay-gate")
  for name in RELAY_GATE_CONFIG_DIR RELAY_GATE_ARTIFACT_ROOT RELAY_GATE_LOG_DIR; do
    launch+=("--env=$name=${!name}")
  done
  launch+=(--env=RELAY_GATE_LAUNCHER=1)
  [ "$1" = background ] || [ "$verification" = off ] || launch+=(--env=RELAY_GATE_VERIFICATION=separate)
  launch+=(${container_args[@]+"${container_args[@]}"}
    --entrypoint=/opt/relay-gate/facade/bin/entrypoint.sh "$(image_of "$1")")
}

# 本番がまだ続いているか(running.lock が保持されている、または本番のコンテナが動いている)
foreground_is_running() {
  if [ -e "$run_dir/running.lock" ] && ! flock -n -s "$run_dir/running.lock" true 2>/dev/null; then
    return 0
  fi
  [ -n "$container" ] && [ "$("$launch_with" inspect --format '{{.State.Running}}' "$container" 2>/dev/null)" = true ]
}

# run_id を発行し、run ディレクトリを作って receiver.lock を持つ(fd 9。子には閉じて渡す)。作れなければロックなしで続ける
issue_run() {
  local now random
  if [ -z "${RELAY_GATE_NOW:-}" ] || ! now="$(date -d "$RELAY_GATE_NOW" +%Y%m%dT%H%M%S 2>/dev/null)"; then
    printf -v now '%(%Y%m%dT%H%M%S)T' -1
  fi
  random="$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" || random=""
  [[ "$random" =~ ^[0-9a-f]{8}$ ]] || printf -v random '%04x%04x' "$RANDOM" "$RANDOM"
  run_id="$now-$1-$random"
  run_dir="$RELAY_GATE_ARTIFACT_ROOT/facade/$run_id"
  if mkdir -p -- "$run_dir" 2>/dev/null && { exec 9>>"$run_dir/receiver.lock"; } 2>/dev/null; then
    flock -n -x 9 2>/dev/null || true
  fi
}

role_file() { [ -e "$run_dir/blue/$1" ] || [ -e "$run_dir/green/$1" ]; }

# 単独で配布するため、src/gateway/filesystem_adapter.sh の読み取り規則をここにも置く
filesystem_adapter_read_single_exit_code() {
  local file="$1" value="" size newline=0
  FILESYSTEM_ADAPTER_EXIT_CODE=""
  [ -f "$file" ] && [ -r "$file" ] || return 1
  if IFS= read -r value 2>/dev/null <"$file"; then
    newline=1
  fi
  if [ "${LC_ALL:-}" != C ]; then
    local LC_ALL=C
  fi
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  # 1 行だけであること(2 行目・NUL などの余りが無い)を、ファイルのバイト数で確かめる
  size="$(wc -c 2>/dev/null <"$file")" || return 1
  size=$((size))
  if [ "$size" -ne $((${#value} + newline)) ]; then
    return 1
  fi
  # 先頭の 0 を外してから範囲を見る(8 進数と解釈させない。桁の多い値で演算を溢れさせない)
  value="${value#"${value%%[!0]*}"}"
  if [ "${#value}" -gt 3 ] || [ "$((10#${value:-0}))" -gt 255 ]; then
    return 1
  fi
  FILESYSTEM_ADAPTER_EXIT_CODE="$((10#${value:-0}))"
}

# 終了コードを標準出力に載せる
read_code() {
  filesystem_adapter_read_single_exit_code "$1" || return 1
  printf '%s' "$FILESYSTEM_ADAPTER_EXIT_CODE"
}

# 本番(foreground)の role。facade が running.lock の 1 行目に書く
foreground_role() {
  local role=""
  { IFS= read -r role <"$run_dir/running.lock"; } 2>/dev/null || true
  [[ "$role" =~ ^(blue|green)$ ]] && printf '%s' "$role"
}

# 停止の要求を foreground と background に書く(見つけた runner が、自分の起動した実装を止める)
request_stop() {
  local role
  for role in blue green; do
    if [ -d "$run_dir/$role" ] && [ ! -e "$run_dir/$role/stop-requested.txt" ]; then
      { date -u +%Y-%m-%dT%H:%M:%SZ >"$run_dir/$role/stop-requested.txt.tmp" \
        && mv -f "$run_dir/$role/stop-requested.txt.tmp" "$run_dir/$role/stop-requested.txt"; } 2>/dev/null || true
    fi
  done
}

# runner もいないときの最後の手段: 実装の記録(impl-process.txt)の番号が、今のホストの同じプロセスなら、グループへシグナルを送る
# コンテナの中の処理は番号で確かめられないので、コンテナへ送る(TERM は番人が受け、KILL はコンテナごと止める)
# 引数: signal role
signal_implementation() {
  local pid="" start="" host="" boot="" namespace="" stat now_start
  if [ -n "$container" ]; then
    "$launch_with" kill "--signal=$1" "$container" >/dev/null 2>&1 || true
    return 0
  fi
  { read -r pid start host boot namespace _ <"$run_dir/$2/impl-process.txt"; } 2>/dev/null || return 0
  [[ "$pid" =~ ^[1-9][0-9]+$ ]] && [ "$boot" = "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" ] \
    && [ "$host" = "$(cat /proc/sys/kernel/hostname 2>/dev/null)" ] \
    && [ "$namespace" = "$(readlink /proc/self/ns/pid 2>/dev/null)" ] || return 0
  { IFS= read -r stat <"/proc/$pid/stat"; } 2>/dev/null || return 0
  # comm(2 番目)は空白を含みうるため、最後の `)` より後ろで数える(開始時刻は全体の 22 番目)
  now_start="$(cut -d' ' -f20 <<<"${stat##*) }")"
  [ "$now_start" != "$start" ] || kill "-$1" -- "-$pid" 2>/dev/null || true
}

# facade(コンテナでは、操作コマンド)が消えたあと、本番の終わりを待つ。上限は設けない
wait_foreground() {
  local timeout deadline="" signal=TERM role
  timeout="$(stop_timeout)"
  while foreground_is_running; do
    if [ "$stopping" = true ]; then
      if [ -z "$deadline" ]; then
        request_stop
        [ -z "$container" ] || signal_implementation TERM ""
        deadline=$((SECONDS + timeout + 30))
      elif [ "$SECONDS" -ge "$deadline" ] && { role="$(foreground_role)" || [ -n "$container" ]; }; then
        signal_implementation "$signal" "$role"
        signal=KILL
        deadline=$((SECONDS + timeout))
      fi
    fi
    sleep 0.5 || true
  done
}

# facade が先に消えたとき: 本番の終わりを待ち、成果物の記録から返す値を決める
# 引数: facade の終了コード
settle() {
  local status="$1" role code="" outcome="" reason="" rerun=check next=list-anomalies.sh dir
  wait_foreground
  role="$(foreground_role)" || role=""
  dir="$run_dir${role:+/$role}"
  if [ -n "$role" ]; then
    if [ -e "$dir/exitcode.txt" ] || [ -L "$dir/exitcode.txt" ]; then
      if ! code="$(read_code "$dir/exitcode.txt")" \
        || [ ! -f "$dir/stdout.log" ] || [ ! -r "$dir/stdout.log" ] \
        || [ ! -f "$dir/stderr.log" ] || [ ! -r "$dir/stderr.log" ]; then
        printf 'error: foreground runner result incomplete run_id=%s role=%s\nartifact_dir: %s\n' "$run_id" "$role" "$(shown "$dir")" >&2
        return 6
      fi
    fi
    if [ "$code" = "$status" ]; then
      # 業務処理自身が 125 以上で終わった(facade は最後まで中継した)
      return "$status"
    fi
    { IFS= read -r outcome <"$dir/outcome.txt"; } 2>/dev/null || true
    if [ -z "$code" ] && [ -e "$dir/aborted.txt" ]; then
      reason=aborted
      rerun=yes
      next="rerun the scheduler job"
    elif [[ "$outcome" =~ ^(result-unknown|stop-unconfirmed)$ ]]; then
      reason="$outcome"
    elif [ -z "$code" ]; then
      code="$(read_code "$dir/impl-exitcode.txt")" || code=""
    fi
  fi
  if [ -z "$code" ] && [ -z "$reason" ]; then
    reason=error
  fi
  if [ "$stopping" = true ] && [ ! -e "$run_dir/running.lock" ]; then
    # 停止の要求が、本番を起動する前の facade に届いた
    reason=aborted
    rerun=yes
    next="rerun the scheduler job"
  elif role_file started-at.txt || role_file exitcode.txt; then
    printf 'error: relay interrupted; output is kept run_id=%s path: %s\n' "$run_id" "$(shown "$dir")" >&2
  fi
  if [ -n "$reason" ]; then
    printf 'relay-gate: status=%s rerun=%s run_id=%s next: %s\n' "$reason" "$rerun" "$run_id" "$next" >&2
    return 6
  fi
  return "$code"
}

if [ $# -eq 0 ] || [ -z "$1" ]; then
  fail 2 "JOB_ID required"
fi
load_env
export RELAY_GATE_CONFIG_DIR="${RELAY_GATE_CONFIG_DIR:-$LAUNCHER_DIR/config}"
export RELAY_GATE_ARTIFACT_ROOT="${RELAY_GATE_ARTIFACT_ROOT:-$LAUNCHER_DIR/var}"
export RELAY_GATE_LOG_DIR="${RELAY_GATE_LOG_DIR:-$LAUNCHER_DIR/log}"
[ "$launch_with" = host ] || load_container_settings
facade="${RELAY_GATE_HOME:-$LAUNCHER_DIR}/facade.sh"
if [[ ! "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*$ ]]; then
  # JOB_ID として使えない値は、置き場のパスに使わず、facade の引数の検査に任せる(コンテナでは、作る前に同じ形で断る)
  [ "$launch_with" = host ] || fail 2 "invalid value key=JOB_ID value=$(shown "$1")"
  exec "$facade" --only foreground "$@"
  exit 6
fi

# TERM / INT は本番へ渡す。HUP では止めない(無視にすると子へ引き継がれるため、空の処理にする)
# 引数なし。コンテナでは、番人がシグナルを受ける準備を終える前に届いた TERM が無視されるため、少し後に送り直す。
# 送り直す先は、操作コマンドではなくコンテナにする(Docker の操作コマンドは、シグナルを 3 回受けると自分だけ先に終わる)
stop_foreground() {
  stopping=true
  [ -n "$facade_pid" ] || return 0
  if [ -z "$container" ]; then
    kill -TERM "$facade_pid" 2>/dev/null || true
  elif [ -z "$resender" ]; then
    kill -TERM "$facade_pid" 2>/dev/null || true
    (
      trap - TERM INT
      for _ in 1 2 3; do
        sleep 2
        kill -0 "$facade_pid" 2>/dev/null || exit 0
        "$launch_with" kill --signal=TERM "$container" || true
      done
    ) >/dev/null 2>&1 9>&- &
    resender=$!
  fi
}
trap stop_foreground TERM INT
trap : HUP PIPE
issue_run "$1"
[ "$launch_with" = host ] || container="relay-gate-$run_id"
launch=()
build_launch foreground

# ジョブ制御を有効にして起動する(別のプロセスグループになり、シグナルの受け方が既定のままになる)。
# `$!` を控える前に停止を求められていたら、控えた直後に渡し直す
set -m
RELAY_GATE_LAUNCHER=1 RELAY_GATE_VERIFICATION="$([ "$verification" = off ] || echo separate)" \
  "${launch[@]}" --run-id "$run_id" --only foreground "$@" 9>&- &
facade_pid=$!
if [ "$verification" = on ]; then
  build_launch background
  RELAY_GATE_LAUNCHER=1 "${launch[@]}" --run-id "$run_id" --only background "$@" </dev/null >/dev/null 2>&1 9>&- &
  disown "$!" 2>/dev/null || true
fi
set +m
[ "$stopping" = false ] || stop_foreground

while :; do
  status=0
  { wait "$facade_pid"; } 2>/dev/null || status=$?
  if [ "$status" -le 128 ]; then
    break
  elif ! kill -0 "$facade_pid" 2>/dev/null; then
    # wait の中断と終了が重なったときの値を、facade の終了コードと取り違えない
    again=0
    { wait "$facade_pid"; } 2>/dev/null || again=$?
    [ "$again" -eq 127 ] || status="$again"
    break
  fi
done
facade_pid=""
[ -z "$resender" ] || kill "$resender" 2>/dev/null || true
# 125 は、コンテナの操作コマンド自身の失敗(コンテナを作れない)でもある
if [ "$status" -ge 125 ] && { [ -d "$run_dir" ] || { [ -n "$container" ] && [ "$status" -eq 125 ]; }; }; then
  settle "$status" && status=0 || status=$?
fi

if ! role_file started-at.txt && ! role_file exitcode.txt; then
  # 何も起動せずに終わった(設定の誤りなど)。空の run を残さない
  rm -rf -- "$run_dir" 2>/dev/null || true
  # 作られただけで始まらなかったコンテナも残さない(動いているコンテナは消えない)
  [ -z "$container" ] || "$launch_with" rm "$container" >/dev/null 2>&1 || true
elif [ -d "$run_dir" ]; then
  { date -u +%Y-%m-%dT%H:%M:%SZ >"$run_dir/received.txt.tmp" && mv -f "$run_dir/received.txt.tmp" "$run_dir/received.txt"; } 2>/dev/null || true
fi
exit "$status"
