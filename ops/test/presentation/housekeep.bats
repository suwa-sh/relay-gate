#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
# housekeep.sh の統合テスト(実プロセス・実ファイル)。features の Scenario に無い境目だけを見る。
# 管理 DB の応答の境目(日時の無い行・削除の失敗)は psql の代わりを置いて作る。実際の管理 DB での削除は tier BDD が見る。
# 出典: cli-command-contract.yaml commands[housekeep.sh]・shared_rules.housekeep_rules・config_files の housekeep.env

setup() {
	HOUSEKEEP="$BATS_TEST_DIRNAME/../../bin/housekeep.sh"
	export RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/var" RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR/config" RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/log"
	export TZ=UTC RELAY_GATE_NOW=2026-11-28T12:00:00Z
	RUN=20260601T100000-JOB001-3f9a1c2e
	RUN_DIR="$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN"
	MARKS="$RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified"
	mkdir -p "$RUN_DIR/blue" "$RUN_DIR/green" "$MARKS" "$RELAY_GATE_CONFIG_DIR" "$BATS_TEST_TMPDIR/bin"
	echo RAPID_CROSSCHECK_MODE=off >"$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	: >"$RELAY_GATE_CONFIG_DIR/housekeep.env"
	printf '{"run_id":"%s","parent_run_id":null,"rapid_crosscheck_mode":"off","slots":{"blue":{"mode":"foreground"},"green":{"mode":"background"}}}' \
		"$RUN" >"$RUN_DIR/execution-spec.json"
	old "$RUN_DIR/blue/exitcode.txt" "$RUN_DIR/green/exitcode.txt"
}

teardown() {
	chmod -R u+rwX "$BATS_TEST_TMPDIR"
}

# 保持日数を過ぎた日時のファイルを置く
old() {
	touch -d 2026-06-01T10:30:00Z "$@"
}

# 引数: 期待する終了コード 期待する標準エラーの行...
assert_housekeep() {
	local expected="$1"
	shift
	run --separate-stderr "$HOUSEKEEP"
	[ "$status" -eq "$expected" ] && [ "$stderr" = "$([ $# -eq 0 ] || printf '%s\n' "$@")" ] || {
		echo "status=$status" "$output" "$stderr"
		return 1
	}
}

NOT_CONFIGURED="warn: management db is not configured; database rows are not deleted (HOUSEKEEP_DB_CONN_REF not set)"

# 管理 DB の代わり。引数: parallel_runs の行 slot_executions の行(複数行可) DELETE の終了コード
fake_db() {
	echo HOUSEKEEP_DB_CONN_REF=ref >"$RELAY_GATE_CONFIG_DIR/housekeep.env"
	printf '%s\n' "$1" >"$BATS_TEST_TMPDIR/runs"
	printf '%s\n' "$2" >"$BATS_TEST_TMPDIR/slots"
	cat >"$BATS_TEST_TMPDIR/bin/psql" <<-STUB
		#!/bin/bash
		sql="\$(cat)"
		case "\$sql" in
		  *DELETE*) echo "\$sql" >>"$BATS_TEST_TMPDIR/deletes"; exit $3 ;;
		  *"FROM parallel_runs"*) cat "$BATS_TEST_TMPDIR/runs" ;;
		  *"FROM slot_executions"*) cat "$BATS_TEST_TMPDIR/slots" ;;
		esac
	STUB
	chmod 755 "$BATS_TEST_TMPDIR/bin/psql"
	export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

@test "起動引数_知らないオプションと余分な引数の場合_2で何も消さないこと" {
	run --separate-stderr "$HOUSEKEEP" --days=1
	[ "$status" -eq 2 ]
	[ "$stderr" = "error: unknown option option=--days=1" ]
	run --separate-stderr "$HOUSEKEEP" 30
	[ "$status" -eq 2 ]
	[ "$stderr" = "error: unexpected argument value=30" ]
	[ -d "$RUN_DIR" ]
}

@test "起動引数_helpの場合_使い方を出して0で何も消さないこと" {
	run --separate-stderr "$HOUSEKEEP" --help
	[ "$status" -eq 0 ]
	[[ "${lines[0]}" == "usage: housekeep.sh "* ]]
	[ -d "$RUN_DIR" ]
}

@test "置き場_作れない場合_errorを出して6で何も消さないこと" {
	: >"$RELAY_GATE_ARTIFACT_ROOT/housekeep-pending"
	assert_housekeep 6 "error: pending dir create failed path: $RELAY_GATE_ARTIFACT_ROOT/housekeep-pending"
	[ "${#lines[@]}" -eq 8 ]
	[ -d "$RUN_DIR" ]
}

@test "走査_facadeを読めない場合_errorを出して6であること" {
	chmod 000 "$RELAY_GATE_ARTIFACT_ROOT/facade"
	assert_housekeep 6 "$NOT_CONFIGURED" "error: artifact root is not readable path: $RELAY_GATE_ARTIFACT_ROOT/facade"
}

@test "走査_印の置き場を読めない場合_errorを出して実行の削除は続けること" {
	chmod 000 "$MARKS"
	assert_housekeep 6 "$NOT_CONFIGURED" "error: notified mark dir is not readable path: $MARKS"
	[ ! -e "$RUN_DIR" ]
}

@test "成果物だけの判定_起動しなかったbackgroundの場合_foregroundの終わりで判定すること" {
	rm "${RUN_DIR:?}/green/exitcode.txt"
	: >"$RUN_DIR/green/skipped.txt"
	assert_housekeep 0 "$NOT_CONFIGURED"
	[ ! -e "$RUN_DIR" ]
}

@test "成果物だけの判定_foregroundにskippedだけがある場合_終わっていないこと" {
	rm "${RUN_DIR:?}/blue/exitcode.txt"
	: >"$RUN_DIR/blue/skipped.txt"
	assert_housekeep 0 "$NOT_CONFIGURED"
	[ -d "$RUN_DIR" ]
}

@test "削除_消した場合_実行ログに単位と件数を残すこと" {
	assert_housekeep 0 "$NOT_CONFIGURED"
	grep -q " INFO housekeep started retention_days=90 cutoff=2026-08-30T12:00:00 db=not_configured$" "$RELAY_GATE_LOG_DIR/housekeep.sh.log"
	grep -q "^housekeep.sh $RUN .* INFO run deleted root_run_id=$RUN latest_completed_at=2026-06-01T10:30:00$" "$RELAY_GATE_LOG_DIR/housekeep.sh.log"
	grep -q " INFO housekeep finished purged_pending_entries=0 deleted_run_units=1 deleted_runs=1 " "$RELAY_GATE_LOG_DIR/housekeep.sh.log"
}

@test "保持日数_最大の値の場合_管理DBに日時を渡さず0で何も消さないこと" {
	fake_db "$RUN|-|COMPLETED|2026-06-01T10:30:00" "$RUN|blue|foreground|SUCCEEDED 2026-06-01T10:30:00" 1
	echo HOUSEKEEP_RETENTION_DAYS=999999999 >>"$RELAY_GATE_CONFIG_DIR/housekeep.env"
	assert_housekeep 0
	[ "${lines[7]}" = kept_units=1 ]
	[ -d "$RUN_DIR" ]
}

@test "管理DBの行の判定_終端なのに日時が無い場合_warnを出して残すこと" {
	fake_db "$RUN|-|COMPLETED|2026-06-01T10:30:00" "$RUN|blue|foreground|SUCCEEDED -" 0
	assert_housekeep 0 "warn: run kept completed_at missing run_id=$RUN table=slot_executions"
	[ -d "$RUN_DIR" ]
	[ ! -e "$BATS_TEST_TMPDIR/deletes" ]
}

@test "管理DBの行の判定_run_idの形が違う行の場合_扱わないこと" {
	fake_db "../../etc|-|COMPLETED|2026-06-01T10:30:00" "" 0
	assert_housekeep 0
	[ "${lines[3]}" = deleted_run_units=1 ]
	! grep -q "etc" "$RELAY_GATE_LOG_DIR/housekeep.sh.log" || false
}

@test "削除_途中で消えたforegroundで行の削除に失敗した場合_成果物と印が残ること" {
	rm "${RUN_DIR:?}/blue/exitcode.txt"
	old "$RUN_DIR/running.lock"
	: >"$MARKS/$RUN.foreground.run-vanished"
	fake_db "$RUN|-|RUNNING|-" "$RUN|blue|foreground|RUNNING -
$RUN|green|background|SUCCEEDED 2026-06-01T10:30:00" 1
	assert_housekeep 6 "error: management db delete failed run_ids=$RUN"
	[ -d "$RUN_DIR" ]
	[ -e "$MARKS/$RUN.foreground.run-vanished" ]
}
