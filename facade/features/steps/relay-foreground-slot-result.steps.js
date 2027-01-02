// tier BDD(③)step definition。tier-facade / uc_id=f0147a84(foreground slot の結果をジョブスケジューラへ中継する)。
// source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/tier-facade.md#ティア完了条件(BDD)
// このファイルが定義するのは、他 UC の step ファイルに定義の無い step だけ。「`facade.sh JOB001` を実行する」は
// select-slot-mode-and-launch-runners.steps.js の定義を使う(world.flags を feature-flag.env に書いて facade.sh を実プロセスで起動し、
// world.result / world.runId / world.artifactRoot を残して、検証の受け持ちの終わりを待つ)。
// runner は一時ディレクトリに置く実スクリプトのスタブ。管理 DB は一時 PostgreSQL。リポジトリの中にはファイルを書かない。
'use strict';
const { Given, When, Then, After } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const pg = require('./support/temp-postgres');
const verification = require('./support/verification');

const FACADE_SH = path.resolve(__dirname, '../../bin/facade.sh');
const CONN_REF = 'mgmt-db';

function literal(text) {
  return new RegExp('^' + text.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&') + '$');
}

// runner IF で起動され、role ディレクトリ($dir)で body を行うスタブを foreground の blue に割り当てる
function assignBlue(world, body, flags = {}) {
  const file = path.join(world.workDir, 'blue-stub.sh');
  const lines = [
    '#!/usr/bin/env bash',
    'if [ "${1:-}" = "--help" ]; then echo "runner-if-version=1"; exit 0; fi',
    'run="$RELAY_GATE_ARTIFACT_ROOT/facade/$2"; dir="$run/blue"',
    ...body,
  ];
  fs.writeFileSync(file, `${lines.join('\n')}\n`, { mode: 0o755 });
  world.flags = { BLUE_MODE: 'foreground', GREEN_MODE: 'off', RAPID_CROSSCHECK_MODE: 'off', ...world.flags, BLUE_IMPL: 'v1', BLUE_RUNNER: file, ...flags };
}

const STARTED = 'date -u +%Y-%m-%dT%H:%M:%SZ >"$dir/started-at.txt"';

// 書き終えた出力と終了コードを公開するスタブの本文
function publishing(stdout, stderr, code, extra = []) {
  return [STARTED, `printf '${stdout}' >"$dir/stdout.log"`, `printf '${stderr}' >"$dir/stderr.log"`, ...extra, `echo ${code} >"$dir/exitcode.txt"`, `exit ${code}`];
}

function useManagementDb(world) {
  world.db = pg.createDatabase();
  verification.installStatusHistory(world.db);
  world.pgServiceFile = path.join(world.workDir, 'pg_service.conf');
  pg.writeServiceFile(world.pgServiceFile, CONN_REF, world.db);
  fs.writeFileSync(path.join(world.configDir, 'rapid-crosscheck.env'), `RAPID_DB_CONN_REF=${CONN_REF}\n`);
  const crosscheck = path.join(world.workDir, 'rapid-crosscheck-stub.sh');
  fs.writeFileSync(crosscheck, '#!/usr/bin/env bash\nexit 0\n', { mode: 0o755 });
  return { RAPID_CROSSCHECK_MODE: 'background', RAPID_CROSSCHECK_RUNNER: crosscheck, RAPID_CROSSCHECK_WORKER: crosscheck };
}

function blueFile(world, name) {
  return path.join(world.artifactRoot, 'facade', world.runId, 'blue', name);
}

function dump(world) {
  return JSON.stringify(world.result);
}

function lastStderrLine(world) {
  return world.result.stderr.trimEnd().split('\n').pop();
}

function assertNoStatusLine(world) {
  assert.ok(!world.result.stderr.split('\n').some((line) => line.startsWith('relay-gate:')), dump(world));
}

function executionLog(world) {
  return fs.readFileSync(path.join(world.logDir, 'facade.sh.log'), 'utf8');
}

After(function () {
  if (this.relayLockedDir && fs.existsSync(this.relayLockedDir)) {
    fs.chmodSync(this.relayLockedDir, 0o755);
  }
});

// ---- バイト単位の中継 ----

Given(
  literal('スタブ runner が blue/stdout.log に "line1\\nline2"(末尾改行なし)、stderr.log に "e1\\n"、exitcode.txt に "3\\n" を書いて終了コード 3 で終了する'),
  function () {
    assignBlue(this, publishing('line1\\nline2', 'e1\\n', 3));
  },
);

Given(literal('feature-flag.env に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off がある'), function () {
  Object.assign(this.flags, { BLUE_MODE: 'foreground', GREEN_MODE: 'off', RAPID_CROSSCHECK_MODE: 'off' });
});

When(literal('`facade.sh JOB001` を実行し stdout と stderr をそれぞれファイルに保存する'), function () {
  fs.writeFileSync(path.join(this.configDir, 'feature-flag.env'), Object.entries(this.flags).map(([k, v]) => `${k}=${v}\n`).join(''));
  this.artifactRoot = path.join(this.workDir, 'artifacts');
  this.logDir = path.join(this.workDir, 'logs');
  this.saved = { stdout: path.join(this.workDir, 'saved.out'), stderr: path.join(this.workDir, 'saved.err') };
  const proc = spawnSync(FACADE_SH, ['JOB001'], {
    cwd: this.workDir,
    env: { ...process.env, RELAY_GATE_CONFIG_DIR: this.configDir, RELAY_GATE_ARTIFACT_ROOT: this.artifactRoot, RELAY_GATE_LOG_DIR: this.logDir },
    stdio: ['ignore', fs.openSync(this.saved.stdout, 'w'), fs.openSync(this.saved.stderr, 'w')],
  });
  this.result = { status: proc.status };
  [this.runId] = fs.readdirSync(path.join(this.artifactRoot, 'facade'));
});

Then(literal('終了コード 3 で終了する'), function () {
  assert.equal(this.result.status, 3, dump(this));
});

for (const name of ['stdout', 'stderr']) {
  Then(literal(`保存した ${name} は blue/${name}.log と cmp で一致する`), function () {
    assert.equal(spawnSync('cmp', [this.saved[name], blueFile(this, `${name}.log`)]).status, 0);
  });
}

// ---- 結果不明 ----

Given(literal('スタブ runner が blue/started-at.txt だけを書いて終了コード 1 で終了する'), function () {
  assignBlue(this, [STARTED, 'exit 1']);
});

Then(literal('終了コード 6 で、stderr の最後の行が "relay-gate: status=result-unknown rerun=check run_id=<run_id>" で始まる'), function () {
  assert.equal(this.result.status, 6, dump(this));
  assert.ok(lastStderrLine(this).startsWith(`relay-gate: status=result-unknown rerun=check run_id=${this.runId}`), dump(this));
});

Given(literal('スタブ runner が blue/started-at.txt だけを書いてシグナルで消える'), function () {
  assignBlue(this, [STARTED, 'kill -KILL "$$"']);
});

Then(literal('終了コード 6 で stderr に "error: foreground runner result incomplete run_id=<run_id> role=blue" が出る'), function () {
  assert.equal(this.result.status, 6, dump(this));
  assert.equal(this.result.stdout, '');
  assert.equal(this.result.stderr, `error: foreground runner result incomplete run_id=${this.runId} role=blue\nartifact_dir: ${path.dirname(blueFile(this, 'exitcode.txt'))}\n`);
});

// ---- 管理 DB ----

Given(literal('管理 DB が起動しており feature-flag.env に RAPID_CROSSCHECK_MODE=background がある'), function () {
  assignBlue(this, publishing('', '', 0), useManagementDb(this));
});

When(literal('`facade.sh JOB001` を実行し、検証の受け持ちの終了を待つ'), function () {
  this.runFacadeJob(['JOB001']);
  assert.equal(verification.verificationIsRunning(this.runId), false);
});

Then(literal('parallel_runs の run_id の行は status=COMPLETED で completed_at が設定されている'), function () {
  assert.deepEqual(pg.query(this.db, 'SELECT run_id, status, completed_at IS NOT NULL FROM parallel_runs'), [`${this.runId}|COMPLETED|t`]);
  assert.deepEqual(verification.statusHistory(this.db, this.runId), ['STARTED', 'RUNNING', 'COMPLETED']);
});

Then(literal('実行ログに "parallel_run status changed from=RUNNING to=COMPLETED" が出る'), function () {
  const log = executionLog(this);
  const relay = log.indexOf(`relay finished run_id=${this.runId} `);
  const completed = log.indexOf(`parallel_run status changed from=RUNNING to=COMPLETED run_id=${this.runId}`);
  assert.ok(relay !== -1 && completed > relay, log);
});

// 検証の受け持ちが RUNNING にした後で、参照名の接続先を、つながらない場所(空のディレクトリのソケット)に替える
Given(literal('RAPID_CROSSCHECK_MODE=background で、中継後に管理 DB が停止している'), function () {
  this.flags = useManagementDb(this);
  const nowhere = path.join(this.workDir, 'no-socket');
  fs.mkdirSync(nowhere);
  this.stopDb = [
    'until grep -q "from=STARTED to=RUNNING" "$RELAY_GATE_LOG_DIR/facade.sh.log" 2>/dev/null; do sleep 0.1; done',
    `printf '[${CONN_REF}]\\nhost=${nowhere}\\ndbname=stopped\\n' >'${this.pgServiceFile}'`,
  ];
});

Given(literal('スタブ runner は exitcode.txt に 0 を書く'), function () {
  assignBlue(this, publishing('blue out\\n', 'blue err\\n', 0, this.stopDb));
});

Then(literal('終了コード 0 で終了し、実行ログに "ERROR management db update failed table=parallel_runs run_id=<run_id>" が出る'), function () {
  assert.deepEqual(this.result, { status: 0, stdout: 'blue out\n', stderr: 'blue err\n' });
  const log = executionLog(this);
  assert.equal(log.split('\n').filter((line) => line.endsWith(` ERROR management db update failed table=parallel_runs run_id=${this.runId}`)).length, 1, log);
  assert.ok(!log.includes(`from=RUNNING to=COMPLETED run_id=${this.runId}`), log);
  assert.deepEqual(verification.statusHistory(this.db, this.runId), ['STARTED', 'RUNNING']);
});

// ---- 状態行 ----

Given(literal('スタブ runner が blue/stderr.log に "e1\\n"、exitcode.txt に 6 を書き、outcome.txt は書かない'), function () {
  assignBlue(this, publishing('', 'e1\\n', 6));
});

Then(literal('終了コード 6 で終了し、保存した stderr は blue/stderr.log と cmp で一致する'), function () {
  assert.equal(this.result.status, 6, dump(this));
  assert.equal(this.result.stderr, fs.readFileSync(blueFile(this, 'stderr.log'), 'utf8'));
  assert.equal(this.result.stderr, 'e1\n');
});

Given(/^foreground のスタブ runner が outcome\.txt に (\S+)、exitcode\.txt に 6 を書いて終わる$/, function (state) {
  assignBlue(this, publishing('', 'e1\\n', 6, [`echo ${state} >"$dir/outcome.txt"`]));
});

Then(/^終了コード 6 で終了し、stderr の最後の行が "relay-gate: status=(\S+) rerun=(\S+)" で始まる$/, function (state, rerun) {
  assert.equal(this.result.status, 6, dump(this));
  assert.ok(lastStderrLine(this).startsWith(`relay-gate: status=${state} rerun=${rerun} `), dump(this));
});

Given(literal('スタブ runner が exitcode.txt に 10 を書き、outcome.txt は書かない'), function () {
  assignBlue(this, publishing('', '', 10));
});

Then(literal('終了コード 10 で終了し、状態行は出ない'), function () {
  assert.equal(this.result.status, 10, dump(this));
  assertNoStatusLine(this);
});

// ---- 結果を公開できない ----

Given(
  literal(
    '成果物の置き場は、スタブ runner が blue/stdout.log.tmp に "part" を書いたあとで書き込みできなくなり、スタブ runner は exitcode.txt を公開できずに終了コード 4 で終わる',
  ),
  function () {
    assert.notEqual(process.getuid(), 0, 'environment: root can write anywhere; run the tests as a non-root user');
    assignBlue(this, [STARTED, 'printf part >"$dir/stdout.log.tmp"', `printf '%s' "$dir" >'${this.workDir}/locked'`, 'chmod 555 "$dir"', 'exit 4']);
  },
);

Then(literal('終了コード 4 で、stdout は "part"、stderr は "warn: runner result is not saved; output may be incomplete path:" で始まる 1 行である'), function () {
  this.relayLockedDir = fs.readFileSync(path.join(this.workDir, 'locked'), 'utf8');
  assert.equal(this.result.status, 4, dump(this));
  assert.equal(this.result.stdout, 'part');
  assert.match(this.result.stderr, /^warn: runner result is not saved; output may be incomplete path:[^\n]*\n$/);
});
