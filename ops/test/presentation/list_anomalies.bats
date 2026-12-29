#!/usr/bin/env bats
bats_require_minimum_version 1.5.0
# list-anomalies.sh の統合テスト(実プロセス・実ファイル)。
# 出典: UC「片付いていない異常を一覧で見る」tier-ops.md、cli-command-contract.yaml commands[list-anomalies.sh]
# SSH 先の確認は features/list-unsettled-anomalies.feature が受け持つ。

setup() {
	LIST="$BATS_TEST_DIRNAME/../../bin/list-anomalies.sh"
	export RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/var"
	RUN=20260830T113000-JOB001-3f9a1c2e
	MARKS="$RELAY_GATE_ARTIFACT_ROOT/hang-detector-notified"
	RUN_DIR="$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN"
	mkdir -p "$MARKS" "$RUN_DIR/blue"
	echo 2026-08-30T12:00:00 >"$RELAY_GATE_ARTIFACT_ROOT/hang-detector-last-run.txt"
	export TZ=UTC RELAY_GATE_NOW=2026-08-30T12:00:00Z
}

# 引数: file_name content(改行は足す) time
mark() {
	echo "$2" >"$MARKS/$1"
	touch -d "${3:-2026-08-30T11:40:00Z}" "$MARKS/$1"
}

# 手元で動かす role の execution-spec.json
# 引数: role mode
local_spec() {
	printf '{"run_id":"%s","slots":{"%s":{"mode":"%s","host":null,"user":null}}}' "$RUN" "$1" "$2" >"$RUN_DIR/execution-spec.json"
}

# 3 行目の列(1 から)
cell() { sed -n 3p <<<"$output" | cut -f"$1"; }

@test "list-anomalies_引数の不正の場合_終了コード2で理由を1行出すこと" {
	local case
	for case in "--limit|error: option required option=--limit" "--limit x|error: invalid value option=--limit value=x" \
		"--limit -1|error: invalid value option=--limit value=-1" "--limit 01|error: invalid value option=--limit value=01" \
		"--foo|error: unknown option option=--foo" "foo|error: unexpected argument value=foo"; do
		# shellcheck disable=SC2086
		run "$LIST" ${case%%|*}
		[ "$status" -eq 2 ]
		[ "$output" = "${case#*|}" ]
	done
	RELAY_GATE_NOW=broken run "$LIST"
	[ "$status" -eq 2 ]
	[ "$output" = "error: invalid value env=RELAY_GATE_NOW value=broken" ]
}

@test "list-anomalies_--helpの場合_使い方を出して終了コード0であること" {
	run "$LIST" --help
	[ "$status" -eq 0 ]
	[ "${lines[0]}" = "usage: list-anomalies.sh [--all] [--limit N] [--help]" ]
}

@test "list-anomalies_手元で消えた実行の場合_記録の終了コードと次の確認先を1行で出すこと" {
	local_spec blue foreground
	echo blue >"$RUN_DIR/running.lock"
	echo 4 >"$RUN_DIR/blue/impl-exitcode.txt"
	mark "$RUN.foreground.run-vanished" NOTIFIED
	run "$LIST"
	[ "$status" -eq 0 ]
	[ "${lines[0]}" = "last_patrol_at=2026-08-30T12:00:00" ]
	[ "${lines[1]}" = $'kind\tlevel\trun_id\trole\tjob_id\tdetected_at\tprocess\texit_code\trerun\tnext' ]
	[ "${lines[2]}" = $'run-vanished\terror\t'"$RUN"$'\tblue\tJOB001\t2026-08-30T11:40:00\tstopped\t4\tcheck\tlocalhost' ]
	[ "${#lines[@]}" -eq 3 ]
}

@test "list-anomalies_手元の本番がまだ動いている場合_runningとwaitであること" {
	local_spec blue foreground
	echo blue >"$RUN_DIR/running.lock"
	mark "$RUN.foreground.receiver-lost" NOTIFIED
	exec 8>>"$RUN_DIR/running.lock"
	flock -n -x 8
	run "$LIST"
	exec 8>&-
	[ "$(cell 7-10)" = $'running\t-\twait\twait' ]
	run "$LIST"
	[ "$(cell 7-10)" = $'stopped\tunknown\tcheck\t'"$RUN_DIR/blue" ]
}

@test "list-anomalies_running.lockが無い場合_foregroundのroleをexecution-spec.jsonで決めること" {
	local_spec green foreground
	mark "$RUN.foreground.result-unknown" NOTIFIED
	run "$LIST"
	[ "$(cell 4)" = green ]
	rm "$RUN_DIR/execution-spec.json"
	run "$LIST"
	[ "$(cell 4,7-10)" = $'-\tunknown\tunknown\tcheck\t-' ]
}

@test "list-anomalies_中止した実行の場合_既定では出ず--allではstoppedと-であること" {
	local_spec blue foreground
	echo blue >"$RUN_DIR/running.lock"
	echo stop-unconfirmed >"$RUN_DIR/blue/outcome.txt"
	echo 6 >"$RUN_DIR/blue/exitcode.txt"
	echo 2026-08-30T11:50:00Z >"$RUN_DIR/blue/aborted.txt"
	mark "$RUN.foreground.stop-unconfirmed" NOTIFIED
	run "$LIST"
	[ "${#lines[@]}" -eq 2 ]
	run "$LIST" --all
	[ "$(cell 7-8)" = $'stopped\t-' ]
}

@test "list-anomalies_不正な印がある場合_飛ばして残りを出し終了コード6であること" {
	mark "$RUN.green" MONITORING
	mkdir "$MARKS/$RUN.run.compare-missing"
	mark management-db NOTIFIED
	run --separate-stderr "$LIST"
	[ "$status" -eq 6 ]
	[ "$(cell 1-5)" = $'management-db-unavailable\twarning\t-\t-\t-' ]
	[ "$stderr" = "error: notified mark invalid run_id=$RUN role=green path: $MARKS/$RUN.green
error: notified mark invalid run_id=$RUN role=- path: $MARKS/$RUN.run.compare-missing" ]
}

@test "list-anomalies_--limitの場合_並べ替えた後の先頭から出すこと" {
	mark "20260830T100000-JOB002-00000001.run.compare-missing" NOTIFIED 2026-08-30T10:00:00Z
	mark "20260830T100000-JOB003-00000002.foreground.run-vanished" NOTIFIED 2026-08-30T10:30:00Z
	mark "20260830T100000-JOB004-00000003.foreground.run-vanished" NOTIFIED 2026-08-30T10:30:00Z
	run "$LIST" --limit 2
	[ "$status" -eq 0 ]
	[ "${#lines[@]}" -eq 4 ]
	[ "$(cut -f5 <<<"$output" | tail -n 2 | tr '\n' ' ')" = "JOB003 JOB004 " ]
}

@test "list-anomalies_印の置き場を読めない場合_終了コード6で一覧を出さないこと" {
	chmod 000 "$MARKS"
	run "$LIST"
	chmod 755 "$MARKS"
	[ "$status" -eq 6 ]
	[ "$output" = "error: artifact root is not readable path: $MARKS" ]
}

@test "list-anomalies_成果物を読む場合_置き場を変えないこと" {
	local_spec blue foreground
	echo blue >"$RUN_DIR/running.lock"
	mark "$RUN.foreground.run-vanished" NOTIFIED
	local before
	before="$(cd "$RELAY_GATE_ARTIFACT_ROOT" && find . -printf '%p %T@\n' | sort)"
	run "$LIST"
	[ "$status" -eq 0 ]
	[ "$(cd "$RELAY_GATE_ARTIFACT_ROOT" && find . -printf '%p %T@\n' | sort)" = "$before" ]
}
