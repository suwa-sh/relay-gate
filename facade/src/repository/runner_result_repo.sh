#!/usr/bin/env bash
# repository: RunnerResultRepository(成果物ディレクトリ facade/<run_id>/<role>/ の Runner Result: started-at.txt と 3 ファイル)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/
#       tier-facade.md「出力契約」(成果物の表 / 状態導出規則)「UC ロジック」(クラッシュ耐性: mv の順序 stdout.log → stderr.log → exitcode.txt)/
#       spec.md「分岐条件一覧」(成果物公開判定 / slot 実行の状態導出規則)/
#       _cross-cutting/api/cli-command-contract.yaml artifact_layout(publish_rule / files)
# この層はメッセージを出さない(実行ログは usecase が書く)。
# 依存: domain/slot_execution.sh, gateway/filesystem_adapter.sh(呼び出し元が先に source する)

# 実装の出力を受ける一時ファイル(runner_result_repo_open が用意する)
RUNNER_RESULT_REPO_STDOUT_TMP=""
RUNNER_RESULT_REPO_STDERR_TMP=""

# started-at.txt が既にあるか(復元起動の二重起動の判定)
# 引数: role_dir
runner_result_repo_is_started() {
  [ -e "$1/$FILESYSTEM_ADAPTER_STARTED_AT_FILE" ] || [ -L "$1/$FILESYSTEM_ADAPTER_STARTED_AT_FILE" ]
}

# 実装の実行の直前: role ディレクトリが無ければ作り、started-at.txt を公開して、実装の stdout / stderr を受ける一時ファイルを用意する。
# 前回の途中の成果物(started-at.txt・一時ファイル・stdout.log / stderr.log)は置き換える
# 引数: role_dir started_at(UTC ISO 8601 秒精度 Z 付き)
# 戻り値: 0 … 用意した(RUNNER_RESULT_REPO_STDOUT_TMP / RUNNER_RESULT_REPO_STDERR_TMP に一時ファイル)/ 1 … 作れない・書けない
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
runner_result_repo_open() {
  local role_dir="$1" started_at="$2"
  RUNNER_RESULT_REPO_STDOUT_TMP=""
  RUNNER_RESULT_REPO_STDERR_TMP=""
  mkdir -p -- "$role_dir" 2>/dev/null || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_STARTED_AT_FILE" "$started_at" || return 1
  local name
  for name in "$FILESYSTEM_ADAPTER_STDOUT_FILE" "$FILESYSTEM_ADAPTER_STDERR_FILE"; do
    filesystem_adapter_prepare_tmp "$role_dir/$name" || return 1
    # 前回の途中で公開済みの確定名(exitcode.txt が無いまま残った stdout.log / stderr.log)は消す
    # (実行中に、今回の実行のものでない確定名を読ませない。通常のファイルであることは上で確かめ済み)
    if [ -e "$role_dir/$name" ]; then
      rm -f -- "$role_dir/$name" 2>/dev/null || return 1
    fi
  done
  RUNNER_RESULT_REPO_STDOUT_TMP="$role_dir/$FILESYSTEM_ADAPTER_STDOUT_FILE$FILESYSTEM_ADAPTER_TMP_SUFFIX"
  RUNNER_RESULT_REPO_STDERR_TMP="$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE$FILESYSTEM_ADAPTER_TMP_SUFFIX"
}

# 公開の前に、stderr.log になる一時ファイルの末尾へ relay-gate 自身の error 行を足す(SSH 失敗の原因)
# 引数: role_dir line...
runner_result_repo_append_stderr() {
  local role_dir="$1"
  shift
  filesystem_adapter_append_tmp "$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE" "$@"
}

# 条件「成果物公開判定」: 3 ファイルを stdout.log → stderr.log → exitcode.txt の順に確定名へ公開する
# (exitcode.txt の存在が 3 ファイル完備の合図)
# 引数: role_dir exit_code
# 戻り値: 0 … 公開した / 1 … どれかを公開できない(exitcode.txt は公開していない)
runner_result_repo_publish() {
  local role_dir="$1" exit_code="$2"
  filesystem_adapter_publish_tmp "$role_dir/$FILESYSTEM_ADAPTER_STDOUT_FILE" || return 1
  filesystem_adapter_publish_tmp "$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE" || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_EXITCODE_FILE" "$exit_code" || return 1
}

# 実装を実行せずに終える Runner Result を、既にある started-at.txt を書き換えずに揃える(復元起動の二重起動の報告。
# started-at.txt は先に起動した runner のもの): stdout.log(空)、stderr.log(error 行)、exitcode.txt の順
# 引数: role_dir exit_code stderr_line...
# 戻り値: 0 … 揃えた / 1 … どれかを書けない(exitcode.txt は公開していない)
runner_result_repo_publish_rejection() {
  local role_dir="$1" exit_code="$2"
  shift 2
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_STDOUT_FILE" || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE" "$@" || return 1
  filesystem_adapter_publish_file "$role_dir/$FILESYSTEM_ADAPTER_EXITCODE_FILE" "$exit_code" || return 1
}

# 条件「slot 実行の状態導出規則」: 成果物ディレクトリのファイル正本(exitcode.txt / aborted.txt / outcome.txt)から状態を導出する。
# 結果は SLOT_EXECUTION_STATUS(domain の judge_slot_status)
# 引数: role_dir
runner_result_repo_slot_status() {
  local role_dir="$1" exitcode_present=false aborted_present=false exit_code="" outcome=""
  if [ -e "$role_dir/$FILESYSTEM_ADAPTER_EXITCODE_FILE" ]; then
    exitcode_present=true
    if filesystem_adapter_read_exit_code "$role_dir"; then
      exit_code="$FILESYSTEM_ADAPTER_EXIT_CODE"
    fi
  fi
  if [ -e "$role_dir/$FILESYSTEM_ADAPTER_ABORTED_FILE" ]; then
    aborted_present=true
  fi
  { IFS= read -r outcome <"$role_dir/$FILESYSTEM_ADAPTER_OUTCOME_FILE"; } 2>/dev/null || true
  judge_slot_status "$exitcode_present" "$exit_code" "$aborted_present" "$outcome"
}

# runner_result_repo_load_foreground の結果(3 ファイルのパス、exitcode.txt の値、stdout.log / stderr.log のバイト数)
RUNNER_RESULT_REPO_FOREGROUND_STDOUT=""
RUNNER_RESULT_REPO_FOREGROUND_STDERR=""
RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE=""
RUNNER_RESULT_REPO_FOREGROUND_STDOUT_BYTES=""
RUNNER_RESULT_REPO_FOREGROUND_STDERR_BYTES=""

# exitcode.txt の中身が数値 1 行(`^[0-9]+$` かつ 0〜255。末尾の改行は有っても無くてもよい)なら、値を
# RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE に載せる(仕様: UC「foreground slot の結果をジョブスケジューラへ中継する」
# tier-facade.md「UC ロジック」バリデーション / spec.md「計算ルール一覧」終了コード)
# 引数: file
# 戻り値: 0 … 載せた / 1 … 無い・読めない・数値 1 行でない
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
runner_result_repo_read_single_exit_code() {
  local file="$1" value="" size newline=0
  RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE=""
  [ -f "$file" ] || return 1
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
  size="$(wc -c <"$file" 2>/dev/null)" || return 1
  size=$((size))
  if [ "$size" -ne $((${#value} + newline)) ]; then
    return 1
  fi
  # 先頭の 0 を外してから範囲を見る(8 進数と解釈させない。桁の多い値で演算を溢れさせない)
  value="${value#"${value%%[!0]*}"}"
  if [ "${#value}" -gt 3 ] || [ "$((10#${value:-0}))" -gt 255 ]; then
    return 1
  fi
  RUNNER_RESULT_REPO_FOREGROUND_EXIT_CODE="$((10#${value:-0}))"
}

# 条件「Runner Result 完備条件」: foreground の 3 ファイルが中継できる形で揃っているかを確かめ、パスと exitcode.txt の値を返す。
# stdout.log / stderr.log の内容は読み込まない(presentation が流す。バイト数は実行ログ用)
# 引数: role_dir
# 戻り値: 0 … 完備(RUNNER_RESULT_REPO_FOREGROUND_* に結果)/ 1 … 未完備(exitcode.txt が無い・数値 1 行でない、
#         stdout.log・stderr.log が通常のファイルでない・読めない)
# shellcheck disable=SC2034  # 結果のグローバル(呼び出し元が読む)
runner_result_repo_load_foreground() {
  local role_dir="$1" bytes
  RUNNER_RESULT_REPO_FOREGROUND_STDOUT="$role_dir/$FILESYSTEM_ADAPTER_STDOUT_FILE"
  RUNNER_RESULT_REPO_FOREGROUND_STDERR="$role_dir/$FILESYSTEM_ADAPTER_STDERR_FILE"
  RUNNER_RESULT_REPO_FOREGROUND_STDOUT_BYTES=""
  RUNNER_RESULT_REPO_FOREGROUND_STDERR_BYTES=""
  runner_result_repo_read_single_exit_code "$role_dir/$FILESYSTEM_ADAPTER_EXITCODE_FILE" || return 1
  if [ ! -f "$RUNNER_RESULT_REPO_FOREGROUND_STDOUT" ] || [ ! -r "$RUNNER_RESULT_REPO_FOREGROUND_STDOUT" ] \
    || [ ! -f "$RUNNER_RESULT_REPO_FOREGROUND_STDERR" ] || [ ! -r "$RUNNER_RESULT_REPO_FOREGROUND_STDERR" ]; then
    return 1
  fi
  bytes="$(wc -c <"$RUNNER_RESULT_REPO_FOREGROUND_STDOUT" 2>/dev/null)" || return 1
  RUNNER_RESULT_REPO_FOREGROUND_STDOUT_BYTES=$((bytes))
  bytes="$(wc -c <"$RUNNER_RESULT_REPO_FOREGROUND_STDERR" 2>/dev/null)" || return 1
  RUNNER_RESULT_REPO_FOREGROUND_STDERR_BYTES=$((bytes))
}
