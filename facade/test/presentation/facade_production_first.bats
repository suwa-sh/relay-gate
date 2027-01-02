#!/usr/bin/env bats
# bin/facade.sh の「本番を優先する動き方」の単体テスト(渡された run_id、--only、停止、中継)。
# 出典: cli-command-contract.yaml commands の facade.sh / shared_rules の verification_worker・stop_processing・result_settlement。
# runner はスタブか標準の slot runner。relay-gate.sh とつないだ動きは UC BDD で確かめる。

bats_require_minimum_version 1.5.0

RUN_ID=20260830T113000-JOB001-3f9a1c2e

setup() {
	HOME_DIR="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
	FACADE="$HOME_DIR/bin/facade.sh"
	export RELAY_GATE_CONFIG_DIR="$BATS_TEST_TMPDIR/config" RELAY_GATE_ARTIFACT_ROOT="$BATS_TEST_TMPDIR/artifacts" RELAY_GATE_LOG_DIR="$BATS_TEST_TMPDIR/logs"
	mkdir -p "$RELAY_GATE_CONFIG_DIR" "$RELAY_GATE_ARTIFACT_ROOT"
	BLUE="$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID/blue"
	GREEN="$RELAY_GATE_ARTIFACT_ROOT/facade/$RUN_ID/green"
	unset RELAY_GATE_LAUNCHER RELAY_GATE_VERIFICATION
}

# スタブの runner。role ディレクトリは $dir
write_stub() {
	local file="$BATS_TEST_TMPDIR/$1.sh"
	shift
	printf '%s\n' '#!/usr/bin/env bash' '[ "${1:-}" != --help ] || { echo runner-if-version=1; exit 0; }' \
		'dir="$RELAY_GATE_ARTIFACT_ROOT/facade/$2/$6"' 'echo "$*" >>"$0.invoked"' 'echo x >"$dir/started-at.txt"' "$@" >"$file"
	chmod +x "$file"
}

FINISH=': >"$dir/stdout.log"; : >"$dir/stderr.log"; echo 0 >"$dir/exitcode.txt"'

write_flags() {
	printf '%s\n' BLUE_MODE=foreground BLUE_IMPL=v1 "BLUE_RUNNER=$BATS_TEST_TMPDIR/blue.sh" "GREEN_MODE=${1:-background}" \
		GREEN_IMPL=v2 "GREEN_RUNNER=$BATS_TEST_TMPDIR/green.sh" RAPID_CROSSCHECK_MODE=off >"$RELAY_GATE_CONFIG_DIR/feature-flag.env"
}

wait_file() {
	local i
	for ((i = 0; i < 100; i++)); do
		[ -e "$1" ] && return 0
		sleep 0.1
	done
	return 1
}

@test "facade_sh_onlyがforegroundの場合_渡されたrun_idで本番だけを動かし検証を起動しないこと" {
	write_stub blue "$FINISH"
	write_stub green "$FINISH"
	write_flags
	run "$FACADE" --run-id "$RUN_ID" --only foreground JOB001
	[ "$status" -eq 0 ]
	[ -e "$BLUE/exitcode.txt" ]
	sleep 0.5
	[ ! -e "$BATS_TEST_TMPDIR/green.sh.invoked" ]
}

@test "facade_sh_onlyがbackgroundで本番が始まらなかった場合_検証を始めず理由を残すこと" {
	write_stub blue "$FINISH"
	write_stub green "$FINISH"
	write_flags
	mkdir -p "$BLUE"
	echo 2 >"$BLUE/exitcode.txt"
	run "$FACADE" --run-id "$RUN_ID" --only background JOB001
	[ "$status" -eq 0 ]
	[ -z "$output" ]
	[ "$(cat "$GREEN/skipped.txt")" = "reason=foreground-not-started" ]
	[ ! -e "$BATS_TEST_TMPDIR/blue.sh.invoked" ]
	[ ! -e "$BATS_TEST_TMPDIR/green.sh.invoked" ]
}

@test "facade_sh_onlyとrun_idの値が不正な場合_終了コード2で何も起動しないこと" {
	write_stub blue "$FINISH"
	write_stub green "$FINISH"
	write_flags
	run "$FACADE" --only background JOB001
	[ "$status" -eq 2 ]
	[ "$output" = "error: option required option=--run-id" ]
	run "$FACADE" --only both JOB001
	[ "$status" -eq 2 ]
	[ "$output" = "error: invalid value option=--only value=both" ]
	run "$FACADE" --run-id ../x JOB001
	[ "$status" -eq 2 ]
	[ "$output" = "error: invalid value option=--run-id value=../x" ]
	run "$FACADE" --run-id "$RUN_ID" JOB002
	[ "$status" -eq 2 ]
	[ ! -e "$BATS_TEST_TMPDIR/blue.sh.invoked" ]
}

@test "facade_sh_検証側だけの設定に違反がある場合_本番の出力に何も足さず検証を行わない理由を残すこと" {
	write_stub blue 'printf out >"$dir/stdout.log"; : >"$dir/stderr.log"; echo 3 >"$dir/exitcode.txt"; exit 3'
	write_flags
	run "$FACADE" --run-id "$RUN_ID" JOB001
	[ "$status" -eq 3 ]
	[ "$output" = out ]
	wait_file "$GREEN/skipped.txt"
	[ "$(cat "$GREEN/skipped.txt")" = "reason=config" ]
}

@test "facade_sh_出力に0x00と0xFFを含む場合_変換せずに流すこと" {
	write_stub blue 'printf "a\0\377\r\nb" >"$dir/stdout.log"; printf "\377\0" >"$dir/stderr.log"; echo 0 >"$dir/exitcode.txt"'
	write_flags off
	"$FACADE" --run-id "$RUN_ID" JOB001 >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err"
	cmp "$BATS_TEST_TMPDIR/out" "$BLUE/stdout.log"
	cmp "$BATS_TEST_TMPDIR/err" "$BLUE/stderr.log"
}

@test "facade_sh_標準出力の受け取り手が閉じている場合_本番の終了コードを返すこと" {
	write_stub blue 'printf "%070000d" 0 >"$dir/stdout.log"; : >"$dir/stderr.log"; echo 3 >"$dir/exitcode.txt"; exit 3'
	write_flags off
	{
		"$FACADE" --run-id "$RUN_ID" JOB001 2>/dev/null || echo "$?" >"$BATS_TEST_TMPDIR/status"
	} | true
	wait_file "$BATS_TEST_TMPDIR/status"
	[ "$(cat "$BATS_TEST_TMPDIR/status")" = 3 ]
}

@test "facade_sh_記録なしの実行中にTERMを受けた場合_実装を止めて6で終わること" {
	# Arrange
	[ "$(id -u)" -ne 0 ] || skip "root can write anywhere"
	mkdir "$BATS_TEST_TMPDIR/work"
	printf '%s\n' '#!/usr/bin/env bash' 'echo "$$" >"$0.pid"' 'while :; do sleep 0.1; done' >"$BATS_TEST_TMPDIR/impl.sh"
	chmod +x "$BATS_TEST_TMPDIR/impl.sh"
	write_flags off
	sed -i "s|^BLUE_RUNNER=.*|BLUE_RUNNER=$HOME_DIR/runners/standard-runner.sh|" "$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	printf 'job_id,work_dir,script,fixed_params,hang_detect_limit_minutes\nJOB001,%s,%s,[],60\n' "$BATS_TEST_TMPDIR/work" "$BATS_TEST_TMPDIR/impl.sh" \
		>"$RELAY_GATE_CONFIG_DIR/blue-job-map.csv"
	chmod 555 "$RELAY_GATE_ARTIFACT_ROOT"
	# Act
	"$FACADE" JOB001 >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err" &
	local facade=$! status=0
	wait_file "$BATS_TEST_TMPDIR/impl.sh.pid"
	sleep 0.2
	kill -TERM "$facade"
	wait "$facade" || status=$?
	chmod 755 "$RELAY_GATE_ARTIFACT_ROOT"
	# Assert
	[ "$status" -eq 6 ]
	[[ "$(tail -n 1 "$BATS_TEST_TMPDIR/err")" == "relay-gate: status=aborted "* ]]
	run ! kill -0 "$(cat "$BATS_TEST_TMPDIR/impl.sh.pid")"
}

@test "facade_sh_速報が有効で標準出力を閉じた場合_検証の受け持ちの終了後もRUNNINGであること" {
	write_stub blue 'timeout 15 bash -c '\''until [ -e "$RELAY_TEST_STDOUT_CLOSED" ] && grep -q "from=STARTED to=RUNNING" "$RELAY_GATE_LOG_DIR/facade.sh.log" 2>/dev/null; do sleep 0.1; done'\'' || exit 99' \
		'printf out >"$dir/stdout.log"; printf err >"$dir/stderr.log"; echo 3 >"$dir/exitcode.txt"; exit 3'
	write_flags off
	printf '#!/usr/bin/env bash\nexit 0\n' >"$BATS_TEST_TMPDIR/notice.sh"
	chmod +x "$BATS_TEST_TMPDIR/notice.sh"
	sed -i 's/RAPID_CROSSCHECK_MODE=off/RAPID_CROSSCHECK_MODE=background/' "$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	printf '%s\n' "RAPID_CROSSCHECK_RUNNER=$BATS_TEST_TMPDIR/notice.sh" "RAPID_CROSSCHECK_WORKER=$BATS_TEST_TMPDIR/notice.sh" \
		>>"$RELAY_GATE_CONFIG_DIR/feature-flag.env"
	echo 'RAPID_DB_CONN_REF=mgmt-db' >"$RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env"

	node - "$HOME_DIR" "$FACADE" "$RUN_ID" "$BATS_TEST_TMPDIR" <<'JS'
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { spawnSync } = require('node:child_process');
const [home, facade, runId, tmp] = process.argv.slice(2);
const pg = require(home + '/features/steps/support/temp-postgres');
const verification = require(home + '/features/steps/support/verification');

try {
  const db = pg.createDatabase();
  verification.installStatusHistory(db);
  const serviceFile = tmp + '/pg_service.conf';
  pg.writeServiceFile(serviceFile, 'mgmt-db', db);
  const result = spawnSync('bash', ['-o', 'pipefail', '-c', '"$@" | { exec 0<&-; : >"$RELAY_TEST_STDOUT_CLOSED"; }', '_', facade, '--run-id', runId, 'JOB001'], {
    encoding: 'utf8',
    env: { ...process.env, PGSERVICEFILE: serviceFile, RELAY_TEST_STDOUT_CLOSED: tmp + '/stdout-closed' },
    timeout: 30000,
  });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 3, result.stderr);
  assert.equal(result.stderr, 'err');

  verification.waitVerification(process.env.RELAY_GATE_ARTIFACT_ROOT, runId);
  const log = fs.readFileSync(process.env.RELAY_GATE_LOG_DIR + '/facade.sh.log', 'utf8');
  assert.ok(log.includes(`ERROR relay failed run_id=${runId} role=blue file=stdout.log`), log);
  assert.deepEqual(pg.query(db, 'SELECT status, completed_at IS NULL FROM parallel_runs'), ['RUNNING|t']);
  assert.deepEqual(verification.statusHistory(db, runId), ['STARTED', 'RUNNING']);
} finally {
  pg.stopTempPostgres();
}
JS
}

# 下の 2 件は、facade が待ち始めてから runner を消す(待つ前に消えると、bash 自身の知らせが標準エラーに混ざることがある。main にもある現象)
@test "facade_sh_終了の記録だけを残してrunnerが消えログの片方が無い場合_空で補わず2行を出して6で終わること" {
	local missing
	for missing in stdout.log stderr.log; do
		rm -rf "${BLUE%/blue}"
		write_stub blue 'echo processed >"$dir/stdout.log.tmp"; echo noted >"$dir/stderr.log.tmp"' "rm \"\$dir/$missing.tmp\"" \
			'echo 0 >"$dir/impl-exitcode.txt"' 'sleep 0.5; kill -KILL $$'
		write_flags off
		run --separate-stderr "$FACADE" --run-id "$RUN_ID" JOB001
		[ "$status" -eq 6 ]
		[ -z "$output" ]
		[ "${stderr_lines[0]}" = "error: foreground runner result incomplete run_id=$RUN_ID role=blue" ]
		[ "${stderr_lines[1]}" = "artifact_dir: $BLUE" ]
		[ ! -e "$BLUE/exitcode.txt" ]
		[ ! -e "$BLUE/$missing" ]
	done
}

@test "facade_sh_終了の記録と両方の一時ログを残してrunnerが消えた場合_出力と終了コードを復旧して返すこと" {
	write_stub blue 'echo processed >"$dir/stdout.log.tmp"; echo noted >"$dir/stderr.log.tmp"' 'echo 3 >"$dir/impl-exitcode.txt"' 'sleep 0.5; kill -KILL $$'
	write_flags off
	run --separate-stderr "$FACADE" --run-id "$RUN_ID" JOB001
	[ "$status" -eq 3 ]
	[ "$output" = processed ]
	[ "$stderr" = noted ]
}
