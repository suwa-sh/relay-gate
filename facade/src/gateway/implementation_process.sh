#!/usr/bin/env bash
# gateway: 実装のプロセス(起動、終わりの待ち、停止と停止の確認)。
# 仕様: _cross-cutting/api/cli-command-contract.yaml shared_rules の local_record(包むシェルと 2 つの記録)/ running_lock /
#       stop_processing.steps / remote_record.alive_check(プロセスグループで調べ、先頭の開始時刻と boot_id を比べる)
# 実装は、runner とは別のプロセスグループで動かす。記録を残すときは `setsid -w` で切り離した包むシェルが実装を子として動かし、
# 番号(impl-process.txt)と終了コード(impl-exitcode.txt)を書く。runner が消えても、包むシェルが残って終了コードを書く。
# 実装の標準入力は /dev/null、umask とシグナルの受け方は直接起動したときと同じ(包むシェルの trap は子に引き継がれない)。
# 依存: gateway/pause.sh, gateway/filesystem_adapter.sh

IMPLEMENTATION_PROCESS_RECORD_FILE="impl-process.txt"

# 起動した実装の番号(記録なしのときのプロセスグループの番号でもある)と、終わりを知らせるパイプの読み取り側
IMPLEMENTATION_PROCESS_PID=""
IMPLEMENTATION_PROCESS_DONE_FD=""
# 実装に渡さずに閉じるファイル記述子(呼び出し元が設定する)
IMPLEMENTATION_PROCESS_CLOSE_FDS=()
# 終わった実装の終了コード
IMPLEMENTATION_PROCESS_EXIT_CODE=""

# 包むシェル(POSIX の sh)。$0 = role ディレクトリ、引数 = 実装と引数。
# fd 7 = 終わりを知らせるパイプ(閉じる)、fd 9 = running.lock(包むシェルだけが持ち、実装には閉じて渡す)。
# 実装がシグナルで終わったときにシェル自身が出す知らせを、実装の標準エラーに混ぜない(fd 8 に本来の標準エラーを受け取る。
# 自分の標準エラーは、setsid が出す知らせも含めて捨てる)。
# 記録は「番号 開始時刻 ホスト名 boot_id PID 名前空間 番人が最初のプロセスか(yes / no)」の 1 行。
# 記録のコマンドは relay-gate の PATH で動かし、実装にはコマンドを同梱する前の PATH(RELAY_GATE_JOB_PATH)を渡す
# shellcheck disable=SC2016  # 包むシェルで展開する
IMPLEMENTATION_PROCESS_WRAPPER='trap : HUP INT TERM
exec 7>&-
case "$(tr "\0" " " </proc/1/cmdline)" in *"/src/presentation/entrypoint.sh "*) guard=yes ;; *) guard=no ;; esac
(umask 077; echo "$$ $(cut -d" " -f22 /proc/$$/stat) $(cat /proc/sys/kernel/hostname) $(cat /proc/sys/kernel/random/boot_id) $(readlink /proc/$$/ns/pid) $guard" >"$0/impl-process.txt.tmp") && mv "$0/impl-process.txt.tmp" "$0/impl-process.txt"
(if [ -n "${RELAY_GATE_JOB_PATH+x}" ]; then PATH="$RELAY_GATE_JOB_PATH"; export PATH; unset RELAY_GATE_JOB_PATH; fi
exec "$@" 2>&8 8>&- 9>&-)
rc=$?
(umask 077; echo "$rc" >"$0/impl-exitcode.txt.tmp") && mv "$0/impl-exitcode.txt.tmp" "$0/impl-exitcode.txt"
exit "$rc"'

# 実装の番号と終了コードを残せるか(`setsid -w` と /proc があるか)
implementation_process_can_record() {
  setsid -w true >/dev/null 2>&1 && [ -r /proc/self/stat ] && [ -r /proc/sys/kernel/random/boot_id ]
}

# 子のシェルで、出力先とファイル記述子を整えてからコマンドに置き換わる(implementation_process_launch の本体)
# 引数: record_dir(空なら記録なし) work_dir(空なら移らない) lock_fd(空可) out_fd err_fd command [arg...]
implementation_process_exec() {
  local record_dir="$1" work_dir="$2" lock_fd="$3" out_fd="$4" err_fd="$5" fd
  shift 5
  # 親がパイプを受け取り終えるまで待つ。親が先に消えたら起動しない
  IFS= read -r _ || exit 125
  unset RELAY_GATE_RUNNING_LOCK_FD
  exec 7>&1
  for fd in ${IMPLEMENTATION_PROCESS_CLOSE_FDS[@]+"${IMPLEMENTATION_PROCESS_CLOSE_FDS[@]}"}; do
    exec {fd}>&-
  done
  if [ -n "$lock_fd" ]; then
    exec 9>&"$lock_fd" {lock_fd}>&-
  fi
  exec </dev/null >&"$out_fd" 2>&"$err_fd" {out_fd}>&- {err_fd}>&-
  if [ -n "$work_dir" ]; then
    CDPATH='' cd -- "$work_dir" || exit 1
  fi
  if [ -n "$record_dir" ]; then
    exec 8>&2 2>/dev/null
    exec setsid -w sh -c "$IMPLEMENTATION_PROCESS_WRAPPER" "$record_dir" "$@"
  fi
  # 記録なし: 包むシェルと同じ役目(ロックを持ち、実装の終わりを待つ)を、このシェルがそのまま務める
  trap : HUP INT TERM
  exec 8>&2 2>/dev/null
  (
    if [ -n "${RELAY_GATE_JOB_PATH+x}" ]; then
      PATH="$RELAY_GATE_JOB_PATH"
      export PATH
      unset RELAY_GATE_JOB_PATH
    fi
    exec "$@" 2>&8 7>&- 8>&- 9>&-
  )
}

# 実装を起動する(待たない)
# 引数: record_dir(記録を書く role ディレクトリの絶対パス。空なら記録なし) work_dir(空なら移らない) lock_fd(running.lock。空可)
#       stdout(ファイル。`-` なら自分の標準出力) stderr(同左) command [arg...]
# 戻り値: 0 … 起動した(IMPLEMENTATION_PROCESS_PID)/ 1 … 出力先を開けない
implementation_process_launch() {
  local record_dir="$1" work_dir="$2" lock_fd="$3" stdout="$4" stderr="$5" out_fd err_fd
  shift 5
  IMPLEMENTATION_PROCESS_PID=""
  IMPLEMENTATION_PROCESS_EXIT_CODE=""
  if [ "$stdout" = - ]; then
    exec {out_fd}>&1
  else
    { exec {out_fd}>>"$stdout"; } 2>/dev/null || return 1
  fi
  if [ "$stderr" = - ]; then
    exec {err_fd}>&2
  else
    { exec {err_fd}>>"$stderr"; } 2>/dev/null || return 1
  fi
  # ジョブ制御を有効にして起動する(別のプロセスグループになり、INT / QUIT を無視しない既定の受け方になる)
  set -m
  coproc RELAY_GATE_IMPLEMENTATION { implementation_process_exec "$record_dir" "$work_dir" "$lock_fd" "$out_fd" "$err_fd" "$@"; }
  set +m
  IMPLEMENTATION_PROCESS_PID="$RELAY_GATE_IMPLEMENTATION_PID"
  exec {IMPLEMENTATION_PROCESS_DONE_FD}<&"${RELAY_GATE_IMPLEMENTATION[0]}" {out_fd}>&- {err_fd}>&-
  printf 'go\n' >&"${RELAY_GATE_IMPLEMENTATION[1]}"
}

# 実装の終わりを、最大 seconds 秒待つ
# 引数: seconds
# 戻り値: 0 … 終わった(IMPLEMENTATION_PROCESS_EXIT_CODE に終了コード)/ 1 … まだ動いている
implementation_process_wait() {
  local status=0
  # パイプの書き手は起動した子だけ。子が終わると EOF になる(時間切れとシグナルは 128 より大きい値)
  IFS= read -r -t "$1" -u "$IMPLEMENTATION_PROCESS_DONE_FD" _ 2>/dev/null || status=$?
  if [ "$status" -gt 128 ]; then
    return 1
  fi
  implementation_process_reap
}

# 終わった子を回収して、終了コードを IMPLEMENTATION_PROCESS_EXIT_CODE に載せる
implementation_process_reap() {
  local status again=0
  while :; do
    status=0
    # 子がシグナルで終わったときにシェルが出す知らせは捨てる(runner の標準エラーを汚さない)
    { wait "$IMPLEMENTATION_PROCESS_PID"; } 2>/dev/null || status=$?
    # wait 自身がシグナルで中断されたときは、まだ子がいる
    if [ "$status" -le 128 ] || ! kill -0 "$IMPLEMENTATION_PROCESS_PID" 2>/dev/null; then
      break
    fi
  done
  if [ "$status" -gt 128 ]; then
    # 中断と終了が重なったときの値(自分が受けたシグナルの番号)を、子の終了コードと取り違えない
    { wait "$IMPLEMENTATION_PROCESS_PID"; } 2>/dev/null || again=$?
    if [ "$again" -ne 127 ]; then
      status="$again"
    fi
  fi
  # shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
  IMPLEMENTATION_PROCESS_EXIT_CODE="$status"
}

# ---- 停止と停止の確認 ----

# implementation_process_read_record の結果
IMPLEMENTATION_PROCESS_GROUP=""
IMPLEMENTATION_PROCESS_START_TIME=""

# impl-process.txt を読み、番号を今のホストで確かめられるか(ホスト名・boot_id・PID 名前空間が同じか)を見る
# 引数: role_dir
# 戻り値: 0 … 確かめられる(IMPLEMENTATION_PROCESS_GROUP / _START_TIME)/ 1 … 記録が無い・確かめられない
implementation_process_read_record() {
  local pid="" start="" host="" boot="" namespace="" now_host="" now_boot="" now_namespace=""
  IMPLEMENTATION_PROCESS_GROUP=""
  IMPLEMENTATION_PROCESS_START_TIME=""
  { read -r pid start host boot namespace _ <"$1/$IMPLEMENTATION_PROCESS_RECORD_FILE"; } 2>/dev/null || return 1
  { read -r now_host </proc/sys/kernel/hostname && read -r now_boot </proc/sys/kernel/random/boot_id; } 2>/dev/null || return 1
  now_namespace="$(readlink /proc/self/ns/pid 2>/dev/null)" || return 1
  if [[ ! "$pid" =~ ^[1-9][0-9]*$ ]] || [ "$pid" -le 1 ] || [ "$host" != "$now_host" ] || [ "$boot" != "$now_boot" ] \
    || [ "$namespace" != "$now_namespace" ]; then
    return 1
  fi
  # shellcheck disable=SC2034  # ほかの層が読む
  IMPLEMENTATION_PROCESS_GROUP="$pid"
  # shellcheck disable=SC2034  # ほかの層が読む
  IMPLEMENTATION_PROCESS_START_TIME="$start"
}

# プロセスグループに、終了していないプロセスが残っているか。先頭のプロセスが残っているのに開始時刻が違えば、番号の使い回しとみなす
# 引数: group [start_time]
# 戻り値: 0 … 残っている / 1 … 1 つも残っていない / 2 … 調べられない
implementation_process_group_is_alive() {
  local group="$1" start="${2:-}" table line stat found=false
  local -a fields
  table="$(ps -e -o pgid= -o stat= 2>/dev/null)" || return 2
  while read -r line stat; do
    if [ "$line" = "$group" ] && [ "${stat:0:1}" != Z ]; then
      found=true
      break
    fi
  done <<<"$table"
  if [ "$found" = false ]; then
    return 1
  fi
  if [ -n "$start" ] && { read -r line <"/proc/$group/stat"; } 2>/dev/null; then
    # comm(2 番目)は空白や括弧を含みうるため、最後の `)` より後ろだけを数える(開始時刻は全体の 22 番目)
    read -r -a fields <<<"${line##*) }"
    if [ "${fields[19]:-}" != "$start" ]; then
      return 1
    fi
  fi
  return 0
}

# プロセスグループを止める: TERM → timeout 秒まで待つ → 残っていれば KILL → 1 つも残っていないことを確かめる
# 引数: group start_time(空可) timeout_sec
# 戻り値: 0 … 止まったことを確かめた / 1 … 確かめられない
implementation_process_stop_group() {
  local group="$1" start="$2" deadline=$((SECONDS + $3)) status signal
  for signal in TERM KILL; do
    status=0
    implementation_process_group_is_alive "$group" "$start" || status=$?
    case "$status" in
      1) return 0 ;;
      2) return 1 ;;
    esac
    kill "-$signal" -- "-$group" 2>/dev/null || true
    if [ "$signal" = KILL ]; then
      # KILL の後は、カーネルが片付けるまでの短い間だけ待つ
      deadline=$((SECONDS + 5))
    fi
    while [ "$SECONDS" -le "$deadline" ]; do
      pause_seconds 0.2
      status=0
      implementation_process_group_is_alive "$group" "$start" || status=$?
      if [ "$status" -eq 1 ]; then
        return 0
      fi
    done
  done
  return 1
}
