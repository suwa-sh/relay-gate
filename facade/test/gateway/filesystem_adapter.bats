#!/usr/bin/env bats
# UC 7c41c7cd(ジョブマップで JOB_ID から実行先を解決する)× tier-facade: gateway/filesystem_adapter.sh の単体テスト。
# 対象: tier-facade.md「出力契約」(成果物(未定義・解決失敗時))と契約 artifact_layout.publish_rule(一時ファイル → mv)。
# I/O 境界は実体(BATS_TEST_TMPDIR の実ファイル)で確かめる。

bats_require_minimum_version 1.5.0

setup() {
	# shellcheck source=/dev/null
	source "$BATS_TEST_DIRNAME/../../src/gateway/filesystem_adapter.sh"
	ROLE_DIR="$BATS_TEST_TMPDIR/artifacts/facade/r1/green"
}

@test "filesystem_adapter_publish_failure_roleディレクトリが無い場合_ディレクトリを作って4ファイルを揃えtmpを残さないこと" {
	# Act
	run --separate-stderr filesystem_adapter_publish_failure "$ROLE_DIR" "2026-08-30T11:30:05Z" 2 "error: job map not found slot=green map=/m.csv"

	# Assert
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	[ -z "$stderr" ]
	[ "$(cat "$ROLE_DIR/started-at.txt")" = "2026-08-30T11:30:05Z" ]
	[ -f "$ROLE_DIR/stdout.log" ]
	[ ! -s "$ROLE_DIR/stdout.log" ]
	[ "$(cat "$ROLE_DIR/stderr.log")" = "error: job map not found slot=green map=/m.csv" ]
	[ "$(cat "$ROLE_DIR/exitcode.txt")" = "2" ]
	[ "$(wc -l <"$ROLE_DIR/exitcode.txt" | tr -d ' ')" = "1" ]
	[ -z "$(find "$ROLE_DIR" -name '*.tmp')" ]
}

@test "filesystem_adapter_publish_failure_stderrの行が複数の場合_渡した順に1行ずつ書くこと" {
	# Act
	filesystem_adapter_publish_failure "$ROLE_DIR" "2026-08-30T11:30:05Z" 2 "error: carriage return is not allowed line=1 path: /m.csv" "hint: use LF line endings"

	# Assert
	[ "$(sed -n 1p "$ROLE_DIR/stderr.log")" = "error: carriage return is not allowed line=1 path: /m.csv" ]
	[ "$(sed -n 2p "$ROLE_DIR/stderr.log")" = "hint: use LF line endings" ]
	[ "$(wc -l <"$ROLE_DIR/stderr.log" | tr -d ' ')" = "2" ]
}

@test "filesystem_adapter_publish_failure_roleディレクトリを作れない場合_何も出力せず1であること" {
	# Arrange(成果物ルートの位置に通常ファイルがある)
	printf 'x\n' >"$BATS_TEST_TMPDIR/artifacts"

	# Act
	run --separate-stderr filesystem_adapter_publish_failure "$ROLE_DIR" "2026-08-30T11:30:05Z" 2 "error: x"

	# Assert
	[ "$status" -eq 1 ]
	[ -z "$output" ]
	[ -z "$stderr" ]
}

@test "filesystem_adapter_publish_failure_途中のファイルを書けない場合_exitcode_txtを公開せず1であること" {
	# Arrange(stderr.log の一時ファイルの名前にディレクトリを置く。権限に頼らないため、実行ユーザーによらず書けない)
	mkdir -p "$ROLE_DIR/stderr.log.tmp"

	# Act
	run --separate-stderr filesystem_adapter_publish_failure "$ROLE_DIR" "2026-08-30T11:30:05Z" 2 "error: x"

	# Assert(完了マーカーの exitcode.txt は最後に公開するため、途中で失敗したら存在しない)
	[ "$status" -eq 1 ]
	[ -z "$output" ]
	[ -z "$stderr" ]
	[ ! -e "$ROLE_DIR/exitcode.txt" ]
	[ ! -e "$ROLE_DIR/stderr.log" ]
}

@test "filesystem_adapter_read_exit_code_数値1行のexitcode_txtの場合_値を載せること" {
	# Arrange
	mkdir -p "$ROLE_DIR"
	printf '7\n' >"$ROLE_DIR/exitcode.txt"

	# Act
	filesystem_adapter_read_exit_code "$ROLE_DIR"

	# Assert
	[ "$FILESYSTEM_ADAPTER_EXIT_CODE" = "7" ]
}

@test "filesystem_adapter_read_exit_code_最終行に改行が無く先頭に0がある場合_10進数として読むこと" {
	# Arrange
	mkdir -p "$ROLE_DIR"
	printf '010' >"$ROLE_DIR/exitcode.txt"

	# Act
	filesystem_adapter_read_exit_code "$ROLE_DIR"

	# Assert
	[ "$FILESYSTEM_ADAPTER_EXIT_CODE" = "10" ]
}

@test "filesystem_adapter_read_exit_code_ファイルが無い・数値でない・255を超える場合_1であること" {
	# Arrange
	mkdir -p "$ROLE_DIR"
	local content run_status

	# Act / Assert(ファイルなし)
	run_status=0
	filesystem_adapter_read_exit_code "$ROLE_DIR" || run_status=$?
	[ "$run_status" -eq 1 ]

	for content in "" "abc" "256" "-1" "1 2"; do
		printf '%s\n' "$content" >"$ROLE_DIR/exitcode.txt"
		run_status=0
		filesystem_adapter_read_exit_code "$ROLE_DIR" || run_status=$?
		[ "$run_status" -eq 1 ] || {
			echo "content=[$content] status=$run_status"
			return 1
		}
		[ -z "$FILESYSTEM_ADAPTER_EXIT_CODE" ]
	done
}

# ---- 起動時の二重起動判定(契約 runner IF の idempotency。attempt 3) ----

@test "filesystem_adapter_slot_state_roleディレクトリが無い・started-at_txtだけがある場合_openであること" {
	# Act / Assert(ディレクトリなし)
	filesystem_adapter_slot_state "$ROLE_DIR"
	[ "$FILESYSTEM_ADAPTER_SLOT_STATE" = "$FILESYSTEM_ADAPTER_SLOT_OPEN" ]

	# Act / Assert(started-at.txt だけ。通常起動では上書き再実行)
	mkdir -p "$ROLE_DIR"
	printf '2026-08-30T11:30:05Z\n' >"$ROLE_DIR/started-at.txt"
	filesystem_adapter_slot_state "$ROLE_DIR"
	[ "$FILESYSTEM_ADAPTER_SLOT_STATE" = "$FILESYSTEM_ADAPTER_SLOT_OPEN" ]
}

@test "filesystem_adapter_slot_state_exitcode_txtが無くaborted_txtがある場合_abortedであること" {
	# Arrange
	mkdir -p "$ROLE_DIR"
	printf '2026-08-30T11:40:00Z\n' >"$ROLE_DIR/aborted.txt"

	# Act
	run --separate-stderr filesystem_adapter_slot_state "$ROLE_DIR"
	filesystem_adapter_slot_state "$ROLE_DIR"

	# Assert
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	[ -z "$stderr" ]
	[ "$FILESYSTEM_ADAPTER_SLOT_STATE" = "$FILESYSTEM_ADAPTER_SLOT_ABORTED" ]
}

@test "filesystem_adapter_slot_state_exitcode_txtとaborted_txtの両方がある場合_exitcode_txtを優先してpublishedであること" {
	# Arrange(中止後に実装が終了して exitcode.txt を公開した slot)
	mkdir -p "$ROLE_DIR"
	printf '2026-08-30T11:40:00Z\n' >"$ROLE_DIR/aborted.txt"
	printf '143\n' >"$ROLE_DIR/exitcode.txt"

	# Act
	filesystem_adapter_slot_state "$ROLE_DIR"

	# Assert
	[ "$FILESYSTEM_ADAPTER_SLOT_STATE" = "$FILESYSTEM_ADAPTER_SLOT_PUBLISHED" ]
}

@test "filesystem_adapter_lock_acquire_mkdirの失敗の直後に持ち主が解放した場合_作れないと決めつけず取り直して取得すること" {
	# Arrange(1 回目の mkdir は「他の runner が持っていて失敗し、確認の前に解放された」ことにする。lock は残らない)
	local lock_dir="$BATS_TEST_TMPDIR/run/execution-spec.lock" first="$BATS_TEST_TMPDIR/first-mkdir"
	command mkdir -p "$BATS_TEST_TMPDIR/run"
	mkdir() {
		if [ ! -e "$first" ]; then
			: >"$first"
			return 1
		fi
		command mkdir "$@"
	}

	# Act
	local status=0
	filesystem_adapter_lock_acquire "$lock_dir" || status=$?

	# Assert
	[ "$status" -eq "$FILESYSTEM_ADAPTER_LOCK_ACQUIRED" ]
	[ -d "$lock_dir" ]
}

@test "filesystem_adapter_lock_acquire_親ディレクトリが無い場合_取り直しても作れず作れないを返すこと" {
	# Act
	local status=0
	filesystem_adapter_lock_acquire "$BATS_TEST_TMPDIR/missing/execution-spec.lock" || status=$?

	# Assert
	[ "$status" -eq "$FILESYSTEM_ADAPTER_LOCK_UNAVAILABLE" ]
}

@test "filesystem_adapter_lock_acquire_lockが既にある場合_取り直さず既にあるを返すこと" {
	# Arrange
	mkdir -p "$BATS_TEST_TMPDIR/run/execution-spec.lock"

	# Act
	local status=0
	filesystem_adapter_lock_acquire "$BATS_TEST_TMPDIR/run/execution-spec.lock" || status=$?

	# Assert
	[ "$status" -eq "$FILESYSTEM_ADAPTER_LOCK_HELD" ]
}

@test "filesystem_adapter_lock_acquire_取り直すたびに競合で失敗し親へは書き込める場合_作れないではなく既にあるを返すこと" {
	# Arrange(mkdir は毎回「他の runner が持っていて失敗し、確認の前に解放された」ことにする)
	command mkdir -p "$BATS_TEST_TMPDIR/run"
	mkdir() { return 1; }

	# Act
	local status=0
	filesystem_adapter_lock_acquire "$BATS_TEST_TMPDIR/run/execution-spec.lock" || status=$?

	# Assert(呼び出し元は待って再試行する)
	[ "$status" -eq "$FILESYSTEM_ADAPTER_LOCK_HELD" ]
}

@test "filesystem_adapter_lock_acquire_親ディレクトリが読み取り専用の場合_作れないを返すこと" {
	# Arrange
	mkdir -p "$BATS_TEST_TMPDIR/run"
	chmod 0555 "$BATS_TEST_TMPDIR/run"

	# Act
	local status=0
	filesystem_adapter_lock_acquire "$BATS_TEST_TMPDIR/run/execution-spec.lock" || status=$?
	chmod 0755 "$BATS_TEST_TMPDIR/run"

	# Assert
	[ "$status" -eq "$FILESYSTEM_ADAPTER_LOCK_UNAVAILABLE" ]
}

@test "filesystem_adapter_lock_acquire_mkdirが既にあるlockにも成功を返す環境の場合_持ち主の印があれば既にあるを返すこと" {
	# Arrange(同時に実行した mkdir が両方とも成功を返す実装を、常に成功する mkdir で再現する。相手は印を置き終えている)
	local lock_dir="$BATS_TEST_TMPDIR/run/execution-spec.lock"
	command mkdir -p "$lock_dir"
	: >"$lock_dir/owner"
	mkdir() { command mkdir -p "$@"; }

	# Act
	local status=0
	filesystem_adapter_lock_acquire "$lock_dir" || status=$?

	# Assert(相手の lock を自分のものにしない。印にも触れない)
	[ "$status" -eq "$FILESYSTEM_ADAPTER_LOCK_HELD" ]
	[ -f "$lock_dir/owner" ]
}

@test "filesystem_adapter_lock_release_取得したlockの場合_持ち主の印ごと消してlockを残さないこと" {
	# Arrange
	local lock_dir="$BATS_TEST_TMPDIR/run/execution-spec.lock"
	mkdir -p "$BATS_TEST_TMPDIR/run"
	filesystem_adapter_lock_acquire "$lock_dir"
	[ -f "$lock_dir/owner" ]

	# Act
	filesystem_adapter_lock_release "$lock_dir"

	# Assert
	[ ! -e "$lock_dir" ]
}

@test "filesystem_adapter_lock_acquire_2つを同時に取りにいくことを繰り返した場合_同時に取得できるのは常に1つだけであること" {
	# Arrange(実装の違う mkdir でも成り立つことを、実際の競合で確かめる。時間は測らない)
	command mkdir -p "$BATS_TEST_TMPDIR/race"
	local i both=0

	# Act
	for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
		(filesystem_adapter_lock_acquire "$BATS_TEST_TMPDIR/race/l$i" && echo got >>"$BATS_TEST_TMPDIR/race/got$i") &
		(filesystem_adapter_lock_acquire "$BATS_TEST_TMPDIR/race/l$i" && echo got >>"$BATS_TEST_TMPDIR/race/got$i") &
		wait
		[ "$(grep -c got "$BATS_TEST_TMPDIR/race/got$i")" -eq 1 ] || both=$((both + 1))
	done

	# Assert
	[ "$both" -eq 0 ]
}

@test "filesystem_adapter_lock_acquire_lockは作れるが持ち主の印を置けない場合_空のlockを残さず作れないを返すこと" {
	# Arrange(作ったディレクトリに書き込めない umask)
	mkdir -p "$BATS_TEST_TMPDIR/run"
	local lock_dir="$BATS_TEST_TMPDIR/run/execution-spec.lock" status=0

	# Act
	(
		umask 0222
		filesystem_adapter_lock_acquire "$lock_dir"
	) || status=$?

	# Assert
	[ "$status" -eq "$FILESYSTEM_ADAPTER_LOCK_UNAVAILABLE" ]
	[ ! -e "$lock_dir" ]
}
