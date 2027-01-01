#!/usr/bin/env bash
# repository: ExecutionSpecRepository(facade/<run_id>/execution-spec.json への自 slot 節の一度きりの追加)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/
#       tier-facade.md「UC ロジック」(書き込み手順 1〜5 / クラッシュ耐性)「出力契約」(成果物: UTF-8、末尾改行、パーミッション 0640)/
#       spec.md「分岐条件一覧」(実行設定の確定条件 / 成果物公開判定)/
#       _cross-cutting/api/cli-command-contract.yaml artifact_layout(execution-spec.json / .tmp / execution-spec.lock)
# この層はメッセージを出さない(実行ログ・stderr.log は usecase が書く)。
# 依存: domain/execution_spec.sh, gateway/filesystem_adapter.sh(呼び出し元が先に source する)

EXECUTION_SPEC_FILE_NAME="execution-spec.json"
EXECUTION_SPEC_LOCK_NAME="execution-spec.lock"
# 成果物のパーミッション(tier-facade.md 出力契約。仮採用)
EXECUTION_SPEC_FILE_MODE="0640"
# lock を待つ上限(秒。tier-facade.md UC ロジック 手順 1: 最大 30 秒。仮採用)
EXECUTION_SPEC_LOCK_WAIT_SEC=30

# save_slot_spec_once の戻り値
EXECUTION_SPEC_REPO_SAVED=0
EXECUTION_SPEC_REPO_SLOT_EXISTS=1
EXECUTION_SPEC_REPO_WRITE_FAILED=2
EXECUTION_SPEC_REPO_INVALID=3

# save_slot_spec_once の結果
EXECUTION_SPEC_REPO_PATH="" # execution-spec.json のパス(保存先 URI)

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
  local run_dir="$1" run_id="$2" role="$3" slot_json="$4" document="$5" status=0
  EXECUTION_SPEC_REPO_PATH="$run_dir/$EXECUTION_SPEC_FILE_NAME"
  # run ディレクトリは facade が作る。runner を直接起動したときは、Runner Result と同じく runner が親ごと作る
  mkdir -p -- "$run_dir" 2>/dev/null || return "$EXECUTION_SPEC_REPO_WRITE_FAILED"
  # 手順 1: lock のファイルを開けない、または待っても取れないときは、書き込みの失敗とする
  filesystem_adapter_lock_acquire "$run_dir/$EXECUTION_SPEC_LOCK_NAME" "$EXECUTION_SPEC_LOCK_WAIT_SEC" \
    || return "$EXECUTION_SPEC_REPO_WRITE_FAILED"
  execution_spec_repo_save_locked "$EXECUTION_SPEC_REPO_PATH" "$run_id" "$role" "$slot_json" "$document" || status=$?
  # 手順 5: 実装へ渡さないよう、保存の直後に閉じる
  filesystem_adapter_lock_release
  return "$status"
}
