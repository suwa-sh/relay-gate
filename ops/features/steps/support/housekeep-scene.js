// 古い記録の削除(housekeep.sh)の Scenario の補助。tier BDD・UC BDD・ATDD の step が共有する(step も hook も登録しない)。
// 実行(run)は「あるべき状態」(scene.runs)に書き足し、起動する直前にまとめてファイルと管理 DB へ書く(Given の順によらない)。
// 管理 DB は一時 PostgreSQL。ハウスキープ専用ロール housekeep_del(SELECT と DELETE だけ)で接続させる。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const anomaly = require('./anomaly-scene');
const pg = require('../../../../facade/features/steps/support/temp-postgres');

const HOUSEKEEP = path.resolve(__dirname, '../../../bin/housekeep.sh');
const CONN_REF = 'relay_gate_housekeep';
const ROLE = 'housekeep_del';
const RUN_TABLES = ['monitor_records', 'rapid_crosscheck_requests', 'rapid_runs', 'slot_executions', 'parallel_runs'];
const STUBBED = { mv: spawnSync('bash', ['-c', 'command -v mv'], { encoding: 'utf8' }).stdout.trim() };

function create(root, options = {}) {
  const scene = anomaly.create(root, options);
  Object.assign(scene, {
    configDir: options.configDir || path.join(root, 'config'),
    logDir: options.logDir || path.join(root, 'housekeep-log'),
    mode: 'off',
    retention: null, // HOUSEKEEP_RETENTION_DAYS の行(文字列)
    connRef: null, // HOUSEKEEP_DB_CONN_REF の行(文字列)
    envExtra: [],
    noEnvFile: false,
    flagExtra: [],
    finalEnv: null, // final-crosscheck.env の行の配列。'unreadable' … 読み取り権限が無い
    dbStopped: false,
    now: '2026-11-28T12:00:00Z',
    runs: {},
    finals: [],
    last: null,
    locked: [],
    results: [],
  });
  fs.mkdirSync(scene.configDir, { recursive: true });
  return scene;
}

function pendingPath(scene, name = '') {
  return path.join(scene.artifactRoot, 'housekeep-pending', name);
}

function markPath(scene, name) {
  return path.join(scene.artifactRoot, 'hang-detector-notified', name);
}

// ---- run の、あるべき状態 ----

// dir: 成果物(null … ディレクトリが無い)。spec は execution-spec.json(null … 無い、文字列 … その中身)、
//      files は「role/ファイル名」→ 更新日時(ローカル時刻の文字列)、emptyRoles は中身の無い role ディレクトリ
// rows: 管理 DB の行(null … 無い)
function runOf(scene, runId) {
  scene.last = runId;
  scene.runs[runId] = scene.runs[runId] || { dir: null, rows: null };
  return scene.runs[runId];
}

function dirOf(scene, runId) {
  const run = runOf(scene, runId);
  run.dir = run.dir || { spec: { mode: 'off', parent: null, roles: {} }, files: {}, emptyRoles: [], text: {}, lock: null };
  return run.dir;
}

function rowsOf(scene, runId) {
  const run = runOf(scene, runId);
  run.rows = run.rows || { parent: null, parallel: ['COMPLETED', null], slots: {}, request: null, rapidRun: true, monitor: false };
  return run.rows;
}

const ROLES = { blue: 'foreground', green: 'background' };

// すべて終端した実行(成果物と管理 DB の行)。completed_at の最大が latest
function finished(scene, runId, latest, { parent = null, rows = true, mode = 'background' } = {}) {
  const dir = dirOf(scene, runId);
  Object.assign(dir.spec, { mode, parent, roles: { ...ROLES } });
  dir.files = { 'blue/exitcode.txt': latest, 'green/exitcode.txt': latest };
  if (rows) {
    Object.assign(rowsOf(scene, runId), {
      parent,
      parallel: ['COMPLETED', latest],
      slots: { blue: ['foreground', 'SUCCEEDED', latest], green: ['background', 'SUCCEEDED', latest] },
      request: ['SUCCEEDED', latest],
    });
  }
}

function utimes(file, local) {
  const at = new Date(`${local}Z`);
  fs.utimesSync(file, at, at);
}

function writeRun(scene, runId, { dir }) {
  if (!dir) {
    return;
  }
  const root = anomaly.runDir(scene, runId);
  fs.mkdirSync(root, { recursive: true });
  if (typeof dir.spec === 'string') {
    anomaly.write(path.join(root, 'execution-spec.json'), dir.spec);
  } else if (dir.spec) {
    const slots = Object.fromEntries(Object.entries(dir.spec.roles).map(([role, mode]) => [role, { mode, hang_detect_limit_minutes: 60 }]));
    const spec = { run_id: runId, parent_run_id: dir.spec.parent, rapid_crosscheck_mode: dir.spec.mode, slots };
    anomaly.write(path.join(root, 'execution-spec.json'), JSON.stringify(spec));
  }
  for (const role of dir.emptyRoles) {
    fs.mkdirSync(path.join(root, role), { recursive: true });
  }
  for (const [name, at] of Object.entries(dir.files)) {
    anomaly.write(path.join(root, name), dir.text[name] || '0\n');
    utimes(path.join(root, name), at);
  }
  if (dir.lock) {
    anomaly.write(path.join(root, 'running.lock'), 'blue\n');
    utimes(path.join(root, 'running.lock'), dir.lock.at);
    if (dir.lock.held) {
      anomaly.holdLock(scene, path.join(root, 'running.lock'));
    }
  }
}

function mark(scene, name) {
  anomaly.write(markPath(scene, name), 'NOTIFIED\n');
}

// ---- 管理 DB ----

// db: 使うデータベース(省くと新しく作る)。ハウスキープ専用ロールに権限を付ける
function database(scene, db) {
  if (!scene.db) {
    scene.db = db || pg.createDatabase();
    const tables = [...RUN_TABLES, 'final_crosscheck_requests'].join(', ');
    pg.query(scene.db, `DO $$ BEGIN CREATE ROLE ${ROLE} LOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$; GRANT SELECT, DELETE ON ${tables} TO ${ROLE}`);
  }
  return scene.db;
}

function text(value) {
  return value === null || value === undefined ? 'NULL' : `'${value}'`;
}

function insertRun(scene, runId, rows) {
  const job = runId.slice(16, -9);
  const requested = rows.requested || '2026-06-01T10:00:00';
  const sql = [`INSERT INTO parallel_runs (run_id, parent_run_id, job_id, parameters, execution_spec_uri, status, requested_at, completed_at)
    VALUES ('${runId}', ${text(rows.parent)}, '${job}', '[]', '', '${rows.parallel[0]}', '${requested}', ${text(rows.parallel[1])})`];
  for (const [slot, [mode, status, completed]] of Object.entries(rows.slots)) {
    sql.push(`INSERT INTO slot_executions (run_id, slot, mode, artifact_dir, status, started_at, completed_at)
      VALUES ('${runId}', '${slot}', '${mode}', '', '${status}', '${requested}', ${text(completed)})`);
  }
  if (rows.rapidRun) {
    sql.push(`INSERT INTO rapid_runs (run_id, completion_status) VALUES ('${runId}', 'BOTH_SUCCEEDED')`);
  }
  if (rows.request) {
    sql.push(`INSERT INTO rapid_crosscheck_requests (run_id, job_id, parameters, blue_exit_code, green_exit_code, status, requested_at, completed_at)
      VALUES ('${runId}', '${job}', '[]', 0, 0, '${rows.request[0]}', '${requested}', ${text(rows.request[1])})`);
  }
  if (rows.monitor) {
    sql.push(`INSERT INTO monitor_records (run_id, role, target_type, job_id, monitor_status, started_at, elapsed_minutes, hang_detect_limit_minutes, judged_at)
      VALUES ('${runId}', 'green', 'background_slot', '${job}', 'COMPLETED', '${requested}', 1, 60, '${requested}')`);
  }
  pg.query(database(scene), sql.join(';\n'));
}

function addFinal(scene, id, status, completed) {
  scene.finals.push({ id, status, completed });
}

function rowCounts(scene, runId) {
  return pg.query(database(scene), RUN_TABLES.map((table) => `SELECT '${table}', count(*) FROM ${table} WHERE run_id = '${runId}'`).join(' UNION ALL ')).sort();
}

function finalExists(scene, id) {
  return pg.query(database(scene), `SELECT 1 FROM final_crosscheck_requests WHERE final_crosscheck_id = '${id}'`).length === 1;
}

function dumpDatabase(scene) {
  return scene.db ? [...RUN_TABLES, 'final_crosscheck_requests'].map((table) => pg.query(scene.db, `SELECT * FROM ${table} ORDER BY 1, 2`)) : [];
}

// 行の削除の途中で、管理 DB がエラーを返すようにする
function failDelete(scene, runId) {
  pg.query(database(scene), `CREATE OR REPLACE FUNCTION fail_delete() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
    IF OLD.run_id = '${runId}' THEN RAISE EXCEPTION 'stub failure'; END IF; RETURN OLD; END $$;
    CREATE OR REPLACE TRIGGER fail_delete BEFORE DELETE ON slot_executions FOR EACH ROW EXECUTE FUNCTION fail_delete()`);
}

// 行を消したセッションのロールを記録する
function recordDeleteRole(scene) {
  pg.query(database(scene), `CREATE TABLE delete_roles (role text);
    CREATE FUNCTION record_role() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER AS $$ BEGIN
      INSERT INTO delete_roles VALUES (session_user); RETURN OLD; END $$;
    CREATE TRIGGER record_role BEFORE DELETE ON parallel_runs FOR EACH ROW EXECUTE FUNCTION record_role()`);
}

// ---- 起動 ----

// 置き場への rename の直前に shell を差し込む(本物の mv を最後に呼ぶ)
function stubMove(scene, shell) {
  fs.mkdirSync(scene.binDir, { recursive: true });
  fs.writeFileSync(path.join(scene.binDir, 'mv'), `#!/bin/bash\n${shell}\nexec ${STUBBED.mv} "$@"\n`, { mode: 0o755 });
}

function writeConfig(scene) {
  const put = (name, lines) => fs.writeFileSync(path.join(scene.configDir, name), lines.map((line) => `${line}\n`).join(''));
  if (!scene.noEnvFile) {
    put('housekeep.env', [scene.retention, scene.connRef, ...scene.envExtra].filter((line) => line !== null));
  }
  put('feature-flag.env', [`RAPID_CROSSCHECK_MODE=${scene.mode}`, ...scene.flagExtra]);
  if (scene.finalEnv === 'unreadable') {
    put('final-crosscheck.env', ['FINAL_DB_CONN_REF=relay_gate_final']);
    lock(scene, path.join(scene.configDir, 'final-crosscheck.env'), 0o000);
  } else if (scene.finalEnv) {
    put('final-crosscheck.env', scene.finalEnv);
  }
}

// 起動の間だけ、権限を落とす
function lock(scene, target, mode) {
  assert.notEqual(process.getuid(), 0, 'environment: root can delete anything; run the tests as a non-root user');
  scene.locked.push([target, mode]);
}

function prepare(scene) {
  writeConfig(scene);
  const runs = Object.entries(scene.runs);
  for (const [runId, run] of runs) {
    writeRun(scene, runId, run);
  }
  // 外部キーのため、親から順に入れる
  for (const [runId, run] of runs.sort(([a], [b]) => (a < b ? -1 : 1))) {
    if (run.rows) {
      insertRun(scene, runId, run.rows);
      run.counts = rowCounts(scene, runId);
    }
  }
  for (const { id, status, completed } of scene.finals) {
    pg.query(database(scene), `INSERT INTO final_crosscheck_requests (final_crosscheck_id, status, requested_at, completed_at)
      VALUES ('${id}', '${status}', '2026-05-01T21:00:00', ${text(completed)})`);
  }
  scene.prepared = true;
}

function unsandbox(scene, output) {
  return output.split(scene.artifactRoot).join('/var/relay-gate').split(scene.configDir).join('/etc/relay-gate');
}

// 1 回起動する。結果は scene.result と scene.results(起動した順)
function housekeep(scene, args = []) {
  if (!scene.prepared) {
    prepare(scene);
  }
  const service = path.join(scene.root, 'housekeep-pg-service.conf');
  const stopped = { host: path.join(scene.root, 'no-such-socket'), port: 5432, dbname: 'none' };
  pg.writeServiceFile(service, CONN_REF, { ...(scene.dbStopped ? stopped : database(scene)), user: ROLE });
  const env = {
    ...process.env,
    PATH: `${scene.binDir}:${process.env.PATH}`,
    TZ: 'UTC',
    RELAY_GATE_NOW: scene.now,
    RELAY_GATE_ARTIFACT_ROOT: scene.artifactRoot,
    RELAY_GATE_CONFIG_DIR: scene.configDir,
    RELAY_GATE_LOG_DIR: scene.logDir,
    PGSERVICEFILE: service,
  };
  for (const [target, mode] of scene.locked) {
    fs.chmodSync(target, mode);
  }
  const proc = spawnSync(HOUSEKEEP, args, { encoding: 'utf8', env });
  spawnSync('chmod', ['-R', 'u+rwX', scene.artifactRoot, scene.configDir]);
  scene.locked = [];
  return record(scene, proc);
}

// 起動の結果を控える(標準出力と標準エラーの置き場は、仕様の例示のパスに読み替える)
function record(scene, proc) {
  const stdout = unsandbox(scene, proc.stdout);
  const stderr = unsandbox(scene, proc.stderr);
  scene.result = { status: proc.status, stdout, stderr, lines: stderr.split('\n').slice(0, -1), stdoutLines: stdout.split('\n').slice(0, -1) };
  scene.results.push(scene.result);
  return scene.result;
}

function dump(scene) {
  return scene.results.map((r, i) => `housekeep ${i + 1}: status=${r.status}\n${r.stdout}${r.stderr}`).join('');
}

function log(scene) {
  const file = path.join(scene.logDir, 'housekeep.sh.log');
  return fs.existsSync(file) ? unsandbox(scene, fs.readFileSync(file, 'utf8')) : '';
}

function connections(scene) {
  return pg.connections(database(scene), ROLE);
}

// 成果物ルートのファイル(パス → 更新日時と中身)
function snapshot(scene) {
  return anomaly.snapshot(scene);
}

module.exports = {
  CONN_REF, ROLE, create, runOf, dirOf, rowsOf, finished, mark, markPath, pendingPath, lock, database, addFinal, rowCounts, finalExists, dumpDatabase,
  failDelete, recordDeleteRole, stubMove, prepare, record, housekeep, dump, log, connections, snapshot,
};
