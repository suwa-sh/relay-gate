#!/usr/bin/env bats
# shellcheck disable=SC2016  # スタブと実装スクリプトの本文は展開させずに書く
# UC 5ebe8db7(実装スクリプトを実行して Runner Result を出力する)× tier-facade: gateway/ssh_adapter.sh の単体テスト。
# 対象: spec.md「計算ルール一覧」(SSH コマンド)、tier-facade.md「出力契約」(実行方式: SSH 実行)、
#       契約 runner IF の standard_runner.ssh_launch(付けるオプションは -n と -o BatchMode=yes だけ)。
# SSH は実ホストへ接続しない(起動引数だけを確かめる。起動は test/gateway/implementation_process.bats)。

bats_require_minimum_version 1.5.0

setup() {
	# shellcheck source=/dev/null
	source "$BATS_TEST_DIRNAME/../../src/gateway/ssh_adapter.sh"
	FAKE_BIN="$BATS_TEST_TMPDIR/bin"
	mkdir -p "$FAKE_BIN"
}

# ssh のスタブ(引数の本文を実行する)
write_ssh_stub() {
	{
		printf '%s\n' '#!/usr/bin/env bash'
		printf '%s\n' "$@"
	} >"$FAKE_BIN/ssh"
	chmod +x "$FAKE_BIN/ssh"
}

@test "ssh_adapter_build_argv_接続先とコマンドを渡した場合_契約のオプションだけを付けてuser@hostとコマンドを1引数にすること" {
	# Act
	ssh_adapter_build_argv batch host-green-01 "cd /var/app/work && /opt/app/bin/job001.sh 'p2 p3'"

	# Assert
	[ "$(printf 'arg=%s\n' "${SSH_ADAPTER_ARGV[@]}")" = "arg=ssh
arg=-n
arg=-o
arg=BatchMode=yes
arg=-o
arg=ConnectTimeout=30
arg=-o
arg=ServerAliveInterval=15
arg=-o
arg=ServerAliveCountMax=4
arg=batch@host-green-01
arg=cd /var/app/work && /opt/app/bin/job001.sh 'p2 p3'" ]
}

@test "ssh_adapter_is_available_PATHにsshが無い場合_偽であること" {
	# Arrange
	local empty="$BATS_TEST_TMPDIR/empty-bin"
	mkdir -p "$empty"

	# Act / Assert
	PATH="$empty" run ! ssh_adapter_is_available
	write_ssh_stub 'exit 0'
	PATH="$FAKE_BIN" run -0 ssh_adapter_is_available
}

@test "ssh_adapter_run_案内の行が混ざる場合_一致する行だけを見つけ終了コードを返すこと" {
	# Arrange
	write_ssh_stub 'echo "Welcome"' 'echo "relay-gate-record=yes"' 'echo cause >&2' 'exit 7'
	PATH="$FAKE_BIN:$PATH"
	local status=0

	# Act
	ssh_adapter_run 0 "$BATS_TEST_TMPDIR/err" batch host-green-01 true || status=$?

	# Assert
	[ "$status" -eq 7 ]
	[ "$(cat "$BATS_TEST_TMPDIR/err")" = cause ]
	ssh_adapter_output_has "relay-gate-record=yes"
	run ! ssh_adapter_output_has "relay-gate-record"
}

@test "ssh_adapter_run_上限の秒数を過ぎた場合_打ち切って失敗すること" {
	write_ssh_stub 'exec sleep 30'
	PATH="$FAKE_BIN:$PATH"
	local status=0
	ssh_adapter_run 1 /dev/null batch host-green-01 true || status=$?
	[ "$status" -eq 124 ]
}
