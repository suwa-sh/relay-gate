#!/usr/bin/env bash
# 標準の slot runner を実プロセスで起動する単体テストの補助。bats の setup から load して使う。
# 仕様の例示のホスト名(host-green-01 など)を使うテストが実ホストへ接続しないよう、PATH の先頭に ssh のスタブを置く
# (UC「実装スクリプトを実行して Runner Result を出力する」で、runner が解決・保存の後に実装を SSH 実行するようになったため)。
# スタブは呼び出しごとに「call」の行と起動引数(1 行 1 引数)を RUNNER_STUB_SSH_RECORD に記録し、何も出さず終了コード 0 で終わる。

# PATH の先頭に ssh のスタブを置く(この後に組み立てる `PATH="$PATH"` にも効く)
install_ssh_stub() {
	RUNNER_STUB_BIN="$BATS_TEST_TMPDIR/runner-stub-bin"
	RUNNER_STUB_SSH_RECORD="$BATS_TEST_TMPDIR/runner-stub-ssh-calls"
	mkdir -p "$RUNNER_STUB_BIN"
	{
		printf '%s\n' '#!/usr/bin/env bash'
		printf '{ echo call; printf "arg=%%s\\n" "$@"; } >>%q\n' "$RUNNER_STUB_SSH_RECORD"
		printf '%s\n' 'exit 0'
	} >"$RUNNER_STUB_BIN/ssh"
	chmod +x "$RUNNER_STUB_BIN/ssh"
	PATH="$RUNNER_STUB_BIN:$PATH"
}
