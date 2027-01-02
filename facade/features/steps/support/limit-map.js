// hang_detect_limit_minutes の調整の Scenario の補助: slot ジョブマップの編集・検証と、業務ジョブの起動(facade tier・UC BDD・ATDD が共有する。
// step も hook も登録しない)。実装は、すぐに終わる本物のスクリプトを手元で動かす。書くのは渡された一時ディレクトリの中だけ。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const pg = require('./temp-postgres');
const { waitUntil, waitVerification } = require('./verification');

const FACADE = path.resolve(__dirname, '../../..');
const HEADER = 'job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,map_version';
const CODE_PATH = '/etc/relay-gate';

function create(root, { configDir = path.join(root, 'limit-config'), artifactRoot = path.join(root, 'limit-artifacts') } = {}) {
  const scene = { root, configDir, artifactRoot, limits: { blue: 0, green: 60 }, versions: { blue: 'v1', green: 'v1' }, header: HEADER, last: null };
  fs.mkdirSync(path.join(artifactRoot, 'facade'), { recursive: true });
  fs.mkdirSync(configDir, { recursive: true });
  fs.writeFileSync(path.join(root, 'limit-impl.sh'), '#!/bin/sh\nexit 0\n', { mode: 0o755 });
  writeMaps(scene);
  return scene;
}

function writeMaps(scene) {
  for (const slot of ['blue', 'green']) {
    fs.writeFileSync(mapPath(scene, slot),
      `${scene.header}\nJOB001,,,${scene.root},${path.join(scene.root, 'limit-impl.sh')},[],${scene.limits[slot]},${scene.versions[slot]}${scene.header === HEADER ? '' : ',2026-08-30'}\n`);
  }
}

const mapPath = (scene, slot) => path.join(scene.configDir, `${slot}-job-map.csv`);

// 運用者がジョブマップの行を書き換える
function edit(scene, slot, limit, version = scene.versions[slot]) {
  scene.limits[slot] = limit;
  scene.versions[slot] = version;
  writeMaps(scene);
}

function addColumn(scene, name) {
  scene.header = `${HEADER},${name}`;
  writeMaps(scene);
}

// ジョブマップの検証コマンド。出力の中のパスは、仕様の例示のパスへ戻す
function validate(scene, slot = 'green') {
  const proc = spawnSync(path.join(FACADE, 'bin', 'validate-config.sh'), ['--job-map', mapPath(scene, slot)], { encoding: 'utf8' });
  const show = (text) => text.split(scene.configDir).join(CODE_PATH);
  scene.last = { status: proc.status, stdout: show(proc.stdout), stderr: show(proc.stderr), lines: show(proc.stdout).split('\n').slice(0, -1) };
  return scene.last;
}

// 仕様の 3 行(map_path / rows / map_version)が出ること
function assertValid(scene) {
  const { status, stderr, lines } = scene.last;
  assert.equal(status, 0, stderr);
  assert.equal(lines[0], `map_path: ${CODE_PATH}/green-job-map.csv`);
  assert.deepEqual(lines.slice(1).map((line) => line.split('=')[0]), ['rows', 'map_version']);
}

function putSpec(scene, runId, limit) {
  const dir = path.join(scene.artifactRoot, 'facade', runId);
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'execution-spec.json'), JSON.stringify({ run_id: runId, slots: { green: { mode: 'background', hang_detect_limit_minutes: limit } } }));
  scene.before = readSpec(scene, runId);
}

function readSpec(scene, runId) {
  return fs.readFileSync(path.join(scene.artifactRoot, 'facade', runId, 'execution-spec.json'), 'utf8');
}

const limitOf = (scene, runId, slot = 'green') => JSON.parse(readSpec(scene, runId)).slots[slot].hang_detect_limit_minutes;

// 業務ジョブを起動して、検証側の終わりまで待つ。結果は scene.runId
// options: name(relay-gate.sh | facade.sh)、mode(RAPID_CROSSCHECK_MODE)、env
function launch(scene, name, { mode = 'off', env = {} } = {}) {
  const runner = path.join(FACADE, 'runners', 'standard-runner.sh');
  const crosscheck = path.resolve(FACADE, '../rapid-crosscheck/bin');
  const flags = { BLUE_MODE: 'foreground', GREEN_MODE: 'background', RAPID_CROSSCHECK_MODE: mode, BLUE_RUNNER: runner, GREEN_RUNNER: runner, BLUE_IMPL: 'v1', GREEN_IMPL: 'v2',
    ...(mode === 'off' ? {} : { RAPID_CROSSCHECK_RUNNER: path.join(crosscheck, 'rapid-crosscheck-runner.sh'), RAPID_CROSSCHECK_WORKER: path.join(crosscheck, 'rapid-crosscheck-worker.sh') }) };
  fs.writeFileSync(path.join(scene.configDir, 'feature-flag.env'), Object.entries(flags).map(([key, value]) => `${key}=${value}\n`).join(''));
  const launcher = path.join(scene.root, 'limit-launcher');
  fs.mkdirSync(launcher, { recursive: true });
  fs.copyFileSync(path.join(FACADE, 'bin', 'relay-gate.sh'), path.join(launcher, 'relay-gate.sh'));
  fs.writeFileSync(path.join(launcher, 'relay-gate.env'), 'LAUNCH_WITH=host\n');
  const environment = { ...process.env, RELAY_GATE_HOME: path.join(FACADE, 'bin'), RELAY_GATE_CONFIG_DIR: scene.configDir, RELAY_GATE_ARTIFACT_ROOT: scene.artifactRoot, RELAY_GATE_LOG_DIR: path.join(scene.root, 'limit-log'), ...env };
  if (mode !== 'off') {
    // 速報比較を使う構成は、本物の管理 DB(一時 PostgreSQL)へつなぐ
    fs.writeFileSync(path.join(scene.configDir, 'rapid-crosscheck.env'), 'RAPID_DB_CONN_REF=limit-db\n');
    environment.PGSERVICEFILE = path.join(scene.root, 'limit-pg-service.conf');
    pg.writeServiceFile(environment.PGSERVICEFILE, 'limit-db', pg.createDatabase());
  }
  const command = name === 'facade.sh' ? path.join(FACADE, 'bin', name) : path.join(launcher, name);
  const before = fs.readdirSync(path.join(scene.artifactRoot, 'facade'));
  const proc = spawnSync(command, ['JOB001'], { encoding: 'utf8', env: environment });
  assert.equal(proc.status, 0, proc.stderr);
  [scene.runId] = fs.readdirSync(path.join(scene.artifactRoot, 'facade')).filter((entry) => !before.includes(entry));
  waitUntil(() => fs.existsSync(path.join(scene.artifactRoot, 'facade', scene.runId, 'green', 'exitcode.txt')), 'the green result');
  waitVerification(scene.artifactRoot, scene.runId);
  return scene.runId;
}

module.exports = { create, edit, addColumn, validate, assertValid, putSpec, readSpec, limitOf, launch };
