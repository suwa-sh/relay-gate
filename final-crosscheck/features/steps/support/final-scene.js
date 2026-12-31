// 確報クロスチェックの 2 コマンドの Scenario の補助。tier BDD・UC BDD・ATDD の step が共有する(step も hook も登録しない)。
// 管理 DB は一時 PostgreSQL、比較ツールは一時ディレクトリの本物のスクリプト(書き方は速報の crosscheck-scene.js と共有)。
// 仕様の例示の絶対パス(/opt/compare、/etc/relay-gate)は一時ディレクトリの下に読み替え、出力を戻してから照合する。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawn } = require('node:child_process');
const pg = require('../../../../facade/features/steps/support/temp-postgres');
const { writeTool, toolCalls, toolArgs } = require('../../../../rapid-crosscheck/features/steps/support/crosscheck-scene');

const ROOT = path.resolve(__dirname, '../../../..');
const ID = '20260830T210000-final-7b2c9e1f';
const ID_FORM = /^[0-9]{8}T[0-9]{6}-final-[0-9a-f]{8}$/;
const CONN_REF = 'relaygate-db';

function create(root) {
  const scene = {
    root,
    configDir: path.join(root, 'final-config'),
    logDir: path.join(root, 'final-log'),
    artifactRoot: path.join(root, 'final-artifacts'),
    db: null,
    dbStopped: false,
    env: { FINAL_DB_CONN_REF: CONN_REF, FINAL_COMPARE_COMMAND: '/opt/compare/stub-ok.sh' },
    envText: null,
    envMissing: false,
    now: null,
    afterRegister: null,
    results: [],
    children: [],
  };
  for (const dir of [scene.configDir, path.join(scene.artifactRoot, 'facade'), path.join(root, 'opt/compare')]) {
    fs.mkdirSync(dir, { recursive: true });
  }
  writeTool(scene, 'stub-ok.sh', { exit: 0 });
  return scene;
}

const sandbox = (scene, text) => text.replace(/\/opt\/compare/g, path.join(scene.root, 'opt/compare')).replace(/\/etc\/relay-gate/g, scene.configDir);
const unsandbox = (scene, text) => text.split(path.join(scene.root, 'opt')).join('/opt').split(scene.configDir).join('$RELAY_GATE_CONFIG_DIR');

// ---- 比較ツール ----

// 止められるまで待つ比較ツール(止められたら、終了コード 143 で終わる)
function writeWaitingTool(scene, name) {
  return writeTool(scene, name, { before: ['echo "$$" >"$0.pid"', 'exec sleep 60'] });
}

async function until(condition, what) {
  for (let i = 0; i < 300; i += 1) {
    const value = condition();
    if (value) {
      return value;
    }
    await new Promise((resolve) => { setTimeout(resolve, 50); });
  }
  throw new Error(`timed out waiting for ${what}`);
}

function waitingPid(scene) {
  const dir = path.join(scene.root, 'opt/compare');
  return until(() => fs.readdirSync(dir).filter((name) => name.endsWith('.pid')).map((name) => Number(fs.readFileSync(path.join(dir, name), 'utf8')))[0],
    'the compare tool to start');
}

async function stopTool(scene) {
  process.kill(await waitingPid(scene), 'SIGTERM');
}

// ---- 管理 DB ----

function database(scene) {
  scene.db = scene.db || pg.createDatabase();
  return scene.db;
}

const sqlValue = (value) => (value === null || value === undefined ? 'NULL' : `'${String(value).replace(/'/g, "''")}'`);

function insert(scene, values = {}) {
  const row = { final_crosscheck_id: ID, status: 'REQUESTED', requested_at: '2026-08-30T21:00:00', ...values };
  if (row.status === 'CLAIMED' && !row.worker_id) {
    row.worker_id = 'final-worker-01';
  }
  const names = Object.keys(row);
  pg.query(database(scene), `INSERT INTO final_crosscheck_requests (${names.join(', ')}) VALUES (${names.map((name) => sqlValue(row[name])).join(', ')})`);
  return row.final_crosscheck_id;
}

function update(scene, id, values) {
  const sets = Object.entries(values).map(([name, value]) => `${name} = ${sqlValue(value)}`).join(', ');
  pg.query(database(scene), `UPDATE final_crosscheck_requests SET ${sets} WHERE final_crosscheck_id = '${id}'`);
}

// 依頼の行(登録の順。日時は ISO 8601)
function rows(scene) {
  return pg.query(database(scene), 'SELECT row_to_json(t) FROM (SELECT * FROM final_crosscheck_requests ORDER BY requested_at, final_crosscheck_id) AS t')
    .map((line) => JSON.parse(line));
}

const latest = (scene) => rows(scene).at(-1) || null;

// 依頼が取り出されたのと同じトランザクションで、依頼を values の状態にする(ほかの操作との競合を起こす)
function changeOnClaim(scene, values) {
  const sets = Object.entries(values).map(([name, value]) => `${name} = ${sqlValue(value)}`).join(', ');
  pg.query(database(scene), `CREATE FUNCTION change_on_claim() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN UPDATE final_crosscheck_requests SET ${sets} WHERE final_crosscheck_id = NEW.final_crosscheck_id; RETURN NULL; END $$`);
  pg.query(scene.db, `CREATE TRIGGER change_on_claim AFTER UPDATE ON final_crosscheck_requests FOR EACH ROW
    WHEN (OLD.status = 'REQUESTED' AND NEW.status = 'CLAIMED') EXECUTE FUNCTION change_on_claim()`);
}

// 速報側の表に、run を count 件ずつ置く
function insertRapidRows(scene, count) {
  for (let i = 0; i < count; i += 1) {
    const run = `'20260830T11300${i}-JOB001-3f9a1c2e'`;
    pg.query(database(scene), `INSERT INTO parallel_runs (run_id, job_id, parameters, execution_spec_uri, status, requested_at) VALUES (${run}, 'JOB001', '[]', 'x', 'COMPLETED', '2026-08-30T11:30:00');
      INSERT INTO rapid_runs (run_id, blue_status, green_status, completion_status) VALUES (${run}, 'SUCCEEDED', 'SUCCEEDED', 'REQUEST_CREATED');
      INSERT INTO rapid_crosscheck_requests (run_id, job_id, parameters, blue_exit_code, green_exit_code, status, requested_at) VALUES (${run}, 'JOB001', '[]', 0, 0, 'REQUESTED', '2026-08-30T11:45:10')`);
  }
  scene.rapidBefore = rapidRows(scene);
}

function rapidRows(scene) {
  return ['parallel_runs', 'rapid_runs', 'rapid_crosscheck_requests', 'slot_executions', 'monitor_records']
    .map((table) => pg.query(database(scene), `SELECT row_to_json(t) FROM ${table} AS t ORDER BY 1::text`));
}

// ---- 起動 ----

function writeConfig(scene) {
  const file = path.join(scene.configDir, 'final-crosscheck.env');
  if (scene.envMissing) {
    return;
  }
  const text = scene.envText || Object.entries(scene.env).filter(([, value]) => value !== null).map(([key, value]) => `${key}=${value}\n`).join('');
  fs.writeFileSync(file, sandbox(scene, text));
}

function environment(scene) {
  const env = {
    ...process.env, TZ: 'UTC', RELAY_GATE_CONFIG_DIR: scene.configDir, RELAY_GATE_LOG_DIR: scene.logDir,
    RELAY_GATE_ARTIFACT_ROOT: scene.artifactRoot, PGSERVICEFILE: path.join(scene.root, 'final-pg-service.conf'),
  };
  delete env.RELAY_GATE_NOW;
  delete env.RELAY_GATE_HOME;
  if (scene.now) {
    env.RELAY_GATE_NOW = scene.now;
  }
  const stopped = { host: path.join(scene.root, 'no-such-socket'), port: 5432, user: 'nobody', dbname: 'none' };
  pg.writeServiceFile(env.PGSERVICEFILE, CONN_REF, scene.dbStopped ? stopped : database(scene));
  return env;
}

function launch(scene, name, file, args) {
  writeConfig(scene);
  database(scene);
  const connectionsBefore = pg.connections(scene.db).length;
  scene.rowsBefore = rows(scene);
  const child = spawn(file, args, { env: environment(scene), stdio: ['ignore', 'pipe', 'pipe'], detached: true });
  scene.children.push(child);
  const run = { child, name, stdout: '', stderr: '' };
  const beforeOwn = pg.connections(scene.db).length - connectionsBefore;
  child.stdout.on('data', (chunk) => { run.stdout += chunk; });
  child.stderr.on('data', (chunk) => { run.stderr += chunk; });
  run.done = new Promise((resolve) => {
    child.on('close', (status) => {
      Object.assign(run, { status, stdout: unsandbox(scene, run.stdout), stderr: unsandbox(scene, run.stderr) });
      run.lines = run.stdout.split('\n').slice(0, -1);
      run.errors = run.stderr.split('\n').slice(0, -1);
      // 期待の確かめ自身も管理 DB につなぐので、コマンドが終わった時点で数える
      run.connections = pg.connections(scene.db).length - connectionsBefore - beforeOwn;
      scene.results.push(run);
      scene.result = run;
      resolve(run);
    });
  });
  return run;
}

function start(scene, name, args) {
  const tier = name === 'validate-config.sh' ? 'facade' : 'final-crosscheck';
  const run = launch(scene, name, path.join(ROOT, tier, 'bin', name), args.map((arg) => sandbox(scene, arg)));
  if (name === 'final-crosscheck-runner.sh' && scene.afterRegister) {
    run.updated = updateLater(scene, run);
  }
  return run;
}

// runner が登録した依頼を、3 秒後に終わらせる(worker の代わり)
async function updateLater(scene, run) {
  const count = scene.rowsBefore.length;
  const row = await until(() => run.status !== undefined || (rows(scene).length > count && latest(scene)), 'the runner to register a request');
  if (row === true) {
    return;
  }
  await new Promise((resolve) => { setTimeout(resolve, 3000); });
  assert.equal(run.status, undefined, `the runner ended before the request did\n${run.stdout}${run.stderr}`);
  update(scene, row.final_crosscheck_id, scene.afterRegister);
}

async function exec(scene, name, args = []) {
  const run = start(scene, name, args);
  await run.updated;
  return run.done;
}

// 保存された結果を返す処理だけを、置いてある依頼に対して動かす(runner は、自分が登録した依頼しか返さない)
function relay(scene, id) {
  const src = path.join(ROOT, 'final-crosscheck/src');
  const script = [
    'set -euo pipefail', `for file in domain/{visible_text,relay_gate_clock,final_crosscheck} repository/env_file gateway/{execution_log,rdb_client} \\`,
    '  repository/{final_request_repo,background_progress} usecase/{command_config,final_config,wait_for_background,wait_for_result}; do source "$1/$file.sh"; done',
    'execution_log_open final-crosscheck-runner.sh "$RELAY_GATE_LOG_DIR"', 'wait_for_result_load_config "$RELAY_GATE_CONFIG_DIR"',
    'FINAL_CROSSCHECK_ID="$2"', 'wait_for_result_relay',
  ].join('\n');
  return launch(scene, 'final-crosscheck-runner.sh', 'bash', ['-c', script, 'relay', src, id]).done;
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

function logs(scene) {
  if (!fs.existsSync(scene.logDir)) {
    return [];
  }
  const text = fs.readdirSync(scene.logDir).map((name) => fs.readFileSync(path.join(scene.logDir, name), 'utf8')).join('');
  return unsandbox(scene, text).split('\n').slice(0, -1);
}

function dump(scene) {
  return scene.results.map((r) => `${r.name}: status=${r.status}\n--- stdout\n${r.stdout}--- stderr\n${r.stderr}`).join('') + `--- log\n${logs(scene).join('\n')}`;
}

module.exports = {
  ID, ID_FORM, create, writeTool, writeWaitingTool, toolCalls, toolArgs, waitingPid, stopTool, until, database, insert, update, rows, latest, changeOnClaim,
  insertRapidRows, rapidRows, start, exec, relay, cleanup, logs, dump,
};
