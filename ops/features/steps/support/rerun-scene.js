// リランのコマンド(background-rerun.sh)の Scenario の補助。tier BDD・UC BDD が共有する(step も hook も登録しない)。
// 元の run・依頼・管理 DB と、コマンドの起動は abort-scene.js のもの。runner は「受け取った引数と環境変数を控えてから、本物の標準の
// slot runner へ渡す」包みで、実装は合図(<実装>.go)を待つ本物のスクリプト。仕様の例示のパス(/opt)は一時ディレクトリの下に置く。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const a = require('./abort-scene');
const pg = require('../../../../facade/features/steps/support/temp-postgres');
const { waitUntil } = require('../../../../facade/features/steps/support/verification');
const sshStub = require('../../../../facade/features/steps/support/ssh-stub');

const FACADE = path.resolve(__dirname, '../../../../facade');
const RUNNER = { blue: '/opt/relay-gate/runners/blue-runner.sh', green: '/opt/relay-gate/runners/green-runner.sh' };
const NOTICE = '/opt/relay-gate/rapid-crosscheck-runner.sh';
const IMPL = '/opt/app/impl.sh';

const executable = (file, lines, mode = 0o755) => {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, `${lines.join('\n')}\n`, { mode });
};

// abort-scene.js の scene に、リランの設定・runner・実装を足す
function extend(scene) {
  Object.assign(scene, {
    rerun: true,
    connRef: 'mgmt-db',
    commandDir: scene.root,
    flags: { BLUE_RUNNER: RUNNER.blue, GREEN_RUNNER: RUNNER.green, RAPID_CROSSCHECK_RUNNER: NOTICE },
    // 設定ファイルを置かない・中身を決める Scenario
    flagsMissing: false,
    rapidEnv: undefined,
    params: ['20260830'],
    paths: [[path.join(scene.root, 'opt'), '/opt']],
    slotSpec: { host: null, user: null, script: sandbox(scene, IMPL), work_dir: sandbox(scene, '/opt/app'), map_version: 'v1', impl_version: 'v1.2.0' },
    names: { R1: a.RUN_ID },
  });
  for (const file of Object.values(RUNNER)) {
    writeRunner(scene, sandbox(scene, file));
  }
  executable(sandbox(scene, NOTICE), ['#!/bin/sh', 'echo "$*" >>"$0.calls"']);
  writeImpl(scene, IMPL);
  sshStub.install(scene.binDir, scene.sshBase, 'remote', { paths: ['/opt/app'], sandbox: (text) => sandbox(scene, text) });
  // 管理 DB へ送った SQL を控える
  executable(path.join(scene.binDir, 'psql'), ['#!/usr/bin/env bash', 'sql="$(cat)"', `printf '%s\\n' "$sql" >>'${path.join(scene.root, 'psql.log')}'`, `exec '${pg.which('psql')}' "$@" <<<"$sql"`]);
  scene.onBuilt = () => finishBuild(scene);
  const { onCleanup } = scene;
  scene.onCleanup = () => {
    if (onCleanup) {
      onCleanup();
    }
    settle(scene);
  };
  return scene;
}

// 設定ファイルの中のパスを、一時ディレクトリの下に読み替える
const sandbox = (scene, text) => text.replaceAll('/opt/', `${path.join(scene.root, 'opt')}/`).replaceAll('/etc/relay-gate', scene.configDir).replaceAll('/var/relay-gate', scene.artifactRoot);

// 受け取った引数と環境変数を控えてから body を行う包み(既定は、本物の標準の slot runner へ渡す)
function writeRunner(scene, file, body = [`exec '${path.join(FACADE, 'runners', 'standard-runner.sh')}' "$@"`]) {
  executable(file, ['#!/usr/bin/env bash', 'n=1; until mkdir "$0.call.$n" 2>/dev/null; do n=$((n + 1)); done',
    'printf "%s\\n" "$@" >"$0.call.$n/args"', 'env >"$0.call.$n/env"', ...body]);
}

// 起動された回数を <実装>.calls に残し、合図か後始末まで動き続ける実装
function writeImpl(scene, file) {
  executable(sandbox(scene, file), ['#!/bin/sh', 'echo "$*" >>"$0.calls"', 'while [ -e "$0" ] && [ ! -e "$0.go" ]; do sleep 0.1; done', 'exit 0']);
}

function implCalls(scene, file = IMPL) {
  const calls = `${sandbox(scene, file)}.calls`;
  return fs.existsSync(calls) ? fs.readFileSync(calls, 'utf8').split('\n').slice(0, -1) : [];
}

// runner の呼び出し(起動は待たれないため、少し待ってから読む)
function calls(scene, file) {
  const real = path.isAbsolute(file) && !file.startsWith(scene.root) ? sandbox(scene, file) : file;
  const dirs = () => fs.readdirSync(path.dirname(real)).filter((name) => name.startsWith(`${path.basename(real)}.call.`)).sort();
  return dirs().map((name) => {
    const dir = path.join(path.dirname(real), name);
    waitUntil(() => fs.existsSync(path.join(dir, 'env')) && fs.readFileSync(path.join(dir, 'env'), 'utf8').endsWith('\n'), `${name} to be recorded`);
    const env = Object.fromEntries(fs.readFileSync(path.join(dir, 'env'), 'utf8').split('\n').filter((line) => line.includes('=')).map((line) => [line.slice(0, line.indexOf('=')), line.slice(line.indexOf('=') + 1)]));
    return { args: fs.readFileSync(path.join(dir, 'args'), 'utf8').split('\n').slice(0, -1), env };
  });
}

// role の runner が 1 回起動されたことを確かめ、その呼び出しを返す
function onlyCall(scene, role, file = RUNNER[role]) {
  waitUntil(() => calls(scene, file).length > 0, `the ${role} runner to start`);
  const all = calls(scene, file);
  assert.equal(all.length, 1, a.dump(scene));
  return all[0];
}

function finishBuild(scene) {
  const file = (name, lines) => fs.writeFileSync(path.join(scene.configDir, name), lines.map((line) => `${sandbox(scene, line)}\n`).join(''));
  fs.rmSync(path.join(scene.configDir, 'feature-flag.env'));
  if (!scene.flagsMissing) {
    file('feature-flag.env', scene.flagLines || [`RAPID_CROSSCHECK_MODE=${scene.mode}`, ...Object.entries(scene.flags).map(([key, value]) => `${key}=${value}`)]);
  }
  if (scene.rapidEnv === null) {
    fs.rmSync(path.join(scene.configDir, 'rapid-crosscheck.env'), { force: true });
  } else if (scene.rapidEnv) {
    file('rapid-crosscheck.env', scene.rapidEnv);
  }
  if (scene.lockedRoot) {
    assert.notEqual(process.getuid(), 0, 'environment: root can write anywhere; run the tests as a non-root user');
    fs.chmodSync(path.join(scene.artifactRoot, 'facade'), 0o555);
  }
}

const runDir = (scene, runId) => path.join(scene.artifactRoot, 'facade', runId);
const runIds = (scene) => fs.readdirSync(path.join(scene.artifactRoot, 'facade')).sort();
const spec = (scene, runId) => JSON.parse(fs.readFileSync(path.join(runDir(scene, runId), 'execution-spec.json'), 'utf8'));

function file(scene, runId, role, name) {
  const target = path.join(runDir(scene, runId), role, name);
  return fs.existsSync(target) ? fs.readFileSync(target, 'utf8') : null;
}

// 直前のリランの新しい run_id(標準出力、起動の失敗のときは標準エラーから)
function newRunId(scene) {
  const match = scene.abort.stdout.match(/^run_id=(.+)$/m) || scene.abort.stderr.match(/ run_id=(\S+)/) || scene.abort.stderr.match(/\/facade\/(\S+)$/m);
  assert.ok(match, a.dump(scene));
  return match[1];
}

async function rerun(scene, source, role, options = {}) {
  const name = 'background-rerun.sh';
  const args = ['--source-run-id', source, ...(role ? ['--role', role] : [])];
  a.build(scene);
  scene.before = { runs: runIds(scene), requests: a.query(scene, 'SELECT run_id FROM rapid_crosscheck_requests').length };
  await a.run(scene, name, args, { cwd: scene.commandDir, ...options });
  return scene.abort;
}

// 実装を終わらせ、runner が結果を公開するのを待つ
function finish(scene, runId, role, impl = IMPL) {
  fs.writeFileSync(`${sandbox(scene, impl)}.go`, '');
  waitUntil(() => file(scene, runId, role, 'exitcode.txt') !== null, `the ${role} result of ${runId}`);
}

// 動いている runner をすべて終わらせる(一時ディレクトリを消す前に行う)
function settle(scene) {
  const facade = path.join(scene.artifactRoot, 'facade');
  if (!fs.existsSync(facade)) {
    return;
  }
  fs.chmodSync(facade, 0o755);
  const opt = path.join(scene.root, 'opt/app');
  for (const entry of fs.existsSync(opt) ? fs.readdirSync(opt, { recursive: true }) : []) {
    if (entry.endsWith('.sh')) {
      fs.writeFileSync(path.join(opt, `${entry}.go`), '');
    }
  }
  for (let i = 0; i < 100; i += 1) {
    const mine = spawnSync('pgrep', ['-f', '--', facade], { encoding: 'utf8' });
    if (mine.stdout.trim() === '') {
      return;
    }
    spawnSync('sleep', ['0.1']);
  }
}

const psqlLog = (scene) => (fs.existsSync(path.join(scene.root, 'psql.log')) ? fs.readFileSync(path.join(scene.root, 'psql.log'), 'utf8') : '');

module.exports = {
  RUNNER, NOTICE, IMPL, extend, sandbox, writeRunner, writeImpl, implCalls, calls, onlyCall, runDir, runIds, spec, file, newRunId, rerun, finish, psqlLog, executable, waitUntil,
};
