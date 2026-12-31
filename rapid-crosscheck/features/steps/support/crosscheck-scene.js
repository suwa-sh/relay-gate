// 速報クロスチェックの 3 コマンドの Scenario の補助。tier BDD・UC BDD・ATDD の step が共有する(step も hook も登録しない)。
// 管理 DB の行は「あるべき状態」(scene.rows)に書き足し、コマンドを起動する直前にまとめて INSERT する(Given の順によらない)。
// 書かれていない列と、外部キーの参照先の行は補う。管理 DB は一時 PostgreSQL、比較ツールは一時ディレクトリの本物のスクリプト。
// 仕様の例示の絶対パス(/opt/compare、/etc/relay-gate)は一時ディレクトリの下に読み替え、出力を戻してから照合する。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawn } = require('node:child_process');
const pg = require('../../../../facade/features/steps/support/temp-postgres');

const BIN = path.resolve(__dirname, '../../../bin');
const CONN_REF = 'relaygate-db';
const RUN = '20260830T113000-JOB001-3f9a1c2e';
const FINAL_ID = '20260830T020000-final-0a1b2c3d';
const KEYS = { slot_executions: ['run_id', 'slot'], final_crosscheck_requests: ['final_crosscheck_id'] };

function create(root, options = {}) {
  const scene = {
    root,
    configDir: options.configDir || path.join(root, 'config'),
    logDir: options.logDir || path.join(root, 'crosscheck-log'),
    artifactRoot: options.artifactRoot || path.join(root, 'artifacts'),
    connRef: options.connRef || CONN_REF,
    db: options.db || null,
    keepConfig: options.keepConfig || false,
    mode: 'background',
    env: { RAPID_DB_CONN_REF: CONN_REF, RAPID_COMPARE_COMMAND: '/opt/compare/compare.sh {job_id}' },
    envText: null,
    envMissing: false,
    dbStopped: false,
    now: null,
    rows: { parallel_runs: new Map(), slot_executions: new Map(), rapid_runs: new Map(), rapid_crosscheck_requests: new Map() },
    run: RUN,
    results: [],
    seeded: false,
    afterSeed: [],
    children: [],
  };
  for (const dir of [scene.configDir, scene.logDir, scene.artifactRoot, path.join(root, 'opt/compare')]) {
    fs.mkdirSync(dir, { recursive: true });
  }
  writeTool(scene, 'compare.sh', { exit: 0 });
  return scene;
}

const jobOf = (runId) => runId.slice(16, -9);
const sandbox = (scene, text) => text.replace(/\/opt\/compare/g, path.join(scene.root, 'opt/compare'));
const unsandbox = (scene, text) => text.split(path.join(scene.root, 'opt')).join('/opt').split(scene.configDir).join('$RELAY_GATE_CONFIG_DIR');

// ---- 比較ツール ----

// exit・stdout・stderr を返すスクリプト。echoArgs なら受け取った引数を 1 行 1 引数で出す。before は出力の前に動かす行
function writeTool(scene, name, { exit = 0, stdout = '', stderr = '', echoArgs = false, before = [], mode = 0o755 } = {}) {
  const file = path.join(scene.root, 'opt/compare', name);
  fs.rmSync(file, { force: true });
  fs.writeFileSync(`${file}.stdout`, stdout);
  fs.writeFileSync(`${file}.stderr`, stderr);
  fs.writeFileSync(file, [
    '#!/usr/bin/env bash', 'echo "$#" >>"$0.calls"', 'printf "%s\\0" "$@" >"$0.args"', ...before,
    echoArgs ? 'printf "%s\\n" "$@"' : 'cat "$0.stdout"', 'cat "$0.stderr" >&2', `exit ${exit}`, '',
  ].join('\n'), { mode });
  return file;
}

function toolCalls(scene) {
  const dir = path.join(scene.root, 'opt/compare');
  return fs.readdirSync(dir).filter((name) => name.endsWith('.calls'))
    .reduce((count, name) => count + fs.readFileSync(path.join(dir, name), 'utf8').split('\n').length - 1, 0);
}

function toolArgs(scene, name) {
  return fs.readFileSync(path.join(scene.root, 'opt/compare', `${name}.args`), 'utf8').split('\0').slice(0, -1);
}

// ---- 管理 DB ----

function row(scene, table, runId, values = {}, slot = '') {
  const key = `${runId}/${slot}`;
  const rows = scene.rows[table];
  rows.set(key, { ...rows.get(key), run_id: runId, ...(slot ? { slot } : {}), ...values });
  return rows.get(key);
}

function database(scene) {
  scene.db = scene.db || pg.createDatabase();
  return scene.db;
}

const literal = (value) => (value === null || value === undefined ? 'NULL' : `'${String(value).replace(/'/g, "''")}'`);

function insert(scene, table, values) {
  const names = Object.keys(values);
  pg.query(database(scene), `INSERT INTO ${table} (${names.join(', ')}) VALUES (${names.map((name) => literal(values[name])).join(', ')})`);
}

function completionOf(run, request) {
  const sides = [run.blue_status, run.green_status];
  if (request) {
    return 'REQUEST_CREATED';
  }
  if (sides.includes('FAILED')) {
    return 'ANY_FAILED';
  }
  const done = sides.filter((side) => side).length;
  return ['PENDING', 'ONE_COMPLETED', 'BOTH_SUCCEEDED'][done];
}

function seed(scene) {
  if (scene.seeded || scene.dbStopped) {
    return;
  }
  scene.seeded = true;
  database(scene);
  const { parallel_runs: runs, rapid_runs: rapid, rapid_crosscheck_requests: requests, slot_executions: slots } = scene.rows;
  for (const { run_id: runId } of [...rapid.values(), ...requests.values(), ...slots.values()]) {
    row(scene, 'parallel_runs', runId);
  }
  for (const { run_id: runId } of requests.values()) {
    if (!rapid.has(`${runId}/`)) {
      row(scene, 'rapid_runs', runId, { blue_status: 'SUCCEEDED', green_status: 'SUCCEEDED' });
    }
  }
  for (const run of [...runs.values()].sort((a, b) => (a.parent_run_id ? 1 : 0) - (b.parent_run_id ? 1 : 0))) {
    if (run.parent_run_id && !runs.has(`${run.parent_run_id}/`)) {
      insert(scene, 'parallel_runs', { run_id: run.parent_run_id, job_id: jobOf(run.parent_run_id), parameters: '[]', execution_spec_uri: 'x', status: 'COMPLETED', requested_at: '2026-08-30T11:00:00' });
    }
    insert(scene, 'parallel_runs', { job_id: jobOf(run.run_id), parameters: '[]', execution_spec_uri: `facade/${run.run_id}/execution-spec.json`, status: 'COMPLETED', requested_at: '2026-08-30T11:30:00', ...run });
  }
  for (const slot of slots.values()) {
    insert(scene, 'slot_executions', { mode: slot.slot === 'blue' ? 'foreground' : 'background', artifact_dir: `facade/${slot.run_id}/${slot.slot}`, status: 'RUNNING', started_at: '2026-08-30T11:30:05', ...slot });
  }
  for (const run of rapid.values()) {
    const at = Object.fromEntries(['blue', 'green'].filter((side) => run[`${side}_status`]).map((side) => [`${side}_completed_at`, '2026-08-30T11:44:00']));
    insert(scene, 'rapid_runs', { completion_status: completionOf(run, requests.has(`${run.run_id}/`)), ...at, ...run });
  }
  for (const request of requests.values()) {
    fs.mkdirSync(path.join(scene.artifactRoot, 'facade', request.run_id), { recursive: true });
    insert(scene, 'rapid_crosscheck_requests', { job_id: jobOf(request.run_id), parameters: '[]', blue_exit_code: 0, green_exit_code: 0, status: 'REQUESTED', requested_at: '2026-08-30T11:45:10', ...request });
  }
  if (pg.query(scene.db, 'SELECT 1 FROM final_crosscheck_requests').length === 0) {
    insert(scene, 'final_crosscheck_requests', { final_crosscheck_id: FINAL_ID, status: 'REQUESTED', requested_at: '2026-08-30T02:00:00' });
  }
  for (const action of scene.afterSeed) {
    action();
  }
  pg.query(scene.db, `ALTER DATABASE ${scene.db.dbname} SET log_statement = 'all'`);
  scene.finalBefore = table(scene, 'final_crosscheck_requests');
  scene.connectionsBefore = pg.connections(scene.db).length;
}

// 表の行を JSON で読む(日時は ISO 8601)
function table(scene, name) {
  const order = (KEYS[name] || ['run_id']).join(', ');
  return pg.query(database(scene), `SELECT row_to_json(t) FROM (SELECT * FROM ${name} ORDER BY ${order}) AS t`).map((line) => JSON.parse(line));
}

function read(scene, name, runId = scene.run, slot = null) {
  return table(scene, name).find((r) => r.run_id === runId && (!slot || r.slot === slot)) || null;
}

// 依頼が取り出された(CLAIMED になった)のと同じトランザクションで、依頼を values の状態にする(ほかの操作との競合を起こす)
function changeOnClaim(scene, values) {
  const sets = Object.entries(values).map(([name, value]) => `${name} = ${literal(value)}`).join(', ');
  scene.afterSeed.push(() => {
    pg.query(scene.db, `CREATE FUNCTION change_on_claim() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN UPDATE rapid_crosscheck_requests SET ${sets} WHERE run_id = NEW.run_id; RETURN NULL; END $$`);
    pg.query(scene.db, `CREATE TRIGGER change_on_claim AFTER UPDATE ON rapid_crosscheck_requests FOR EACH ROW
      WHEN (OLD.status = 'REQUESTED' AND NEW.status = 'CLAIMED' AND NEW.started_at IS NULL) EXECUTE FUNCTION change_on_claim()`);
  });
}

// 表への書き込み(operation … INSERT / UPDATE)を SQL エラーにする
function failWrites(scene, name, operation) {
  scene.afterSeed.push(() => {
    pg.query(scene.db, `CREATE FUNCTION refuse_${name}() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'refused'; END $$`);
    pg.query(scene.db, `CREATE TRIGGER refuse BEFORE ${operation} ON ${name} FOR EACH ROW EXECUTE FUNCTION refuse_${name}()`);
  });
}

function allowWrites(scene, name) {
  pg.query(scene.db, `DROP TRIGGER refuse ON ${name}`);
}

// ---- 起動 ----

function writeConfig(scene) {
  if (scene.keepConfig) {
    return;
  }
  fs.writeFileSync(path.join(scene.configDir, 'feature-flag.env'), `RAPID_CROSSCHECK_MODE=${scene.mode}\n`);
  const file = path.join(scene.configDir, 'rapid-crosscheck.env');
  if (scene.envMissing) {
    fs.rmSync(file, { force: true });
    return;
  }
  const text = scene.envText || Object.entries(scene.env).filter(([, value]) => value !== null).map(([key, value]) => `${key}=${value}\n`).join('');
  fs.writeFileSync(file, sandbox(scene, text));
}

function environment(scene) {
  const env = {
    ...process.env, TZ: 'UTC', RELAY_GATE_CONFIG_DIR: scene.configDir, RELAY_GATE_LOG_DIR: scene.logDir,
    RELAY_GATE_ARTIFACT_ROOT: scene.artifactRoot, PGSERVICEFILE: path.join(scene.root, 'crosscheck-pg-service.conf'),
  };
  delete env.RELAY_GATE_NOW;
  delete env.RELAY_GATE_HOME;
  if (scene.now) {
    env.RELAY_GATE_NOW = scene.now;
  }
  const stopped = { host: path.join(scene.root, 'no-such-socket'), port: 5432, user: 'nobody', dbname: 'none' };
  pg.writeServiceFile(env.PGSERVICEFILE, scene.connRef, scene.dbStopped ? stopped : database(scene));
  return env;
}

function start(scene, name, args) {
  seed(scene);
  writeConfig(scene);
  const child = spawn(path.join(BIN, name), args, { env: environment(scene), stdio: ['ignore', 'pipe', 'pipe'], detached: true });
  scene.children.push(child);
  const run = { child, name, stdout: '', stderr: '' };
  child.stdout.on('data', (chunk) => { run.stdout += chunk; });
  child.stderr.on('data', (chunk) => { run.stderr += chunk; });
  run.done = new Promise((resolve) => {
    child.on('close', (status) => {
      Object.assign(run, { status, stdout: unsandbox(scene, run.stdout), stderr: unsandbox(scene, run.stderr) });
      run.lines = run.stdout.split('\n').slice(0, -1);
      run.errors = run.stderr.split('\n').slice(0, -1);
      scene.results.push(run);
      scene.result = run;
      // 期待の確かめ自身も管理 DB につなぐので、コマンドが終わった時点で数える
      scene.connectionsMade = scene.dbStopped ? 0 : pg.connections(scene.db).length - scene.connectionsBefore;
      resolve(run);
    });
  });
  return run;
}

function exec(scene, name, args) {
  return start(scene, name, args).done;
}

function cleanup(scene) {
  for (const child of scene.children) {
    if (child.exitCode === null && child.signalCode === null) {
      try {
        process.kill(-child.pid, 'SIGKILL');
      } catch {
        // 先に終わった
      }
    }
  }
}

function log(scene, name) {
  const file = path.join(scene.logDir, `${name}.log`);
  return fs.existsSync(file) ? unsandbox(scene, fs.readFileSync(file, 'utf8')) : '';
}

function logs(scene) {
  return fs.readdirSync(scene.logDir).map((name) => log(scene, name.replace(/\.log$/, ''))).join('');
}

function dump(scene) {
  return scene.results.map((r) => `${r.name}: status=${r.status}\n--- stdout\n${r.stdout}--- stderr\n${r.stderr}`).join('') + `--- log\n${logs(scene)}`;
}

function assertLogged(scene, text) {
  assert.ok(logs(scene).split('\n').some((line) => line.endsWith(` ${text}`)), `${text}\n${dump(scene)}`);
}

module.exports = {
  RUN, CONN_REF, BIN, create, sandbox, writeTool, toolCalls, toolArgs, row, database, seed, table, read, changeOnClaim, failWrites, allowWrites,
  start, exec, cleanup, log, logs, dump, assertLogged,
};
