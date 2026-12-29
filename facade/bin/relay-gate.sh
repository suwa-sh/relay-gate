#!/usr/bin/env bash
# 業務ジョブの入口(cli-command-contract.yaml: relay-gate.sh)。ジョブスケジューラの業務ジョブ定義と、運用者の手作業から
# `relay-gate.sh JOB_ID [PARAM...]` で起動する。環境の差は同じディレクトリの relay-gate.env で合わせ、このスクリプトは直さない。
# 行うのは、run_id の発行、本番(facade.sh --only foreground)と検証(--only background)の別々の起動、本番の終わりの待ち、
# 停止の要求の受け渡し、終了コードの返却だけ。facade が先に消えても、本番の終わりを待って本当の終了コードを返す。
# relay-gate のほかのファイルが壊れていても待ちと返却を続けられるように、ほかのファイルを読み込まない(source しない)。
# 今の版が起動できるのは LAUNCH_WITH=host だけ(podman / docker は、コンテナの番人 entrypoint.sh を作る段で加える)。
# 途中のコマンドの失敗では終わらない(本番の結果を返し損ねないため、errexit を使わない)
set -uo pipefail

LAUNCHER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 6
LAUNCHER_ENV="$LAUNCHER_DIR/relay-gate.env"
launch_with=host
verification=on
run_id=""
run_dir=""
facade_pid=""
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
  local text line key value number=0 file invalid="" bad_encoding="" carriage=""
  local -a order=() warnings=()
  local -A lines=() values=()
  file="$(shown "$LAUNCHER_ENV")"
  [ -e "$LAUNCHER_ENV" ] || fail 2 "config file not found path: $file"
  { [ -f "$LAUNCHER_ENV" ] && [ -r "$LAUNCHER_ENV" ]; } || fail 2 "config file is not readable path: $file"
  reject_lines "nul byte is not allowed" "$file" "$(LC_ALL=C grep -naP '\x00' "$LAUNCHER_ENV" | cut -d: -f1)"
  text="$(<"$LAUNCHER_ENV")"
  while IFS= read -r line; do
    number=$((number + 1))
    iconv -f UTF-8 -t UTF-8 <<<"$line" >/dev/null 2>&1 || bad_encoding+="${bad_encoding:+$'\n'}$number"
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
  reject_lines "encoding is not utf-8" "$file" "$bad_encoding"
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
      RELAY_GATE_IMAGE | JOB_IMAGE | JOB_IMAGE_BLUE | JOB_IMAGE_GREEN | CONTAINER_ARGS_FILE) ;;
      *) warnings+=("$(shown "$key")") ;;
    esac
  done
  for key in ${warnings[@]+"${warnings[@]}"}; do
    printf 'warn: unknown key key=%s path: %s\n' "$key" "$file" >&2
  done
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

# 終了コードの記録(数字だけの 1 行)を読む。無い・空・数字でなければ何も出さない
read_code() {
  local value=""
  { IFS= read -r value <"$1"; } 2>/dev/null || true
  if [[ "$value" =~ ^[0-9]{1,3}$ ]] && [ "$((10#$value))" -le 255 ]; then
    printf '%s' "$((10#$value))"
  fi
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
# 引数: signal role
signal_implementation() {
  local pid="" start="" host="" boot="" stat now_start
  { read -r pid start host boot _ <"$run_dir/$2/impl-process.txt"; } 2>/dev/null || return 0
  [[ "$pid" =~ ^[1-9][0-9]+$ ]] && [ "$boot" = "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" ] \
    && [ "$host" = "$(cat /proc/sys/kernel/hostname 2>/dev/null)" ] || return 0
  { IFS= read -r stat <"/proc/$pid/stat"; } 2>/dev/null || return 0
  # comm(2 番目)は空白を含みうるため、最後の `)` より後ろで数える(開始時刻は全体の 22 番目)
  now_start="$(cut -d' ' -f20 <<<"${stat##*) }")"
  [ "$now_start" != "$start" ] || kill "-$1" -- "-$pid" 2>/dev/null || true
}

# facade が消えたあと、本番の終わり(running.lock が外れる)を待つ。上限は設けない
wait_foreground() {
  local timeout deadline="" signal=TERM role
  timeout="$(sed -n 's/^[[:blank:]]*STOP_TIMEOUT_SEC[[:blank:]]*=[[:blank:]]*["'\'']\{0,1\}\([1-9][0-9]\{0,8\}\)["'\'']\{0,1\}[[:blank:]]*$/\1/p' \
    "$RELAY_GATE_CONFIG_DIR/job-runtime.env" 2>/dev/null | head -n 1)" || timeout=""
  timeout="${timeout:-60}"
  while [ -e "$run_dir/running.lock" ] && ! flock -n -s "$run_dir/running.lock" true 2>/dev/null; do
    if [ "$stopping" = true ]; then
      if [ -z "$deadline" ]; then
        request_stop
        deadline=$((SECONDS + timeout + 30))
      elif [ "$SECONDS" -ge "$deadline" ] && role="$(foreground_role)"; then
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
    code="$(read_code "$dir/exitcode.txt")"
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
      code="$(read_code "$dir/impl-exitcode.txt")"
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
  else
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
if [ "$launch_with" != host ]; then
  fail 6 "container launch is not implemented launch_with=$launch_with"
fi
facade="${RELAY_GATE_HOME:-$LAUNCHER_DIR}/facade.sh"
if [[ ! "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*$ ]]; then
  # JOB_ID として使えない値は、置き場のパスに使わず、facade の引数の検査に任せる
  exec "$facade" --only foreground "$@"
  exit 6
fi

# TERM / INT は本番へ渡す。HUP では止めない(無視にすると子へ引き継がれるため、空の処理にする)
trap 'stopping=true; [ -z "$facade_pid" ] || kill -TERM "$facade_pid" 2>/dev/null || true' TERM INT
trap : HUP PIPE
issue_run "$1"

# ジョブ制御を有効にして起動する(別のプロセスグループになり、シグナルの受け方が既定のままになる)。
# `$!` を控える前に停止を求められていたら、控えた直後に渡し直す
set -m
RELAY_GATE_LAUNCHER=1 RELAY_GATE_VERIFICATION="$([ "$verification" = off ] || echo separate)" \
  "$facade" --run-id "$run_id" --only foreground "$@" 9>&- &
facade_pid=$!
if [ "$verification" = on ]; then
  RELAY_GATE_LAUNCHER=1 setsid "$facade" --run-id "$run_id" --only background "$@" </dev/null >/dev/null 2>&1 9>&- &
  disown "$!" 2>/dev/null || true
fi
set +m
[ "$stopping" = false ] || kill -TERM "$facade_pid" 2>/dev/null || true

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
if [ "$status" -ge 125 ] && [ -d "$run_dir" ]; then
  settle "$status" && status=0 || status=$?
fi

if ! role_file started-at.txt && ! role_file exitcode.txt; then
  # 何も起動せずに終わった(設定の誤りなど)。空の run を残さない
  rm -rf -- "$run_dir" 2>/dev/null || true
elif [ -d "$run_dir" ]; then
  { date -u +%Y-%m-%dT%H:%M:%SZ >"$run_dir/received.txt.tmp" && mv -f "$run_dir/received.txt.tmp" "$run_dir/received.txt"; } 2>/dev/null || true
fi
exit "$status"
