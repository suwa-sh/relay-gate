#!/usr/bin/env bash
# repository: ExecutionSpecRepository(facade/<run_id>/execution-spec.json への自 slot 節の一度きりの追加)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/
#       tier-facade.md「UC ロジック」(書き込み手順 1〜5 / クラッシュ耐性)「出力契約」(成果物: UTF-8、末尾改行、パーミッション 0640)/
#       spec.md「分岐条件一覧」(実行設定の確定条件 / 成果物公開判定)/
#       _cross-cutting/api/cli-command-contract.yaml artifact_layout(execution-spec.json / .tmp / execution-spec.lock/)
# この層はメッセージを出さない(実行ログ・stderr.log は usecase が書く)。
# 依存: domain/execution_spec.sh, domain/relay_gate_clock.sh, gateway/filesystem_adapter.sh(呼び出し元が先に source する)

EXECUTION_SPEC_FILE_NAME="execution-spec.json"
EXECUTION_SPEC_LOCK_NAME="execution-spec.lock"
# 成果物のパーミッション(tier-facade.md 出力契約。仮採用)
EXECUTION_SPEC_FILE_MODE="0640"
# lock 取得の再試行(tier-facade.md UC ロジック 手順 1: 0.5 秒待って再試行、最大 30 秒。仮採用)。
# RELAY_GATE_NOW の注入中は時計が進まないため、上限は待った回数(30 秒 ÷ 0.5 秒)で数える
EXECUTION_SPEC_LOCK_RETRY_INTERVAL_SEC="0.5"
EXECUTION_SPEC_LOCK_MAX_ATTEMPTS=60
# 残留 lock とみなす経過秒数(同 手順 1: mtime が 60 秒より古ければ強制取得。仮採用)
EXECUTION_SPEC_LOCK_STALE_SEC=60
# 残留 lock の回収を直列化するガードの名前(<lock>.reclaim。仕様に無い。回収の間だけ現れ、必ず解放する)。
# ガードを持った runner が落ちて残したガードも、lock と同じく mtime が 60 秒より古ければ残留とみなして片付ける
EXECUTION_SPEC_LOCK_RECLAIM_SUFFIX=".reclaim"

# save_slot_spec_once の戻り値
EXECUTION_SPEC_REPO_SAVED=0
EXECUTION_SPEC_REPO_SLOT_EXISTS=1
EXECUTION_SPEC_REPO_WRITE_FAILED=2
EXECUTION_SPEC_REPO_INVALID=3

# save_slot_spec_once の結果
EXECUTION_SPEC_REPO_PATH=""                # execution-spec.json のパス(保存先 URI)
EXECUTION_SPEC_REPO_RECLAIMED_AGE=""       # 残留 lock を強制取得したときの経過秒数(しなければ空)
EXECUTION_SPEC_REPO_GUARD_RECLAIMED_AGE="" # 残留したガードを片付けて取り直したときの経過秒数(しなければ空)

# 残留 lock の回収の前に呼ぶ差し込み口(既定では何もしない)。
# 古さを観測してから回収するまでの間に lock が入れ替わる順序を、テストが決定論的に作るためだけに使う
# 引数: lock_dir
execution_spec_repo_before_reclaim() {
  :
}

# lock の経過秒数(現在時刻 − mtime)を _EXECUTION_SPEC_REPO_LOCK_AGE に載せる。
# 残留の判定は「現在時刻」(RELAY_GATE_NOW の注入中はその値)と lock の mtime の差で行う
# 引数: lock_dir
# 戻り値: 0 … mtime を読めた / 1 … 無い・読めない
_EXECUTION_SPEC_REPO_LOCK_AGE=""
execution_spec_repo_lock_age() {
  _EXECUTION_SPEC_REPO_LOCK_AGE=""
  filesystem_adapter_mtime "$1" || return 1
  relay_gate_clock_now
  _EXECUTION_SPEC_REPO_LOCK_AGE=$((RELAY_GATE_CLOCK_EPOCH - FILESYSTEM_ADAPTER_MTIME))
}

# 回収のガードを取る。取れなければ、ガードの mtime が 60 秒より古いとき(持ち主の runner が落ちて残した)だけ
# rmdir して 1 回だけ取り直す。ガードは回収の数ミリ秒の間しか持たないため、60 秒より古ければ持ち主は生きていない
# 引数: guard_dir
# 戻り値: 0 … 取った(残留を片付けたときは経過秒数を EXECUTION_SPEC_REPO_GUARD_RECLAIMED_AGE に載せる)/ 1 … 取れない
# shellcheck disable=SC2034  # 結果のグローバル(EXECUTION_SPEC_REPO_GUARD_RECLAIMED_AGE。usecase が読む)
execution_spec_repo_acquire_guard() {
  local guard_dir="$1"
  if filesystem_adapter_lock_acquire "$guard_dir"; then
    return 0
  fi
  if ! execution_spec_repo_lock_age "$guard_dir" || [ "$_EXECUTION_SPEC_REPO_LOCK_AGE" -le "$EXECUTION_SPEC_LOCK_STALE_SEC" ]; then
    return 1
  fi
  filesystem_adapter_lock_release "$guard_dir"
  filesystem_adapter_lock_acquire "$guard_dir" || return 1
  EXECUTION_SPEC_REPO_GUARD_RECLAIMED_AGE="$_EXECUTION_SPEC_REPO_LOCK_AGE"
  return 0
}

# 残留 lock を回収して取り直す(手順 1 の強制取得 rmdir → mkdir)。
# 回収は <lock>.reclaim の mkdir で直列化し、ガードを持った状態で「lock がまだあり、まだ 60 秒より古いか」を確かめ直してから rmdir する。
# ガードの外で観測した古さだけで rmdir すると、その間に別の runner が回収して新しく取った lock を消してしまう(他 slot の節が失われる)。
# ガードは取れたら必ず解放する。取れなかったときは、ガードが 60 秒より古ければ(ガードを持った runner が落ちて残したもの)
# rmdir してから 1 回だけ取り直し、それでも取れなければ回収せず通常の再試行に戻る(ガードのためのガードは作らない)
# 引数: lock_dir
# 戻り値: 0 … 回収して取得した(経過秒数は EXECUTION_SPEC_REPO_RECLAIMED_AGE)/ 1 … 取得していない(通常の再試行へ)
# shellcheck disable=SC2034  # 結果のグローバル(EXECUTION_SPEC_REPO_RECLAIMED_AGE。usecase が読む)
execution_spec_repo_reclaim() {
  local lock_dir="$1" guard_dir="$1$EXECUTION_SPEC_LOCK_RECLAIM_SUFFIX" status=1
  execution_spec_repo_acquire_guard "$guard_dir" || return 1
  if execution_spec_repo_lock_age "$lock_dir" && [ "$_EXECUTION_SPEC_REPO_LOCK_AGE" -gt "$EXECUTION_SPEC_LOCK_STALE_SEC" ]; then
    filesystem_adapter_lock_release "$lock_dir"
    # rmdir の後の mkdir を通常の取得に先を越されたら、回収とせず通常の再試行へ戻る
    if filesystem_adapter_lock_acquire "$lock_dir"; then
      EXECUTION_SPEC_REPO_RECLAIMED_AGE="$_EXECUTION_SPEC_REPO_LOCK_AGE"
      status=0
    fi
  fi
  filesystem_adapter_lock_release "$guard_dir"
  return "$status"
}

# lock を取得する(手順 1)。取れなければ 0.5 秒ずつ待ち、mtime が 60 秒より古い lock は残留とみなして回収する
# 引数: lock_dir
# 戻り値: 0 … 取得した / 1 … 取得できない(作れない・待ちの上限)
# shellcheck disable=SC2034  # 結果のグローバル(EXECUTION_SPEC_REPO_RECLAIMED_AGE。usecase が読む)
execution_spec_repo_lock() {
  local lock_dir="$1" attempt=0 status
  EXECUTION_SPEC_REPO_RECLAIMED_AGE=""
  EXECUTION_SPEC_REPO_GUARD_RECLAIMED_AGE=""
  while :; do
    status=0
    filesystem_adapter_lock_acquire "$lock_dir" || status=$?
    case "$status" in
      "$FILESYSTEM_ADAPTER_LOCK_ACQUIRED") return 0 ;;
      "$FILESYSTEM_ADAPTER_LOCK_UNAVAILABLE") return 1 ;;
    esac
    if execution_spec_repo_lock_age "$lock_dir" && [ "$_EXECUTION_SPEC_REPO_LOCK_AGE" -gt "$EXECUTION_SPEC_LOCK_STALE_SEC" ]; then
      execution_spec_repo_before_reclaim "$lock_dir"
      if execution_spec_repo_reclaim "$lock_dir"; then
        return 0
      fi
      # 回収しなかった(ガードを取れない・確かめ直しで新しい lock だった・消えていた)ときは通常の再試行と同じく数えて待つ
    fi
    attempt=$((attempt + 1))
    if [ "$attempt" -ge "$EXECUTION_SPEC_LOCK_MAX_ATTEMPTS" ]; then
      return 1
    fi
    sleep "$EXECUTION_SPEC_LOCK_RETRY_INTERVAL_SEC" 2>/dev/null || true
  done
}

# lock を持った状態で、読み込み → 節の有無の判定 → 節の追加 → 一時ファイル → mv を行う(手順 2〜4)
# 引数: file run_id role slot_json new_document
# 戻り値: save_slot_spec_once と同じ
execution_spec_repo_save_locked() {
  local file="$1" run_id="$2" role="$3" slot_json="$4" document="$5"
  # 手順 2: ファイルがあれば読む。無ければ run 単位キーと空の slots の新しい文書から始める
  if [ -e "$file" ] || [ -L "$file" ]; then
    filesystem_adapter_read_text "$file" || return "$EXECUTION_SPEC_REPO_INVALID"
    document="$FILESYSTEM_ADAPTER_TEXT"
  fi
  execution_spec_scan "$document" "$run_id" || return "$EXECUTION_SPEC_REPO_INVALID"
  # 手順 3: 自 slot の節が既にあれば、内容を比べずに何もしない(ファイルを書き直さない)
  if execution_spec_has_slot "$role"; then
    return "$EXECUTION_SPEC_REPO_SLOT_EXISTS"
  fi
  execution_spec_append_slot "$document" "$slot_json"
  # 手順 4: 一時ファイル(execution-spec.json.tmp)へ全体を書き、mv で置き換える(UTF-8 のバイト列のまま、末尾改行)
  filesystem_adapter_publish_file_with_mode "$EXECUTION_SPEC_FILE_MODE" "$file" "$EXECUTION_SPEC_DOCUMENT" \
    || return "$EXECUTION_SPEC_REPO_WRITE_FAILED"
  return "$EXECUTION_SPEC_REPO_SAVED"
}

# 条件「実行設定の確定条件」: run ディレクトリの execution-spec.json に、自 slot の節が無いときだけ節を追加する。
# run 単位キーはファイルを新しく作るときだけ new_document から書き、以後は変えない。他 slot の節も変えない。
# lock は手順 2〜4 が失敗しても必ず解放する(手順 5)
# 引数: run_dir run_id role slot_json(execution_spec_slot_json の結果) new_document(execution_spec_new_document の結果)
# 戻り値: 0 … 追加した / 1 … 自 slot の節が既にある(何もしていない)/ 2 … 書き込みの失敗(lock の取得の失敗を含む)/
#         3 … 既存の文書を解析できない(slots が無い・run_id が一致しない・読めないを含む)
# shellcheck disable=SC2034  # 結果のグローバル(EXECUTION_SPEC_REPO_PATH。呼び出し元が読む)
save_slot_spec_once() {
  local run_dir="$1" run_id="$2" role="$3" slot_json="$4" document="$5" lock_dir status=0
  EXECUTION_SPEC_REPO_PATH="$run_dir/$EXECUTION_SPEC_FILE_NAME"
  lock_dir="$run_dir/$EXECUTION_SPEC_LOCK_NAME"
  # run ディレクトリは facade が作る。runner を直接起動したときは、Runner Result と同じく runner が親ごと作る
  mkdir -p -- "$run_dir" 2>/dev/null || return "$EXECUTION_SPEC_REPO_WRITE_FAILED"
  execution_spec_repo_lock "$lock_dir" || return "$EXECUTION_SPEC_REPO_WRITE_FAILED"
  execution_spec_repo_save_locked "$EXECUTION_SPEC_REPO_PATH" "$run_id" "$role" "$slot_json" "$document" || status=$?
  filesystem_adapter_lock_release "$lock_dir"
  return "$status"
}
