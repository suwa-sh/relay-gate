#!/usr/bin/env bats
# shellcheck disable=SC2012,SC2034,SC2329  # inode は ls -di で読む / 上限と差し込み口は source した関数が読む
# UC 43850d68 × tier-facade: repository 層 ExecutionSpecRepository の残留 lock の回収の単体テスト。
# 仕様: tier-facade.md「UC ロジック」(書き込み手順 1: mtime が 60 秒より古い lock は残留とみなして強制取得する /
#       冪等性: blue と green が同時に保存しても lock により逐次化され両節が揃う。他 slot の節は変えない)。
# 回収は <lock>.reclaim のガードで直列化し、ガードを持ってから古さを確かめ直す(前提)。
# 「古さを観測した時点と削除する時点の間に lock が別の runner の新しいものへ入れ替わる」順序を、
# 差し込み口 execution_spec_repo_before_reclaim を差し替えて決定論的に作る(プロセスの停止による順序制御はしない)。
# 残留 lock の経過秒数は RELAY_GATE_NOW で現在時刻を固定して作る。時間を確かめるテスト、大きな入力のテストは書かない。
# 書くのは BATS_TEST_TMPDIR だけ。

bats_require_minimum_version 1.5.0

RUN_ID="20260830T113000-JOB001-3f9a1c2e"

setup() {
	# shellcheck source=/dev/null
	source "$BATS_TEST_DIRNAME/../../src/usecase/runner_spec.sh"
	export RELAY_GATE_NOW="2026-08-30T11:30:00Z"
	RUN_DIR="$BATS_TEST_TMPDIR/artifacts/facade/$RUN_ID"
	SPEC_FILE="$RUN_DIR/execution-spec.json"
	LOCK_DIR="$RUN_DIR/execution-spec.lock"
	mkdir -p "$RUN_DIR"
	# 前回の runner が落ちて残した lock(現在時刻の 120 秒前の mtime)
	mkdir "$LOCK_DIR"
	TZ=UTC touch -t 202608301128.00 "$LOCK_DIR"
	SWAPPED=""
}

teardown() {
	unset RELAY_GATE_NOW
}

# role の節(execution_spec_slot_json の結果)を SLOT_JSON に載せる
make_slot_json() {
	local role="$1" mode="$2"
	execution_spec_slot_json "$role" "$mode" "host-$role-01" batch "/opt/$role/job001.sh" "/var/$role/work" 60 \
		"ssh-key-$role" map-v3 "$role-1.0.0" "$RELAY_GATE_NOW"
	SLOT_JSON="$EXECUTION_SPEC_SLOT_JSON"
}

# 別の runner が残留 lock を先に回収して新しい lock を取った状態にする(最初の 1 回だけ)。
# 新しい lock の mtime は実際の現在時刻で、固定した現在時刻より新しいため残留ではない
swap_to_fresh_lock() {
	[ -z "$SWAPPED" ] || return 0
	SWAPPED=1
	rmdir "$1"
	mkdir "$1"
	ls -di "$1" | awk '{print $1}' >"$BATS_TEST_TMPDIR/swapped-inode"
}

@test "execution_spec_repo_lock_古さを観測した後にlockが別のrunnerの新しいlockへ入れ替わった場合_そのlockを消さず回収しないこと" {
	# Arrange
	execution_spec_repo_before_reclaim() { swap_to_fresh_lock "$1"; }
	EXECUTION_SPEC_LOCK_MAX_ATTEMPTS=1

	# Act
	local status=0
	execution_spec_repo_lock "$LOCK_DIR" || status=$?

	# Assert(取得せず、入れ替わった lock はそのまま残り、ガードも残らない)
	[ "$status" -eq 1 ]
	[ -z "$EXECUTION_SPEC_REPO_RECLAIMED_AGE" ]
	[ "$(ls -di "$LOCK_DIR" | awk '{print $1}')" = "$(cat "$BATS_TEST_TMPDIR/swapped-inode")" ]
	[ ! -e "$LOCK_DIR.reclaim" ]
}

@test "save_slot_spec_once_古さの観測の後に別のrunnerが回収して保存中の場合_その解放を待って追加し両方の節が残ること" {
	# Arrange(green の runner が残留 lock を回収して取り、ファイルが無い時点の内容に green の節を足した文書を、少し後に公開して解放する)
	make_slot_json green background
	execution_spec_new_document "$RUN_ID" JOB001 off
	execution_spec_scan "$EXECUTION_SPEC_DOCUMENT" "$RUN_ID"
	execution_spec_append_slot "$EXECUTION_SPEC_DOCUMENT" "$SLOT_JSON"
	GREEN_SNAPSHOT="$EXECUTION_SPEC_DOCUMENT"
	execution_spec_repo_before_reclaim() {
		[ -z "$SWAPPED" ] || return 0
		swap_to_fresh_lock "$1"
		(
			sleep 1
			printf '%s\n' "$GREEN_SNAPSHOT" >"$SPEC_FILE"
			rmdir "$1"
		) &
		printf '%s\n' "$!" >"$BATS_TEST_TMPDIR/green-pid"
	}
	make_slot_json blue foreground
	execution_spec_new_document "$RUN_ID" JOB001 off

	# Act(blue の runner の保存)
	local status=0
	save_slot_spec_once "$RUN_DIR" "$RUN_ID" blue "$SLOT_JSON" "$EXECUTION_SPEC_DOCUMENT" || status=$?
	wait "$(cat "$BATS_TEST_TMPDIR/green-pid")" || true

	# Assert(green の公開で blue の節が消えず、両方の節が揃う。lock とガードは残らない)
	[ "$status" -eq "$EXECUTION_SPEC_REPO_SAVED" ]
	[ -z "$EXECUTION_SPEC_REPO_RECLAIMED_AGE" ]
	[ "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(sorted(d["slots"]))' "$SPEC_FILE")" = "['blue', 'green']" ]
	[ ! -e "$LOCK_DIR" ]
	[ ! -e "$LOCK_DIR.reclaim" ]
}

@test "execution_spec_repo_lock_回収のガードを別のrunnerが持っている場合_回収せず通常の再試行の上限で失敗すること" {
	# Arrange
	mkdir "$LOCK_DIR.reclaim"
	EXECUTION_SPEC_LOCK_MAX_ATTEMPTS=1

	# Act
	local status=0
	execution_spec_repo_lock "$LOCK_DIR" || status=$?

	# Assert(残留 lock も他の runner のガードも消さない)
	[ "$status" -eq 1 ]
	[ -z "$EXECUTION_SPEC_REPO_RECLAIMED_AGE" ]
	[ -d "$LOCK_DIR" ]
	[ -d "$LOCK_DIR.reclaim" ]
}

@test "execution_spec_repo_lock_残留lockを回収した場合_経過秒数を返しガードを残さないこと" {
	# Act
	local status=0
	execution_spec_repo_lock "$LOCK_DIR" || status=$?

	# Assert
	[ "$status" -eq 0 ]
	[ "$EXECUTION_SPEC_REPO_RECLAIMED_AGE" = "120" ]
	[ -d "$LOCK_DIR" ]
	[ ! -e "$LOCK_DIR.reclaim" ]
}

@test "execution_spec_repo_lock_回収のガードが60秒より古く残っている場合_ガードを片付けて残留lockを回収しガードを残さないこと" {
	# Arrange(ガードを持った runner が落ちて残したガード。現在時刻の 90 秒前の mtime)
	mkdir "$LOCK_DIR.reclaim"
	TZ=UTC touch -t 202608301128.30 "$LOCK_DIR.reclaim"

	# Act
	local status=0
	execution_spec_repo_lock "$LOCK_DIR" || status=$?

	# Assert
	[ "$status" -eq 0 ]
	[ "$EXECUTION_SPEC_REPO_GUARD_RECLAIMED_AGE" = "90" ]
	[ "$EXECUTION_SPEC_REPO_RECLAIMED_AGE" = "120" ]
	[ -d "$LOCK_DIR" ]
	[ ! -e "$LOCK_DIR.reclaim" ]
}

@test "execution_spec_repo_lock_回収のガードが60秒以内の場合_ガードを消さず回収しないこと" {
	# Arrange(別の runner が回収中のガード。現在時刻の 30 秒前の mtime)
	mkdir "$LOCK_DIR.reclaim"
	TZ=UTC touch -t 202608301129.30 "$LOCK_DIR.reclaim"
	EXECUTION_SPEC_LOCK_MAX_ATTEMPTS=1

	# Act
	local status=0
	execution_spec_repo_lock "$LOCK_DIR" || status=$?

	# Assert
	[ "$status" -eq 1 ]
	[ -z "$EXECUTION_SPEC_REPO_GUARD_RECLAIMED_AGE" ]
	[ -z "$EXECUTION_SPEC_REPO_RECLAIMED_AGE" ]
	[ -d "$LOCK_DIR" ]
	[ -d "$LOCK_DIR.reclaim" ]
}
