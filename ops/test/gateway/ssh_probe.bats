#!/usr/bin/env bats
# gateway/ssh_probe.sh の単体テスト(ssh はスタブ。実ホストへ接続しない)。
# 出典: cli-command-contract.yaml commands[list-anomalies.sh].notes(接続先ごとに 1 回、同時に 8 まで、全体で 10 秒)

setup() {
	source "$BATS_TEST_DIRNAME/../../src/gateway/ssh_probe.sh"
	export STUB="$BATS_TEST_TMPDIR"
	PATH="$STUB:$PATH"
}

# ssh の代わりに、接続先の名前($4 の前)で動きを変えるスタブを置く
write_ssh() {
	printf '%s\n' '#!/usr/bin/env bash' 'target="${@: -2:1}"' 'echo "$*" >>"$STUB/calls"' "$@" >"$STUB/ssh"
	chmod +x "$STUB/ssh"
}

@test "接続_つながる場合_標準入力を渡して出力を受け取ること" {
	write_ssh 'echo "$target: $(cat)"'
	SSH_PROBE_TARGETS=(batch@h1 batch@h2)
	SSH_PROBE_INPUTS=($'a\nb\n' $'c\n')
	ssh_probe_run "the command"
	[[ "${SSH_PROBE_OUTPUTS[0]}" == $'batch@h1: a\nb\n'* ]]
	[[ "${SSH_PROBE_OUTPUTS[1]}" == $'batch@h2: c\n'* ]]
	[ "${SSH_PROBE_REASONS[*]}" = " " ]
	[ "$(sort "$STUB/calls" | head -n 1)" = "-o BatchMode=yes -o ConnectTimeout=5 batch@h1 the command" ]
	[ "$(wc -l <"$STUB/calls")" -eq 2 ]
}

@test "接続_つながらない場合_理由がconnectであること" {
	write_ssh 'exit 255'
	SSH_PROBE_TARGETS=(batch@h1)
	SSH_PROBE_INPUTS=("")
	ssh_probe_run "the command"
	[ "${SSH_PROBE_REASONS[0]}" = connect ]
}

@test "接続_接続先が9つの場合_同時に8つまでであること" {
	write_ssh 'echo start >>"$STUB/order"' 'sleep 1' 'echo end >>"$STUB/order"'
	local i
	for i in 1 2 3 4 5 6 7 8 9; do
		SSH_PROBE_TARGETS+=("batch@h$i")
		SSH_PROBE_INPUTS+=("")
	done
	ssh_probe_run "the command"
	[ "$(awk '/start/ { n++ } /end/ { n-- } n > max { max = n } END { print max }' "$STUB/order")" -eq 8 ]
	[ "$(grep -c end "$STUB/order")" -eq 9 ]
}

@test "接続_時間切れの場合_届いた分を残して理由がlimitになること" {
	SSH_PROBE_LIMIT_SEC=2
	write_ssh 'echo partial' '(trap "" TERM; sleep 30) &' 'wait'
	SSH_PROBE_TARGETS=(batch@h1)
	SSH_PROBE_INPUTS=("")
	SECONDS=0
	ssh_probe_run "the command"
	[ "$SECONDS" -le 6 ]
	[ "${SSH_PROBE_REASONS[0]}" = limit ]
	[[ "${SSH_PROBE_OUTPUTS[0]}" == partial* ]]
}
