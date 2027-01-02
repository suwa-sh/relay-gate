#!/usr/bin/env bash
# gateway: 待ちの刻み(状態の変化をファイルで確かめる間の短い休み)。
# 長い業務処理を待つ間、刻みのたびに外部コマンド(sleep)を起動しないように、書き手のいないパイプの読み取りの時間切れで待つ。
# パイプを用意できない環境では sleep に頼る。シグナルを受けると、待ちの途中でも戻ることがある(呼び出し元が状態を確かめ直す)。

PAUSE_FD=""

# 指定した秒数だけ待つ
# 引数: seconds(小数可)
pause_seconds() {
  if [ -z "$PAUSE_FD" ]; then
    # 読み書き両用で開くと、書き手が終わっても EOF にならない
    { exec {PAUSE_FD}<> <(:); } 2>/dev/null || PAUSE_FD=none
  fi
  if [ "$PAUSE_FD" = none ]; then
    sleep "$1" || true
    return 0
  fi
  IFS= read -r -t "$1" -u "$PAUSE_FD" _ 2>/dev/null || true
}
