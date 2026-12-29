// tier BDD(③)step definition。UC「速報クロスチェック runner へ完了通知を送信する」(uc_id=71e88789、tier-facade)。
// 標準の slot runner を、facade が渡すのと同じ環境変数で実プロセスとして起動する。実装は一時ディレクトリの本物のスクリプト(ローカル実行)、
// 送信先は受け取った引数を記録するスタブ。運用者の再実行だけは、本物の rapid-crosscheck-runner.sh を動かす。
// 仕様の例示のパス /opt/relay-gate/rapid-crosscheck-runner.sh は、一時ディレクトリの下に読み替える。
// World と Before / After は configure-feature-flags.steps.js、一時 PostgreSQL の停止は select-slot-mode-and-launch-runners.steps.js のもの。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const pg = require('./support/temp-postgres');

const RUN = '20260830T113000-JOB001-3f9a1c2e';
const RUNNER = path.resolve(__dirname, '../../runners/standard-runner.sh');
const CROSSCHECK_RUNNER = path.resolve(__dirname, '../../../rapid-crosscheck/bin/rapid-crosscheck-runner.sh');
const SPEC_NOTICE = '/opt/relay-gate/rapid-crosscheck-runner.sh';
const literal = (text) => new RegExp(`^${text.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&')}$`);

function prepare(world, { mode = 'background', role = 'green', noticeExit = 0 }) {
  const dir = path.join(world.workDir, 'notice');
  fs.mkdirSync(dir, { recursive: true });
  const script = path.join(dir, 'job001.sh');
  fs.writeFileSync(script, '#!/usr/bin/env bash\necho out\necho err >&2\nexit 0\n', { mode: 0o755 });
  const target = path.join(dir, 'rapid-crosscheck-runner.sh');
  // 送信の時点の成果物を控え、受け取った引数を 1 行に残す。出力は、どこにも混ざらないことを見るために出す
  fs.writeFileSync(target, [
    '#!/usr/bin/env bash', `cp -r "$RELAY_GATE_ARTIFACT_ROOT/facade/$3/${role}" "$0.before"`, 'printf "%s\\n" "$*" >>"$0.calls"',
    'echo notice-out', 'echo notice-err >&2', `exit ${noticeExit}`, '',
  ].join('\n'), { mode: 0o755 });
  fs.writeFileSync(path.join(world.configDir, `${role}-job-map.csv`),
    `job_id,work_dir,script,fixed_params,hang_detect_limit_minutes\nJOB001,${dir},${script},[],60\n`);
  fs.writeFileSync(path.join(world.configDir, 'rapid-crosscheck.env'), 'RAPID_DB_CONN_REF=relaygate-db\n');
  const artifactRoot = path.join(world.workDir, 'artifacts');
  world.notice = { mode, role, target, artifactRoot, roleDir: path.join(artifactRoot, 'facade', RUN, role), logDir: path.join(world.workDir, 'logs') };
  fs.mkdirSync(world.notice.roleDir, { recursive: true });
}

function publish(world) {
  const n = world.notice;
  const env = {
    PATH: process.env.PATH, TZ: 'UTC', RELAY_GATE_CONFIG_DIR: world.configDir, RELAY_GATE_ARTIFACT_ROOT: n.artifactRoot, RELAY_GATE_LOG_DIR: n.logDir,
    RAPID_CROSSCHECK_MODE: n.mode, [`${n.role.toUpperCase()}_IMPL`]: 'v1',
    // 管理 DB は使わない(つながらなくても、実行と通知は続く)
    PGSERVICEFILE: path.join(world.workDir, 'no-service.conf'),
  };
  if (n.mode !== 'off') {
    env.RAPID_CROSSCHECK_RUNNER = n.target;
  }
  const mode = n.role === 'blue' ? 'foreground' : 'background';
  const proc = spawnSync(RUNNER, ['--run-id', RUN, '--job-id', 'JOB001', '--role', n.role, '--mode', mode], { cwd: world.workDir, env, encoding: 'utf8' });
  world.result = { status: proc.status, stdout: proc.stdout, stderr: proc.stderr };
  assert.equal(proc.stdout + proc.stderr, '');
  assert.equal(fs.readFileSync(path.join(n.roleDir, 'exitcode.txt'), 'utf8'), '0\n');
}

function calls(world) {
  const file = `${world.notice.target}.calls`;
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8').split('\n').slice(0, -1) : [];
}

function log(world) {
  return fs.readFileSync(path.join(world.notice.logDir, 'standard-runner.sh.log'), 'utf8').split(world.notice.target).join(SPEC_NOTICE);
}

const files = (dir) => Object.fromEntries(['stdout.log', 'stderr.log', 'exitcode.txt'].map((name) => [name, fs.readFileSync(path.join(dir, name), 'utf8')]));
const EXPECTED = (role) => `${role}-completed --run-id ${RUN} --job-id JOB001 --exit-code 0`;

Given(literal(`環境変数 RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=${SPEC_NOTICE} で run_id=${RUN}, role=green, exitcode.txt=\`0\``), function () {
  prepare(this, {});
});

Given(literal(`環境変数 RAPID_CROSSCHECK_MODE=foreground RAPID_CROSSCHECK_RUNNER=${SPEC_NOTICE} で role=green, exitcode.txt=\`0\``), function () {
  prepare(this, { mode: 'foreground' });
});

Given(literal('環境変数 RAPID_CROSSCHECK_MODE=off(RAPID_CROSSCHECK_RUNNER は渡されない)で role=blue, exitcode.txt=`0`'), function () {
  prepare(this, { mode: 'off', role: 'blue' });
});

Given(literal(`環境変数 RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=${SPEC_NOTICE} で run_id=${RUN}, role=green`), function () {
  prepare(this, {});
});

Given(literal(`facade/${RUN}/green/aborted.txt が公開済みで、実装スクリプトが走り切り exitcode.txt=\`0\` を公開した`), function () {
  // 実装を動かしている間に中止された形にする(起動の前から aborted.txt があるのは別の場面)
  const script = path.join(path.dirname(this.notice.target), 'job001.sh');
  fs.writeFileSync(script, `#!/usr/bin/env bash\necho 2026-08-30T12:40:00Z >'${this.notice.roleDir}/aborted.txt'\nexit 0\n`, { mode: 0o755 });
});

Given(literal(`RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=${SPEC_NOTICE} で速報クロスチェック runner が終了コード 6 を返す`), function () {
  prepare(this, { role: 'blue', noticeExit: 6 });
});

Given(literal('exitcode.txt=`0`'), function () {
  // 実装の終了コードは prepare が 0 にしてある
});

When(/^(?:green|blue) runner が publish_runner_result を実行する$/, function () {
  publish(this);
});

Then(literal(`\`${SPEC_NOTICE} ${EXPECTED('green')}\` が 1 回起動され、blue-completed は起動されない`), function () {
  assert.deepEqual(calls(this), [EXPECTED('green')]);
});

Then(literal(`\`${SPEC_NOTICE} green-completed ...\` が 1 回起動される(background のときと同じ)`), function () {
  assert.deepEqual(calls(this), [EXPECTED('green')]);
});

Then(literal('速報クロスチェック runner は起動されず、blue runner は終了コード 0 で終了する'), function () {
  assert.deepEqual(calls(this), []);
  assert.equal(this.result.status, 0);
  assert.ok(!log(this).includes('notify'));
});

Then(literal(`aborted.txt は読まれず、\`${SPEC_NOTICE} ${EXPECTED('green')}\` が 1 回起動され、green runner は比較依頼の要否を判断しない`), function () {
  assert.ok(fs.existsSync(path.join(this.notice.roleDir, 'aborted.txt')));
  assert.deepEqual(calls(this), [EXPECTED('green')]);
  assert.equal(this.result.status, 0);
});

Then(literal(`blue runner の終了コードは 0 で、実行ログに \`WARN completion notice failed run_id=${RUN} role=blue runner=${SPEC_NOTICE} exit_code=6\` が 1 行残り、facade/<run_id>/blue/ の stdout.log / stderr.log / exitcode.txt は通知前と同一(stderr.log への追記なし)で exitcode.txt は \`0\` のままである`), function () {
  assert.equal(this.result.status, 0);
  const warnings = log(this).split('\n').filter((line) => line.endsWith(` WARN completion notice failed run_id=${RUN} role=blue runner=${SPEC_NOTICE} exit_code=6`));
  assert.equal(warnings.length, 1, log(this));
  assert.deepEqual(files(this.notice.roleDir), files(`${this.notice.target}.before`));
  assert.equal(files(this.notice.roleDir)['stderr.log'], 'err\n');
});

Given(literal(`run_id=${RUN} の blue の通知が終了コード 6 で失敗し、rapid_runs.blue_status が NULL である`), function () {
  prepare(this, { role: 'blue', noticeExit: 6 });
  publish(this);
  this.db = pg.createDatabase();
  pg.query(this.db, `INSERT INTO parallel_runs (run_id, job_id, parameters, execution_spec_uri, status, requested_at)
    VALUES ('${RUN}', 'JOB001', '[]', 'x', 'COMPLETED', '2026-08-30T11:30:00')`);
  pg.query(this.db, `INSERT INTO rapid_runs (run_id, completion_status) VALUES ('${RUN}', 'PENDING')`);
  this.runnerCalls = calls(this).length;
});

When(literal(`運用者が \`${SPEC_NOTICE} ${EXPECTED('blue')}\` を再実行する`), function () {
  const service = path.join(this.workDir, 'notice-service.conf');
  pg.writeServiceFile(service, 'relaygate-db', this.db);
  const proc = spawnSync(CROSSCHECK_RUNNER, EXPECTED('blue').split(' '), {
    encoding: 'utf8',
    env: { PATH: process.env.PATH, TZ: 'UTC', RELAY_GATE_CONFIG_DIR: this.configDir, RELAY_GATE_LOG_DIR: this.notice.logDir, PGSERVICEFILE: service },
  });
  this.result = { status: proc.status, stdout: proc.stdout, stderr: proc.stderr };
});

Then(literal('速報クロスチェック runner は終了コード 0 で rapid_runs.blue_status は `SUCCEEDED` になり、blue runner は再起動されない'), function () {
  assert.equal(this.result.status, 0, this.result.stderr);
  assert.deepEqual(pg.query(this.db, 'SELECT blue_status, green_status FROM rapid_runs'), ['SUCCEEDED|']);
  assert.equal(calls(this).length, this.runnerCalls);
});
