// tier BDD(③)step definition。tier-facade / UC「コンテナで業務ジョブを見届ける」(番人 entrypoint.sh)。
// source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/コンテナで業務ジョブを見届ける/tier-facade.md#ティア完了条件(BDD)
// 番人は bin/entrypoint.sh を実プロセスとして起動する(コンテナは作らない。最初のプロセスの代わりに、テストが親になる)。
// World と Before / After は configure-feature-flags.steps.js のものを使う。リポジトリの中にはファイルを書かない。
'use strict';
const { Given, When, Then, After } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const { waitUntil } = require('./support/verification');

const HOME = path.resolve(__dirname, '../..');
const LONG = { timeout: 60000 };
const STARTED = 'date -u +%Y-%m-%dT%H:%M:%SZ >"$dir/started-at.txt"';

function literal(text) {
  return new RegExp('^' + text.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&') + '$');
}

function script(file, lines) {
  fs.writeFileSync(file, ['#!/usr/bin/env bash', ...lines, ''].join('\n'), { mode: 0o755 });
  return file;
}

// role ディレクトリ($dir)で body を行う runner のスタブ
function stubRunner(world, role, body) {
  return script(path.join(world.workDir, `${role}-stub.sh`), [
    'if [ "${1:-}" = "--help" ]; then echo "runner-if-version=1"; exit 0; fi',
    ': >"$0.invoked"',
    `dir="$RELAY_GATE_ARTIFACT_ROOT/facade/$2/${role}"`,
    ...body,
  ]);
}

// 標準の runner と、手元で動く実装
function standardRunner(world, body) {
  const impl = script(path.join(world.workDir, 'impl.sh'), [': >"$0.started"', ...body]);
  fs.writeFileSync(path.join(world.configDir, 'blue-job-map.csv'),
    `job_id,work_dir,script,fixed_params,hang_detect_limit_minutes\nJOB001,${world.workDir},${impl},[],60\n`);
  return path.join(HOME, 'runners', 'standard-runner.sh');
}

function writeFlags(world, blue, green = null) {
  const lines = ['BLUE_MODE=foreground', 'BLUE_IMPL=v1', `BLUE_RUNNER=${blue}`, `GREEN_MODE=${green ? 'background' : 'off'}`, 'RAPID_CROSSCHECK_MODE=off'];
  if (green) {
    lines.push('GREEN_IMPL=v2', `GREEN_RUNNER=${green}`);
  }
  fs.writeFileSync(path.join(world.configDir, 'feature-flag.env'), `${lines.join('\n')}\n`);
}

function start(world, args = ['JOB001']) {
  world.artifactRoot = path.join(world.workDir, 'artifacts');
  world.logDir = path.join(world.workDir, 'logs');
  const child = spawn(path.join(HOME, 'bin', 'entrypoint.sh'), args, {
    detached: true,
    stdio: ['ignore', 'pipe', 'pipe'],
    env: {
      PATH: process.env.PATH,
      RELAY_GATE_CONFIG_DIR: world.configDir,
      RELAY_GATE_ARTIFACT_ROOT: world.artifactRoot,
      RELAY_GATE_LOG_DIR: world.logDir,
      ...(world.guardHome ? { RELAY_GATE_HOME: world.guardHome } : {}),
    },
  });
  const run = { child, stdout: '', stderr: '' };
  child.stdout.on('data', (chunk) => { run.stdout += chunk; });
  child.stderr.on('data', (chunk) => { run.stderr += chunk; });
  run.done = new Promise((resolve) => child.on('close', (status) => resolve({ status, stdout: run.stdout, stderr: run.stderr })));
  world.guard = run;
}

async function finish(world) {
  world.result = await world.guard.done;
}

function runId(world) {
  const root = path.join(world.artifactRoot, 'facade');
  return fs.existsSync(root) ? fs.readdirSync(root)[0] : undefined;
}

function roleFile(world, name, role = 'blue') {
  const file = path.join(world.artifactRoot, 'facade', String(runId(world)), role, name);
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null;
}

function pidsOf(pattern) {
  return spawnSync('pgrep', ['-f', '--', pattern], { encoding: 'utf8' }).stdout.split('\n').filter(Boolean).map(Number);
}

// 起動から 1 秒後に、facade.sh(と runner)へ KILL を送る
async function killAfterOneSecond(world, ...names) {
  waitUntil(() => roleFile(world, 'started-at.txt') !== null, 'the foreground to start');
  await new Promise((resolve) => setTimeout(resolve, 1000));
  for (const name of names) {
    const pids = pidsOf(`${name} .*--run-id ${runId(world)} `);
    assert.ok(pids.length > 0, `${name} should be running`);
    pids.forEach((pid) => process.kill(pid, 'SIGKILL'));
  }
}

function interruptedLines(world) {
  return world.result.stderr.split('\n').filter((line) => line.startsWith('error: relay interrupted; output is kept run_id='));
}

After(function () {
  if (this.guard && this.guard.child.exitCode === null && this.guard.child.signalCode === null) {
    process.kill(-this.guard.child.pid, 'SIGKILL');
  }
});

// ---- facade の結果をそのまま返す ----

Given(literal('スタブの facade.sh が stdout に "ok" を書いて終了コード 3 で終わる'), function () {
  this.guardHome = path.join(this.workDir, 'home');
  fs.mkdirSync(this.guardHome);
  script(path.join(this.guardHome, 'facade.sh'), ['printf ok', 'exit 3']);
});

When(literal('`entrypoint.sh JOB001` を実行する'), LONG, async function () {
  const startedAt = Date.now();
  start(this);
  await finish(this);
  this.elapsedMs = Date.now() - startedAt;
});

Then(literal('stdout は "ok" で、終了コード 3 で終わる'), function () {
  assert.deepEqual(this.result, { status: 3, stdout: 'ok', stderr: '' });
});

Given(literal('feature-flag.env が無い'), function () {
  this.blueStub = stubRunner(this, 'blue', ['exit 0']);
});

Then(literal('終了コード 2 で終わり、runner は起動されない'), function () {
  assert.equal(this.result.status, 2, this.result.stderr);
  assert.ok(!fs.existsSync(`${this.blueStub}.invoked`));
  assert.equal(runId(this), undefined);
});

// ---- facade が先に消えたとき ----

Given(literal('foreground のスタブ runner が 2 秒後に stdout.log へ "done"、exitcode.txt へ 5 を書く'), function () {
  writeFlags(this, stubRunner(this, 'blue', [STARTED, 'sleep 2', 'echo done >"$dir/stdout.log"; : >"$dir/stderr.log"', 'echo 5 >"$dir/exitcode.txt"', 'exit 5']));
});

When(literal('`entrypoint.sh JOB001` を実行し、1 秒後に facade.sh へ KILL を送る'), LONG, async function () {
  start(this);
  await killAfterOneSecond(this, 'presentation/facade.sh');
  await finish(this);
});

Then(literal('stderr に "error: relay interrupted; output is kept run_id=" で始まる行が 1 行出て、stdout.log の内容は出さず、終了コード 5 で終わる'), function () {
  assert.equal(interruptedLines(this).length, 1, this.result.stderr);
  assert.deepEqual([this.result.status, this.result.stdout], [5, '']);
});

Given(literal('手元の foreground の実装が 3 秒後に標準出力へ "done" を書いて 4 で終わる'), function () {
  writeFlags(this, standardRunner(this, ['sleep 3', 'echo done', 'exit 4']));
});

When(literal('`entrypoint.sh JOB001` を実行し、1 秒後に facade.sh と foreground の runner へ KILL を送る'), LONG, async function () {
  start(this);
  await killAfterOneSecond(this, 'presentation/facade.sh', 'standard-runner.sh');
  await finish(this);
});

Then(literal('番人は実装が終わるまで待って終了コード 4 で終わり、impl-exitcode.txt は 4 で、確定名の exitcode.txt は無い'), function () {
  assert.equal(this.result.status, 4, this.result.stderr);
  assert.deepEqual([roleFile(this, 'impl-exitcode.txt'), roleFile(this, 'exitcode.txt')], ['4\n', null]);
});

When(literal('`entrypoint.sh JOB001` を実行し、1 秒後に foreground の runner だけへ KILL を送る'), LONG, async function () {
  start(this);
  await killAfterOneSecond(this, 'standard-runner.sh');
  await finish(this);
});

Then(literal('facade は running.lock が外れるのを待って exitcode.txt に 4 を公開し、stdout は "done" で、終了コード 4 で終わる'), function () {
  assert.deepEqual([this.result.status, this.result.stdout, roleFile(this, 'exitcode.txt')], [4, 'done\n', '4\n'], this.result.stderr);
  assert.equal(interruptedLines(this).length, 0);
});

// ---- 停止の要求 ----

Given(literal('foreground の実装が実行中である'), function () {
  writeFlags(this, standardRunner(this, ['sleep 30']));
  start(this);
  waitUntil(() => fs.existsSync(path.join(this.workDir, 'impl.sh.started')) && roleFile(this, 'impl-process.txt') !== null, 'the implementation');
});

When(literal('entrypoint.sh へ TERM を送る'), LONG, async function () {
  this.guard.child.kill('SIGTERM');
  await finish(this);
});

Then(literal('実装のプロセスグループが消え、foreground の aborted.txt があり、終了コード 6 で終わり、stderr の最後の行が "relay-gate: status=aborted" で始まる'), function () {
  const group = roleFile(this, 'impl-process.txt').split(' ')[0];
  const table = spawnSync('ps', ['-e', '-o', 'pgid=', '-o', 'stat='], { encoding: 'utf8' }).stdout.split('\n').map((line) => line.trim().split(/\s+/));
  assert.ok(!table.some(([pgid, stat]) => pgid === group && !stat.startsWith('Z')));
  assert.notEqual(roleFile(this, 'aborted.txt'), null);
  assert.equal(this.result.status, 6);
  assert.match(this.result.stderr.trimEnd().split('\n').at(-1), /^relay-gate: status=aborted /);
});

// ---- 検証 ----

Given(literal('GREEN_MODE=background で、green のスタブ runner は終わらない'), function () {
  this.greenStub = stubRunner(this, 'green', ['exec sleep 30']);
  writeFlags(this, stubRunner(this, 'blue', [STARTED, ': >"$dir/stdout.log"; : >"$dir/stderr.log"', 'echo 7 >"$dir/exitcode.txt"', 'exit 7']), this.greenStub);
});

Then(literal('foreground の終了コードで 10 秒以内に終わり、green の runner は起動されず、green の skipped.txt の内容は "reason=single-container" である'), function () {
  assert.equal(this.result.status, 7, this.result.stderr);
  assert.ok(this.elapsedMs <= 10000);
  assert.ok(!fs.existsSync(`${this.greenStub}.invoked`));
  assert.equal(roleFile(this, 'skipped.txt', 'green'), 'reason=single-container\n');
});

Given(literal('run ディレクトリに foreground の started-at.txt があり、running.lock と receiver.lock はどの処理も持っていない'), function () {
  this.greenStub = stubRunner(this, 'green', [STARTED, 'sleep 1', ': >"$dir/stdout.log"; : >"$dir/stderr.log"', 'echo 0 >"$dir/exitcode.txt"']);
  writeFlags(this, stubRunner(this, 'blue', ['exit 0']), this.greenStub);
  this.runDir = path.join(this.workDir, 'artifacts', 'facade', '20260830T113000-JOB001-3f9a1c2e');
  fs.mkdirSync(path.join(this.runDir, 'blue'), { recursive: true });
  fs.writeFileSync(path.join(this.runDir, 'blue', 'started-at.txt'), '2026-08-30T02:30:00Z\n');
  fs.writeFileSync(path.join(this.runDir, 'running.lock'), 'blue\n');
  fs.writeFileSync(path.join(this.runDir, 'receiver.lock'), '');
});

When(literal('`entrypoint.sh --run-id 20260830T113000-JOB001-3f9a1c2e --only background JOB001` を実行する'), LONG, async function () {
  start(this, ['--run-id', '20260830T113000-JOB001-3f9a1c2e', '--only', 'background', 'JOB001']);
  this.lockChecks = [];
  const timer = setInterval(() => {
    for (const name of ['running.lock', 'receiver.lock']) {
      this.lockChecks.push(spawnSync('flock', ['-n', '-s', path.join(this.runDir, name), 'true']).status);
    }
  }, 100);
  await finish(this);
  clearInterval(timer);
});

Then(literal('実行のあいだ running.lock と receiver.lock は外れたままで、received.txt は作られない'), function () {
  assert.equal(this.result.status, 0, this.result.stderr);
  assert.equal(roleFile(this, 'exitcode.txt', 'green'), '0\n');
  assert.ok(this.lockChecks.length > 5 && this.lockChecks.every((status) => status === 0), String(this.lockChecks));
  assert.ok(!fs.existsSync(path.join(this.runDir, 'received.txt')));
});
