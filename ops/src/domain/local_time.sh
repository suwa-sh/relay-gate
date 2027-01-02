#!/usr/bin/env bash
# domain: ローカル時刻の日時(run_id の先頭・管理 DB の日時)から epoch 秒への変換。
# 仕様: _cross-cutting/api/cli-command-contract.yaml conventions.datetime(ローカルタイムゾーン・秒精度・指示子なし)
# 依存: domain/relay_gate_clock.sh
# shellcheck disable=SC2034  # 結果のグローバル(ほかの層が読む)

# 結果は LOCAL_TIME_EPOCH
# 引数: 先頭が yyyymmddThhmmss の文字列
# 戻り値: 0 … 変換した / 1 … 暦に無い日時
LOCAL_TIME_EPOCH=""
local_time_epoch() {
  local text="$1" offset utc
  relay_gate_clock_parse_utc "${text:0:4}-${text:4:2}-${text:6:2}T${text:9:2}:${text:11:2}:${text:13:2}Z" || return 1
  utc="$RELAY_GATE_CLOCK_EPOCH"
  LOCAL_TIME_EPOCH="$utc"
  # その日時の UTC との差を引く(差は、求めた時刻でもう一度確かめる)
  for _ in 1 2; do
    printf -v offset '%(%z)T' "$LOCAL_TIME_EPOCH"
    LOCAL_TIME_EPOCH=$((utc - (${offset:0:1}1) * (10#${offset:1:2} * 3600 + 10#${offset:3:2} * 60)))
  done
}
