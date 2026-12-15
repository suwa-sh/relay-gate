#!/usr/bin/env bats
# shellcheck disable=SC2016  # スタブと実装スクリプトの本文は展開させずに書く
# UC 5ebe8db7(実装スクリプトを実行して Runner Result を出力する)× tier-facade: gateway/ssh_adapter.sh の単体テスト。
# 対象: spec.md「計算ルール一覧」(SSH コマンド)、tier-facade.md「出力契約」(実行方式: SSH 実行 / ローカル実行)、
#       契約 runner IF の standard_runner.ssh_launch(付けるオプションは -n と -o BatchMode=yes だけ)。
# SSH は実ホストへ接続しない(PATH の先頭の ssh のスタブで起動引数を確かめる)。ローカル実行は一時ディレクトリの実スクリプトを起動する。

bats_require_minimum_version 1.5.0

setup() {
	# shellcheck source=/dev/null
	source "$BATS_TEST_DIRNAME/../../src/gateway/ssh_adapter.sh"
	FAKE_BIN="$BATS_TEST_TMPDIR/bin"
	SSH_RECORD="$BATS_TEST_TMPDIR/ssh-calls"
	OUT="$BATS_TEST_TMPDIR/stdout.tmp"
	ERR="$BATS_TEST_TMPDIR/stderr.tmp"
	WORK="$BATS_TEST_TMPDIR/work"
	IMPL="$BATS_TEST_TMPDIR/impl.sh"
	mkdir -p "$FAKE_BIN" "$WORK"
}

# ssh のスタブ(起動引数を 1 行 1 引数で記録し、引数の本文を実行する)
write_ssh_stub() {
	{
		printf '%s\n' '#!/usr/bin/env bash'
		printf 'printf "arg=%%s\\n" "$@" >>%q\n' "$SSH_RECORD"
		printf '%s\n' "$@"
	} >"$FAKE_BIN/ssh"
	chmod +x "$FAKE_BIN/ssh"
}

write_impl() {
	printf '%s\n' '#!/usr/bin/env bash' "$@" >"$IMPL"
	chmod +x "$IMPL"
}

@test "ssh_adapter_run_remote_接続先とコマンドを渡した場合_-nと-o BatchMode=yesだけを付けてuser@hostとコマンドを1引数で渡すこと" {
	# Arrange
	write_ssh_stub 'echo out' 'echo err >&2' 'exit 3'
	PATH="$FAKE_BIN:$PATH"

	# Act
	ssh_adapter_run_remote "$OUT" "$ERR" batch host-green-01 "cd /var/app/work && /opt/app/bin/job001.sh 'p2 p3'"

	# Assert
	[ "$SSH_ADAPTER_EXIT_CODE" = "3" ]
	[ "$(cat "$SSH_RECORD")" = "arg=-n
arg=-o
arg=BatchMode=yes
arg=batch@host-green-01
arg=cd /var/app/work && /opt/app/bin/job001.sh 'p2 p3'" ]
	[ "$(cat "$OUT")" = "out" ]
	[ "$(cat "$ERR")" = "err" ]
}

@test "ssh_adapter_run_remote_呼び出し元の標準入力にデータがある場合_sshには渡さないこと" {
	# Arrange(スタブは標準入力を最後まで読んで stdout へ写す)
	write_ssh_stub 'cat'
	PATH="$FAKE_BIN:$PATH"

	# Act
	ssh_adapter_run_remote "$OUT" "$ERR" batch host-green-01 "true" <<<"secret input"

	# Assert
	[ "$SSH_ADAPTER_EXIT_CODE" = "0" ]
	[ ! -s "$OUT" ]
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

@test "ssh_adapter_run_local_実装が終わった場合_作業ディレクトリで引数を順に渡して起動し終了コードと出力を受け取ること" {
	# Arrange
	write_impl 'pwd' 'printf "[%s]\n" "$#" "$@"' 'echo err >&2' 'exit 4'
	local before="$PWD"

	# Act
	ssh_adapter_run_local "$OUT" "$ERR" "$WORK" "$IMPL" "p2 p3" a ""

	# Assert(runner 自身の作業ディレクトリは変わらない)
	[ "$SSH_ADAPTER_EXIT_CODE" = "4" ]
	[ "$(cat "$OUT")" = "$(cd "$WORK" && pwd)
[3]
[p2 p3]
[a]
[]" ]
	[ "$(cat "$ERR")" = "err" ]
	[ "$PWD" = "$before" ]
}

@test "ssh_adapter_run_local_呼び出し元の標準入力にデータがある場合_実装の標準入力は閉じていること" {
	# Arrange
	write_impl 'cat'

	# Act
	ssh_adapter_run_local "$OUT" "$ERR" "$WORK" "$IMPL" <<<"secret input"

	# Assert
	[ "$SSH_ADAPTER_EXIT_CODE" = "0" ]
	[ ! -s "$OUT" ]
}

@test "ssh_adapter_run_local_作業ディレクトリが無い場合_実装を起動せず0以外の終了コードで原因をstderrのファイルに残すこと" {
	# Arrange
	write_impl "touch $(printf '%q' "$BATS_TEST_TMPDIR/executed")"

	# Act
	ssh_adapter_run_local "$OUT" "$ERR" "$BATS_TEST_TMPDIR/no-such-dir" "$IMPL"

	# Assert
	[ "$SSH_ADAPTER_EXIT_CODE" != "0" ]
	[ ! -e "$BATS_TEST_TMPDIR/executed" ]
	[ -s "$ERR" ]
}

@test "ssh_adapter_run_local_実装スクリプトが無い場合か実行できない場合_シェルの終了コード127か126であること" {
	# Act / Assert
	ssh_adapter_run_local "$OUT" "$ERR" "$WORK" "$BATS_TEST_TMPDIR/no-such-script.sh"
	[ "$SSH_ADAPTER_EXIT_CODE" = "127" ]

	printf '%s\n' '#!/usr/bin/env bash' >"$IMPL"
	chmod -x "$IMPL"
	ssh_adapter_run_local "$OUT" "$ERR" "$WORK" "$IMPL"
	[ "$SSH_ADAPTER_EXIT_CODE" = "126" ]
}
