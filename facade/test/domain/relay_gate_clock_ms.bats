#!/usr/bin/env bats
# UC f0147a84(foreground slot の結果をジョブスケジューラへ中継する)× tier-facade: domain/relay_gate_clock.sh の relay_gate_clock_now_ms の単体テスト。
# 対象: tier-facade.md「UC ロジック」実行ログの duration_ms に使う現在時刻(ミリ秒)。経過時間そのものは確かめない。

bats_require_minimum_version 1.5.0

setup() {
	# shellcheck source=/dev/null
	source "$BATS_TEST_DIRNAME/../../src/domain/relay_gate_clock.sh"
}

@test "relay_gate_clock_now_ms_RELAY_GATE_NOWが設定されている場合_その時刻のepochミリ秒を返すこと" {
	# Arrange(2026-08-30T11:30:00Z = 1788089400)
	RELAY_GATE_NOW="2026-08-30T11:30:00Z"

	# Act
	relay_gate_clock_now_ms

	# Assert
	[ "$RELAY_GATE_CLOCK_MS" -eq 1788089400000 ]
}

@test "relay_gate_clock_now_ms_RELAY_GATE_NOWが無い場合_現在のepoch秒と同じ秒のミリ秒を返すこと" {
	# Arrange
	unset RELAY_GATE_NOW
	local before="$EPOCHSECONDS"

	# Act
	relay_gate_clock_now_ms

	# Assert(13 桁の整数で、秒に直すと呼び出しの前後の epoch 秒の間にある)
	[[ "$RELAY_GATE_CLOCK_MS" =~ ^[0-9]{13}$ ]]
	[ $((RELAY_GATE_CLOCK_MS / 1000)) -ge "$before" ]
	[ $((RELAY_GATE_CLOCK_MS / 1000)) -le "$EPOCHSECONDS" ]
}
