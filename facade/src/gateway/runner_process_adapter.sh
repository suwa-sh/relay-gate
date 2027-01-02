#!/usr/bin/env bash
# gateway: RunnerProcessAdapter(slot runner のプロセス起動と PID の取得)。
# 仕様: tier-facade.md「起動する runner IF(呼び出し側の契約)」(`<runner> --run-id <run_id> --job-id <JOB_ID> --role blue|green
#       --mode foreground|background -- [PARAM...]`。background も foreground も `&` で起動して PID を記録する。runner へ渡す環境変数)/
#       「出力契約」終了コード 6(runner プロセスの起動失敗(exec 不可))/
#       「クラッシュ耐性」(runner は親を失っても継続する。setsid で起動。仮採用)/
#       _cross-cutting/api/cli-command-contract.yaml commands の facade.sh の notes(引き継ぐ環境変数。RELAY_GATE_HOME は渡さない)
# 実装で決めた前提(AssumptionRecord):
#   - runner の標準入力は /dev/null、標準出力と標準エラーは /dev/null へつなぐ(runner は stdout / stderr に出さない契約。
#     facade の stdout / stderr を runner に継承させると、facade の終了後も background の runner が出力先を開いたままになる)。
#     例外は記録なしの実行(RELAY_GATE_RECORD=off)で、facade の stdout / stderr をそのまま渡す
#   - bash のジョブ制御(set -m)を起動の間だけ有効にして、runner を facade とは別のプロセスグループの先頭にする
#     (PID がプロセスグループの番号になる。端末の Ctrl+C は facade だけが受け、止める順は facade が決める)
#   - exec の成否は、起動ごとに作る名前付きパイプ(TMPDIR の下の一時ディレクトリ)で子から親へ知らせる。
#     runner を exec する層(bash)は、見張りの coproc を始めた後に最初に開始の合図の行を書く。
#     この層は close-on-exec の coproc のパイプを持ち、exec に成功するとそのパイプが閉じる。
#     exec に失敗したときだけ、coproc が名前付きパイプへ失敗を書く。親は 1 行目に開始の合図を待ち、
#     合図の後の EOF を成功、合図の後の失敗の行を失敗とする。合図の無い EOF(見張る層より前の失敗)も失敗
#     (runner の終了は待たない。PID は runner 自身の PID のまま)

# 起動した runner の PID(runner_process_adapter_launch の結果)
RUNNER_PROCESS_PID=""
# runner へ渡す環境変数(NAME=value の並び。呼び出し元が組み立てる)と、親から引き継がせない環境変数の名前
RUNNER_PROCESS_ENV=()
RUNNER_PROCESS_UNSET=()
# runner に渡さずに閉じるファイル記述子(receiver.lock など)と、facade の stdout / stderr をそのまま渡すか(記録なしの実行)
RUNNER_PROCESS_CLOSE_FDS=()
RUNNER_PROCESS_PASS_OUTPUT=false
# exec の失敗を知らせる行と、exec を見張る層が始まったことを知らせる行
RUNNER_PROCESS_EXEC_FAILED="exec-failed"
RUNNER_PROCESS_WATCH_STARTED="watch-started"
# runner を exec する層(bash -c で動かす)。引数: 名前付きパイプの書き込み側の fd 番号 runner [引数...]
# 見張りの coproc を始めたら、最初に開始の合図の行を書く(この行が無い EOF は、この層が始まる前の失敗)。
# coproc のパイプは close-on-exec のため、exec に成功すると coproc が EOF を読んで何も書かずに終わる。
# exec に失敗したとき(execfail で続行する)だけ、coproc へ失敗を渡し、coproc が名前付きパイプへ失敗の行を書く
# shellcheck disable=SC2016  # 子の bash で展開する
RUNNER_PROCESS_EXEC_SCRIPT='status_fd="$1"
shift
coproc RELAY_GATE_EXEC_WATCH { IFS= read -r line || line=""; if [ "$line" = failed ]; then printf "%s\n" "exec-failed" >&"$status_fd"; fi; }
if [ -z "${RELAY_GATE_EXEC_WATCH_PID:-}" ]; then
  printf "%s\n" "exec-failed" >&"$status_fd"
  exit 126
fi
printf "%s\n" "watch-started" >&"$status_fd"
exec {status_fd}>&-
shopt -s execfail
exec "$@"
printf "%s\n" failed >&"${RELAY_GATE_EXEC_WATCH[1]}"
exit 126'

# runner を runner IF で起動する(待たない)
# 引数: runner(解決後のパス) run_id job_id role mode [PARAM...]
# 戻り値: 0 … 起動した(RUNNER_PROCESS_PID に PID)/ 1 … 起動できなかった(実体が実行可能なファイルでない・exec の失敗・
#         名前付きパイプを作れない・exec を見張る層が始まる前に終わった)
runner_process_adapter_launch() {
  local runner="$1" run_id="$2" job_id="$3" role="$4" mode="$5" work_dir status_pipe status_fd first="" line=""
  shift 5
  RUNNER_PROCESS_PID=""
  if [ ! -f "$runner" ] || [ ! -x "$runner" ]; then
    return 1
  fi
  if ! work_dir="$(mktemp -d "${TMPDIR:-/tmp}/relay-gate-launch.XXXXXX" 2>/dev/null)" || [ -z "$work_dir" ]; then
    return 1
  fi
  status_pipe="$work_dir/exec-status"
  if ! mkfifo -m 600 "$status_pipe" 2>/dev/null; then
    rm -rf -- "$work_dir"
    return 1
  fi
  # facade の stdout / stderr を渡さないときは、ここで /dev/null へつなぐ
  local out_fd err_fd
  if [ "$RUNNER_PROCESS_PASS_OUTPUT" = true ]; then
    exec {out_fd}>&1 {err_fd}>&2
  else
    exec {out_fd}>/dev/null {err_fd}>/dev/null
  fi
  set -m
  (
    # 最初に名前付きパイプの書き込み側を開く(親の読み込み側の open はこれを待つ)
    exec {status_fd}>"$status_pipe"
    exec >&"$out_fd" 2>&"$err_fd" {out_fd}>&- {err_fd}>&-
    local name assignment
    for name in ${RUNNER_PROCESS_CLOSE_FDS[@]+"${RUNNER_PROCESS_CLOSE_FDS[@]}"}; do
      exec {name}>&-
    done
    for name in ${RUNNER_PROCESS_UNSET[@]+"${RUNNER_PROCESS_UNSET[@]}"}; do
      unset "$name"
    done
    for assignment in ${RUNNER_PROCESS_ENV[@]+"${RUNNER_PROCESS_ENV[@]}"}; do
      export "${assignment?}"
    done
    shopt -s execfail
    exec "$BASH" -c "$RUNNER_PROCESS_EXEC_SCRIPT" relay-gate-runner-exec "$status_fd" \
      "$runner" --run-id "$run_id" --job-id "$job_id" --role "$role" --mode "$mode" -- "$@"
    printf '%s\n' "$RUNNER_PROCESS_EXEC_FAILED" >&"$status_fd"
    exit 126
  ) </dev/null >/dev/null 2>&1 &
  RUNNER_PROCESS_PID="$!"
  set +m
  exec {out_fd}>&- {err_fd}>&-
  exec {status_fd}<"$status_pipe"
  # 1 行目は開始の合図(無ければ見張る層が始まる前の失敗)。合図の後は EOF(exec の成功)か失敗の行
  IFS= read -r -u "$status_fd" first || first=""
  if [ "$first" = "$RUNNER_PROCESS_WATCH_STARTED" ]; then
    IFS= read -r -u "$status_fd" line || line=""
  else
    line="$RUNNER_PROCESS_EXEC_FAILED"
  fi
  exec {status_fd}<&-
  rm -rf -- "$work_dir"
  if [ -n "$line" ]; then
    # 起動に失敗した子はすぐに終わる(回収して PID を残さない)
    wait "$RUNNER_PROCESS_PID" 2>/dev/null || true
    RUNNER_PROCESS_PID=""
    return 1
  fi
  [ -n "$RUNNER_PROCESS_PID" ]
}

# runner の終了を待つ。自分がシグナルを受けて待ちが中断されたときも戻る
# 引数: pid
# 戻り値: 0 … 終わった(RUNNER_PROCESS_EXIT_CODE に終了コード)/ 1 … まだ動いている(シグナルで中断された)
RUNNER_PROCESS_EXIT_CODE=""
runner_process_adapter_wait() {
  local status=0 again=0
  # runner がシグナルで終わったときにシェルが出す知らせは捨てる(標準エラーを汚さない)
  { wait "$1"; } 2>/dev/null || status=$?
  if [ "$status" -gt 128 ]; then
    if kill -0 "$1" 2>/dev/null; then
      return 1
    fi
    # 中断と終了が重なったときの値(自分が受けたシグナルの番号)を、子の終了コードと取り違えない
    { wait "$1"; } 2>/dev/null || again=$?
    if [ "$again" -ne 127 ]; then
      status="$again"
    fi
  fi
  # shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
  RUNNER_PROCESS_EXIT_CODE="$status"
}

# runner がまだ動いているか(終わった子は bash が回収するため、kill -0 で分かる)
# 引数: pid
runner_process_adapter_is_alive() {
  kill -0 "$1" 2>/dev/null
}

# runner のプロセスグループへシグナルを送る
# 引数: signal pid
runner_process_adapter_signal_group() {
  kill "-$1" -- "-$2" 2>/dev/null || true
}

# その run の role の runner が、このホスト(コンテナ)で動いているか(自分が起動していない runner を、runner IF の引数で見分ける)
# 引数: run_id role
runner_process_adapter_run_is_active() {
  local stat args table
  table="$(ps -e -ww -o stat= -o args= 2>/dev/null)" || return 1
  while read -r stat args; do
    if [[ "$stat" != Z* && "$args" == *" --run-id $1 --job-id "*" --role $2 --mode "* ]]; then
      return 0
    fi
  done <<<"$table"
  return 1
}
