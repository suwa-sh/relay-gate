#!/usr/bin/env bats
# UC f0147a84 × tier-facade: bin/facade.sh の中継フェーズの単体テスト(S2 test-scaffold の最初の failing テスト)。
# 出典: UC「foreground slot の結果をジョブスケジューラへ中継する」tier-facade.md「出力契約」「UC ロジック」。
# 判定するのは入口から見える振る舞い(標準出力・標準エラー・終了コード・実行ログ)だけで、src/ の関数の分け方は固定しない
# (層ごとの単体テストは S4 の TDD で足す)。
# runner は BATS_TEST_TMPDIR に置く実スクリプトのスタブ。スタブは隣に置いたファイル(<スタブ>.stdout / .stderr / .exitcode)を
# 自分の role ディレクトリへ stdout.log / stderr.log / exitcode.txt として写す(無いファイルは書かない)。started-at.txt は必ず書く。
# RAPID_CROSSCHECK_MODE=off の設定だけを使うため、管理 DB は要らない(COMPLETED への更新は tier BDD が一時 PostgreSQL で確かめる)。
# 時間を確かめるテスト、大きな入力を作るテストは書かない。リポジトリの中にファイルを書かない(書くのは BATS_TEST_TMPDIR だけ)。

bats_require_minimum_version 1.5.0

setup() {
	HOME_DIR="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
	FACADE="$HOME_DIR/bin/facade.sh"
	CONFIG_DIR="$BATS_TEST_TMPDIR/config"
	ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts"
	LOG_DIR="$BATS_TEST_TMPDIR/logs"
	STUB_DIR="$BATS_TEST_TMPDIR/stubs"
	RELAYED_STDOUT="$BATS_TEST_TMPDIR/relayed.stdout"
	RELAYED_STDERR="$BATS_TEST_TMPDIR/relayed.stderr"
	mkdir -p "$CONFIG_DIR" "$ARTIFACT_ROOT" "$LOG_DIR" "$STUB_DIR"
	BLUE_RUNNER="$STUB_DIR/blue-runner.sh"
	write_result_runner "$BLUE_RUNNER"
	printf '%s\n' "BLUE_MODE=foreground" "GREEN_MODE=off" "RAPID_CROSSCHECK_MODE=off" "BLUE_IMPL=v1" "BLUE_RUNNER=$BLUE_RUNNER" \
		>"$CONFIG_DIR/feature-flag.env"
}

# 隣に置いたファイルを Runner Result として写すスタブ(--help には runner IF の版を返す)
write_result_runner() {
	cat >"$1" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "--help" ]; then
	echo "usage: stub-runner.sh"
	echo "runner-if-version=1"
	exit 0
fi
run_id=""
role=""
while [ "$#" -gt 0 ]; do
	case "$1" in
	--run-id)
		run_id="$2"
		shift 2
		;;
	--role)
		role="$2"
		shift 2
		;;
	--) break ;;
	*) shift ;;
	esac
done
dir="$RELAY_GATE_ARTIFACT_ROOT/facade/$run_id/$role"
mkdir -p "$dir"
echo started >"$dir/started-at.txt"
[ ! -f "$0.stdout" ] || cp "$0.stdout" "$dir/stdout.log"
[ ! -f "$0.stderr" ] || cp "$0.stderr" "$dir/stderr.log"
[ ! -f "$0.exitcode" ] || cp "$0.exitcode" "$dir/exitcode.txt"
STUB
	chmod +x "$1"
}

# facade.sh を起動し、標準出力と標準エラーをファイルへ保存する(バイト単位で比べるため、変数には取り込まない)。
# 終了コードは FACADE_STATUS に載せる
run_facade_saving_output() {
	FACADE_STATUS=0
	env \
		RELAY_GATE_CONFIG_DIR="$CONFIG_DIR" \
		RELAY_GATE_ARTIFACT_ROOT="$ARTIFACT_ROOT" \
		RELAY_GATE_LOG_DIR="$LOG_DIR" \
		"$FACADE" "$@" >"$RELAYED_STDOUT" 2>"$RELAYED_STDERR" || FACADE_STATUS=$?
}

# この起動で作られた成果物ディレクトリ(facade/<run_id>)。1 つだけのはず
run_dir() {
	local -a dirs=("$ARTIFACT_ROOT"/facade/*/)
	[ "${#dirs[@]}" -eq 1 ] && [ -d "${dirs[0]}" ] || return 1
	printf '%s\n' "${dirs[0]%/}"
}

# 中継がまだ無い間は、何が未実装かを添えて落とす(red の理由を読めるようにする)
not_implemented() {
	echo "not implemented: $1"
	echo "--- exit status: $FACADE_STATUS"
	echo "--- stdout:"
	cat "$RELAYED_STDOUT"
	echo "--- stderr:"
	cat "$RELAYED_STDERR"
	return 1
}

@test "facade_sh_foregroundの3ファイルが揃っている場合_stdout_logとstderr_logをバイト単位で同じ内容のまま出しexitcode_txtの値で終了すること" {
	# Arrange(stdout.log は末尾に改行が無い)
	printf 'line1\nline2' >"$BLUE_RUNNER.stdout"
	printf 'e1\n' >"$BLUE_RUNNER.stderr"
	printf '3\n' >"$BLUE_RUNNER.exitcode"

	# Act
	run_facade_saving_output JOB001

	# Assert
	local dir
	dir="$(run_dir)/blue"
	[ "$FACADE_STATUS" -eq 3 ] || not_implemented "exit with the value of exitcode.txt"
	cmp "$RELAYED_STDOUT" "$dir/stdout.log" || not_implemented "relay stdout.log to stdout byte for byte"
	cmp "$RELAYED_STDERR" "$dir/stderr.log" || not_implemented "relay stderr.log to stderr byte for byte"
}

@test "facade_sh_foregroundのexitcode_txtが無い場合_error行とartifact_dir行をstderrに出し何も中継せず終了コード6であること" {
	# Arrange(started-at.txt だけがある。stdout.log / stderr.log / exitcode.txt は無い)

	# Act
	run_facade_saving_output JOB001

	# Assert
	local dir run_id
	dir="$(run_dir)/blue"
	run_id="$(basename "$(run_dir)")"
	[ "$FACADE_STATUS" -eq 6 ] || not_implemented "exit 6 when exitcode.txt is missing"
	[ ! -s "$RELAYED_STDOUT" ] || not_implemented "relay nothing to stdout when the runner result is incomplete"
	local -a lines
	mapfile -t lines <"$RELAYED_STDERR"
	[ "${#lines[@]}" -eq 2 ] || not_implemented "report the incomplete runner result in 2 stderr lines"
	[ "${lines[0]}" = "error: foreground runner result incomplete run_id=$run_id role=blue" ] ||
		not_implemented "error line of the incomplete runner result"
	[ "${lines[1]}" = "artifact_dir: $dir" ] || not_implemented "artifact_dir line of the incomplete runner result"
}

@test "facade_sh_foregroundのexitcode_txtが数値1行でない場合_完備違反として何も中継せず終了コード6であること" {
	# Arrange
	printf 'out\n' >"$BLUE_RUNNER.stdout"
	printf 'err\n' >"$BLUE_RUNNER.stderr"
	printf 'abc\n' >"$BLUE_RUNNER.exitcode"

	# Act
	run_facade_saving_output JOB001

	# Assert
	local run_id
	run_id="$(basename "$(run_dir)")"
	[ "$FACADE_STATUS" -eq 6 ] || not_implemented "exit 6 when exitcode.txt is not a single number line"
	[ ! -s "$RELAYED_STDOUT" ] || not_implemented "relay nothing to stdout when the runner result is incomplete"
	local first
	IFS= read -r first <"$RELAYED_STDERR" || true
	[ "$first" = "error: foreground runner result incomplete run_id=$run_id role=blue" ] ||
		not_implemented "error line of the incomplete runner result"
}

@test "facade_sh_foregroundの結果を中継した場合_実行ログにrelay_startedとrelay_finishedを残すこと" {
	# Arrange
	printf 'processed 120 rows\n' >"$BLUE_RUNNER.stdout"
	printf 'warn: skipped 2 rows\n' >"$BLUE_RUNNER.stderr"
	printf '0\n' >"$BLUE_RUNNER.exitcode"

	# Act(--verbose: info を実行ログに出す)
	run_facade_saving_output --verbose JOB001

	# Assert(バイト数は stdout.log が 19、stderr.log が 21)
	local run_id log="$LOG_DIR/facade.sh.log"
	run_id="$(basename "$(run_dir)")"
	[ "$FACADE_STATUS" -eq 0 ]
	grep -q " relay started run_id=$run_id role=blue exit_code=0 stdout_bytes=19 stderr_bytes=21\$" "$log" ||
		not_implemented "execution log line 'relay started'"
	grep -Eq " relay finished run_id=$run_id duration_ms=[0-9]+\$" "$log" || not_implemented "execution log line 'relay finished'"
}

@test "facade_sh_foregroundのexitcode_txtが2行ある場合_完備違反として終了コード6でforeground_finishedを実行ログに残さないこと" {
	# Arrange(1 行目は数値だが、数値 1 行ではない)
	printf 'out\n' >"$BLUE_RUNNER.stdout"
	printf 'err\n' >"$BLUE_RUNNER.stderr"
	printf '0\n0\n' >"$BLUE_RUNNER.exitcode"

	# Act
	run_facade_saving_output JOB001

	# Assert
	[ "$FACADE_STATUS" -eq 6 ]
	[ ! -s "$RELAYED_STDOUT" ]
	run ! grep -q " foreground finished " "$LOG_DIR/facade.sh.log"
	run ! grep -q " relay started " "$LOG_DIR/facade.sh.log"
	grep -q " ERROR foreground runner result incomplete run_id=" "$LOG_DIR/facade.sh.log"
}

@test "facade_sh_backgroundのslotが失敗で終わっている場合_foregroundの3ファイルだけを中継し応答を変えないこと" {
	# Arrange(green は background で、終了コード 1 と別の内容を公開する)
	local green="$STUB_DIR/green-runner.sh"
	write_result_runner "$green"
	printf 'green out\n' >"$green.stdout"
	printf 'green err\n' >"$green.stderr"
	printf '1\n' >"$green.exitcode"
	printf 'blue out\n' >"$BLUE_RUNNER.stdout"
	printf 'blue err\n' >"$BLUE_RUNNER.stderr"
	printf '0\n' >"$BLUE_RUNNER.exitcode"
	printf '%s\n' "BLUE_MODE=foreground" "GREEN_MODE=background" "RAPID_CROSSCHECK_MODE=off" "BLUE_IMPL=v1" "GREEN_IMPL=v2" \
		"BLUE_RUNNER=$BLUE_RUNNER" "GREEN_RUNNER=$green" >"$CONFIG_DIR/feature-flag.env"

	# Act
	run_facade_saving_output JOB001

	# Assert
	[ "$FACADE_STATUS" -eq 0 ]
	[ "$(cat "$RELAYED_STDOUT")" = "blue out" ]
	[ "$(cat "$RELAYED_STDERR")" = "blue err" ]
}
