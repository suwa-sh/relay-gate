// 検証側の順番(REQ-018)の Scenario の補助。UC BDD と ATDD の step が共有する(step も hook も登録しない)。
// 本物の relay-gate.sh・標準の slot runner・見回り・リラン・速報・確報のコマンドを、一時ディレクトリの設定と実装の
// スクリプトで動かす。前のジョブは LOAD、次のジョブは SUM。管理 DB は、使う Scenario だけ一時 PostgreSQL を用意する。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const pg = require('../../../../facade/features/steps/support/temp-postgres');

const REPO = path.resolve(__dirname, '../../../..');
const BIN = { facade: 'facade/bin', ops: 'ops/bin', rapid: 'rapid-crosscheck/bin', final: 'final-crosscheck/bin' };
const RUNNER = path.join(REPO, 'facade/runners/standard-runner.sh');
const CONN = 'mgmt-db';

function create(root) {
  const scene = { root, configDir: path.join(root, 'order/config'), artifactRoot: path.join(root, 'order/artifacts'), logDir: path.join(root, 'order/logs'), app: path.join(root, 'order/app'), children: [], db: null };
  for (const dir of [scene.configDir, scene.logDir, path.join(scene.artifactRoot, 'facade'), path.join(scene.app, 'blue'), path.join(scene.app, 'green')]) {
    fs.mkdirSync(dir, { recursive: true });
  }
  for (const slot of ['blue', 'green']) {
    const rows = ['LOAD', 'SUM'].map((job) => {
      const file = path.join(scene.app, slot, `${job}.sh`);
      // 始まりと終わりを記録し、.hold がある間は動き続け、.exit の値で終わる
      fs.writeFileSync(file, ['#!/bin/sh', `echo "start ${job}" >>"$(dirname "$0")/calls"`, 'while [ -e "$0.hold" ]; do sleep 0.1; done',
        `echo "end ${job}" >>"$(dirname "$0")/calls"`, 'exit "$(cat "$0.exit" 2>/dev/null || echo 0)"', ''].join('\n'), { mode: 0o755 });
      return `${job},${path.join(scene.app, slot)},${file},[],60\n`;
    });
    fs.writeFileSync(path.join(scene.configDir, `${slot}-job-map.csv`), `job_id,work_dir,script,fixed_params,hang_detect_limit_minutes\n${rows.join('')}`);
  }
  // 入口の設定(relay-gate.env)はスクリプトと同じ場所に置くので、入口だけを複製する
  scene.launcher = path.join(root, 'order/bin/relay-gate.sh');
  fs.mkdirSync(path.dirname(scene.launcher));
  fs.copyFileSync(path.join(REPO, BIN.facade, 'relay-gate.sh'), scene.launcher);
  fs.writeFileSync(path.join(path.dirname(scene.launcher), 'relay-gate.env'), 'LAUNCH_WITH=host\nVERIFICATION=on\n');
  config(scene, 'job-runtime.env', ['BACKGROUND_WAIT_LIMIT_SEC=60']);
  config(scene, 'hang-detector.env', []);
  flags(scene, 'off');
  return scene;
}

function config(scene, name, lines) {
  fs.writeFileSync(path.join(scene.configDir, name), lines.map((line) => `${line}\n`).join(''));
}

function flags(scene, rapid) {
  config(scene, 'feature-flag.env', ['BLUE_MODE=foreground', 'GREEN_MODE=background', `RAPID_CROSSCHECK_MODE=${rapid}`, 'BLUE_IMPL=v1', 'GREEN_IMPL=v2',
    `BLUE_RUNNER=${RUNNER}`, `GREEN_RUNNER=${RUNNER}`, ...['runner', 'worker'].map((name) => `RAPID_CROSSCHECK_${name.toUpperCase()}=${path.join(REPO, BIN.rapid, `rapid-crosscheck-${name}.sh`)}`)]);
}

function database(scene) {
  scene.db = pg.createDatabase();
  scene.pgServiceFile = path.join(scene.root, 'order/pg_service.conf');
  pg.writeServiceFile(scene.pgServiceFile, CONN, scene.db);
  const tool = path.join(scene.app, 'compare.sh');
  fs.writeFileSync(tool, '#!/bin/sh\necho "result=NG"\nexit 3\n', { mode: 0o755 });
  config(scene, 'rapid-crosscheck.env', [`RAPID_DB_CONN_REF=${CONN}`, `RAPID_COMPARE_COMMAND=${tool} {job_id}`]);
  config(scene, 'final-crosscheck.env', [`FINAL_DB_CONN_REF=${CONN}`, `FINAL_COMPARE_COMMAND=${tool}`, 'FINAL_POLL_INTERVAL_SEC=1', 'FINAL_POLL_LIMIT_SEC=60']);
}

const env = (scene) => ({
  ...process.env, RELAY_GATE_CONFIG_DIR: scene.configDir, RELAY_GATE_ARTIFACT_ROOT: scene.artifactRoot, RELAY_GATE_LOG_DIR: scene.logDir,
  RELAY_GATE_HOME: path.join(REPO, 'facade/bin'), ...(scene.pgServiceFile ? { PGSERVICEFILE: scene.pgServiceFile } : {}),
});

// コマンドを起動し、終わりを待たずに返す(done は終わったときの { status, stdout, stderr })
function start(scene, group, name, args = []) {
  const child = spawn(name === 'relay-gate.sh' ? scene.launcher : path.join(REPO, BIN[group], name), args, { env: env(scene), stdio: ['pipe', 'pipe', 'pipe'] });
  const out = { stdout: '', stderr: '' };
  for (const key of Object.keys(out)) {
    child[key].on('data', (data) => { out[key] += data; });
  }
  scene.children.push(child);
  child.stdin.end('yes\n');
  return { child, done: new Promise((resolve) => { child.on('close', (status) => resolve({ status, ...out })); }) };
}

const command = (scene, group, name, args) => start(scene, group, name, args).done;

async function until(condition, what, seconds = 30) {
  for (let i = 0; i < seconds * 10; i += 1) {
    const value = condition();
    if (value) {
      return value;
    }
    await new Promise((resolve) => { setTimeout(resolve, 100); });
  }
  throw new Error(`timed out waiting for ${what}`);
}

const pause = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });
const read = (file) => (fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null);
const impl = (scene, slot, job) => path.join(scene.app, slot, `${job}.sh`);
const hold = (scene, slot, job) => fs.writeFileSync(`${impl(scene, slot, job)}.hold`, '');
const release = (scene, slot, job) => fs.rmSync(`${impl(scene, slot, job)}.hold`, { force: true });
const exitWith = (scene, slot, job, status) => fs.writeFileSync(`${impl(scene, slot, job)}.exit`, `${status}\n`);
const calls = (scene, slot) => (read(path.join(scene.app, slot, 'calls')) || '').split('\n').slice(0, -1);
const runs = (scene, job) => fs.readdirSync(path.join(scene.artifactRoot, 'facade')).filter((id) => id.includes(`-${job}-`)).sort();
const green = (scene, runId, name) => read(path.join(scene.artifactRoot, 'facade', runId, 'green', name));

// ジョブを動かし、{ runId, result } を返す。呼び出し元と同じく、本番の結果が返るのを待つ
async function job(scene, name) {
  const known = runs(scene, name);
  const result = await command(scene, 'facade', 'relay-gate.sh', [name]);
  const runId = runs(scene, name).find((id) => !known.includes(id));
  assert.ok(runId, `${name} did not start: ${result.status}\n${result.stderr}`);
  return { runId, result };
}

const waitGreen = (scene, runId, name) => until(() => green(scene, runId, name) !== null, `green/${name} of ${runId}`);

// 一時ディレクトリを消す前に、残っている実行をすべて終わらせる
async function cleanup(scene) {
  for (const slot of ['blue', 'green']) {
    for (const name of ['LOAD', 'SUM']) {
      release(scene, slot, name);
    }
  }
  for (const child of scene.children) {
    if (child.exitCode === null) {
      child.kill('SIGTERM');
    }
  }
  const mine = () => spawnSync('pgrep', ['-f', '--', `${scene.artifactRoot}|${scene.app}`], { encoding: 'utf8' }).stdout.trim() === '';
  await until(mine, 'the remaining runs to finish').catch(() => {});
  // 引数に置き場が出ない検証の受け持ちは、記録が片付いたかどうかで終わりを見る
  for (const runId of ['LOAD', 'SUM'].flatMap((name) => runs(scene, name))) {
    await until(() => ['exitcode.txt', 'skipped.txt', 'aborted.txt'].some((name) => green(scene, runId, name) !== null), `green of ${runId}`, 10).catch(() => {});
  }
}

const dump = (scene) => `${runs(scene, '').join('\n')}\n${calls(scene, 'green').join('\n')}\n${read(path.join(scene.logDir, 'facade.sh.log')) || ''}`;

// 検証側の順番の文か(feature の文をまとめて登録するほかの step ファイルが、二重に定義しないために使う)
const TEXTS = new Set(['01', '02', '03', '04', '05'].flatMap((n) => [...fs.readFileSync(path.join(REPO, `features/atdd/SPEC-018-${n}.feature`), 'utf8').matchAll(/^ +(?:Given|When|Then) (.*)$/gm)].map((m) => m[1])));
const owns = (text) => TEXTS.has(text);

module.exports = { owns, create, config, flags, database, start, command, until, pause, hold, release, exitWith, calls, runs, green, job, waitGreen, cleanup, dump, assert, pg };
