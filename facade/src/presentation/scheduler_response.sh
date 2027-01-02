#!/usr/bin/env bash
# presentation: SchedulerResponse(ジョブスケジューラ応答: 標準出力 / 標準エラー / 終了コード)。
# 仕様: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/
#       tier-facade.md「出力契約」「UC ロジック」(中継の実装方針: cat で流す。変換しない。メモリに読み込まない)/
#       _cross-cutting/ux-ui/ui-design.md「適用範囲と適用外(無加工中継)」
# cat 自身のエラーメッセージは出さない(標準エラーは中継内容だけにする。失敗は戻り値で usecase へ返す)。

# stdout.log を標準出力へ無加工で流す
# 引数: file
relay_stdout() {
  # 標準出力が閉じているとき、cat の実装によっては成功を返す。複製できない(=閉じている)場合は流さずに失敗を返す
  { { cat -- "$1" >&3 2>/dev/null; } 3>&1; } 2>/dev/null
}

# stderr.log を標準エラーへ無加工で流す
# 引数: file
relay_stderr() {
  { cat -- "$1" >&3 2>/dev/null; } 3>&2
}

# exitcode.txt の値を終了コードにする
# 引数: exit_code(0〜255)
relay_exit_code() {
  return "$1"
}
