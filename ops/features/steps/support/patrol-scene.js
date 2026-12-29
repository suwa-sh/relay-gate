// 見回り(hang-detector.sh)の Scenario の補助。tier BDD・UC BDD・ATDD の step が共有する(step も hook も登録しない)。
// run は「あるべき状態」(scene.runs)に書き足し、見回りを起動する直前にまとめてファイルへ書く(Given の順によらない)。
// 管理 DB は一時 PostgreSQL。止まった管理 DB は、誰も待ち受けていないソケットの置き場を参照名に結び付けて作る。
// 仕様の例示の絶対パス(/var/relay-gate、/etc/relay-gate)は、一時ディレクトリの下に読み替え、出力を戻してから照合する。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const anomaly = require('./anomaly-scene');
const pg = require('../../../../facade/features/steps/support/temp-postgres');

const HANG_DETECTOR = path.resolve(__dirname, '../../../bin/hang-detector.sh');
const CONN_REF = 'relaygate-db';
const DEFAULT_NOW = '2026-08-30T12:45:00Z';
const STARTED = { JOB001: '2026-08-30T11:30:05Z', JOB002: '2026-08-30T11:40:05Z' };

// options: artifactRoot、configDir、sshBase、binDir(省略すると root の下)、now(null なら本当の時刻)、keepFlags(feature-flag.env を書かない)
function create(root, options = {}) {
  const scene = anomaly.create(root, options);
  Object.assign(scene, {
    configDir: options.configDir || path.join(root, 'config'),
    logDir: path.join(root, 'patrol-log'),
    runs: {},
    mode: 'off',
    envLines: null,
    envExtra: [],
    connRef: true,
    dbStopped: false,
    now: options.now === undefined ? DEFAULT_NOW : options.now,
    keepFlags: options.keepFlags || false,
    patrols: [],
    locks: new Map(),
  });
  fs.mkdirSync(scene.configDir, { recursive: true });
  return scene;
}

// run の 1 つの role の、あるべき状態。files は role ディレクトリのファイル(名前 → 中身。null は「無い」)
function slot(scene, runId, role, { mode = 'background', limit = 60, started, files = {}, spec = true } = {}) {
  const run = (scene.runs[runId] = scene.runs[runId] || { slots: {}, files: {}, spec });
  const jobId = runId.slice(16, -9);
  const current = (run.slots[role] = run.slots[role] || { mode, limit, files: { 'started-at.txt': `${started || STARTED[jobId]}\n` } });
  Object.assign(current.files, files);
  return current;
}

function specOf(scene, runId, run) {
  const slots = Object.fromEntries(Object.entries(run.slots).map(([role, s]) => [role, {
    mode: s.mode, hang_detect_limit_minutes: s.limit, host: s.host || null, user: s.host ? 'batch' : null, script: '/opt/app/job.sh', work_dir: '/opt/app', fixed_params: [],
  }]));
  return JSON.stringify({ run_id: runId, job_id: runId.slice(16, -9), params: [], rapid_crosscheck_mode: scene.mode, slots });
}

// 値は中身、または { text, at }(at は更新日時)
function put(file, value) {
  if (value === null) {
    fs.rmSync(file, { force: true });
    return;
  }
  anomaly.write(file, typeof value === 'string' ? value : value.text);
  if (typeof value !== 'string') {
    fs.utimesSync(file, value.at, value.at);
  }
}

function writeRuns(scene) {
  for (const [runId, run] of Object.entries(scene.runs)) {
    const dir = anomaly.runDir(scene, runId);
    fs.mkdirSync(dir, { recursive: true });
    if (run.spec) {
      put(path.join(dir, 'execution-spec.json'), specOf(scene, runId, run));
    }
    for (const [name, text] of Object.entries(run.files)) {
      put(path.join(dir, name), text);
    }
    for (const [role, s] of Object.entries(run.slots)) {
      fs.mkdirSync(path.join(dir, role), { recursive: true });
      for (const [name, text] of Object.entries(s.files)) {
        put(path.join(dir, role, name), text);
      }
    }
  }
}

// ---- 管理 DB ----

function database(scene) {
  scene.db = scene.db || pg.createDatabase();
  return scene.db;
}

const literal = (value) => (value === null || value === undefined ? 'NULL' : `'${value}'`);

// 前回までの監視記録と、同じ内容の印。印の日時は、知らせた日時
function addMonitorRecord(scene, runId, role, status, { alertedAt = null, suspectedAt = null, atAlert = null } = {}) {
  const target = role === 'rapid-crosscheck' ? 'rapid_request' : 'background_slot';
  pg.query(database(scene), `INSERT INTO monitor_records (run_id, role, target_type, job_id, monitor_status, started_at, elapsed_minutes, hang_detect_limit_minutes,
      hang_suspected_at, alerted_at, elapsed_minutes_at_alert, judged_at)
    VALUES ('${runId}', '${role}', '${target}', '${runId.slice(16, -9)}', '${status}', '2026-08-30T11:30:05', 74, 60,
      ${literal(suspectedAt)}, ${literal(alertedAt)}, ${atAlert === null ? 'NULL' : atAlert}, '2026-08-30T12:40:00')`);
  if (status.endsWith('_NOTIFIED')) {
    mark(scene, `${runId}.${role}`, `${status}\n`);
    const at = new Date(`${alertedAt || '2026-08-30T12:40:00'}Z`);
    fs.utimesSync(markPath(scene, `${runId}.${role}`), at, at);
  }
}

function monitorRecords(scene, runId) {
  return pg.query(database(scene), `SELECT role, monitor_status, to_char(alerted_at, 'YYYY-MM-DD"T"HH24:MI:SS') FROM monitor_records WHERE run_id = '${runId}'`);
}

// 監視記録の 1 行を、列名 → 表示の形にする(NULL は 'NULL'。無ければ null)
const RECORD_COLUMNS = ['run_id', 'role', 'job_id', 'target_type', 'monitor_status', 'started_at', 'elapsed_minutes', 'hang_detect_limit_minutes',
  'hang_suspected_at', 'alerted_at', 'elapsed_minutes_at_alert', 'judged_at'];
function monitorRecord(scene, runId, role) {
  const columns = RECORD_COLUMNS.map((name) => `coalesce(${name.endsWith('_at') ? `to_char(${name}, 'YYYY-MM-DD"T"HH24:MI:SS')` : `CAST(${name} AS text)`}, 'NULL')`);
  const [row] = pg.query(database(scene), `SELECT ${columns.join(', ')} FROM monitor_records WHERE run_id = '${runId}' AND role = '${role}'`);
  return row ? Object.fromEntries(row.split('|').map((value, i) => [RECORD_COLUMNS[i], value])) : null;
}

// 速報比較の依頼と、その実行の行。同じ run の依頼があれば書き換える
function putRequest(scene, runId, status, { exitCode = null, startedAt = '2026-08-30T11:40:00' } = {}) {
  const jobId = runId.slice(16, -9);
  pg.query(database(scene), `INSERT INTO parallel_runs (run_id, job_id, parameters, execution_spec_uri, status, requested_at)
      VALUES ('${runId}', '${jobId}', '[]', '', 'RUNNING', '2026-08-30T10:00:00') ON CONFLICT DO NOTHING;
    INSERT INTO rapid_crosscheck_requests (run_id, job_id, parameters, blue_exit_code, green_exit_code, status, requested_at, started_at, exit_code)
      VALUES ('${runId}', '${jobId}', '[]', 0, 0, '${status}', '2026-08-30T10:00:00', ${literal(startedAt)}, ${exitCode === null ? 'NULL' : exitCode})
      ON CONFLICT (run_id) DO UPDATE SET status = EXCLUDED.status, exit_code = EXCLUDED.exit_code`);
}

function requestStatus(scene, runId) {
  return pg.query(database(scene), `SELECT status FROM rapid_crosscheck_requests WHERE run_id = '${runId}'`)[0];
}

function addSlotExecution(scene, runId, slotName, status) {
  pg.query(database(scene), `INSERT INTO slot_executions (run_id, slot, mode, artifact_dir, status, started_at)
    VALUES ('${runId}', '${slotName}', 'background', '', '${status}', '2026-08-30T11:30:05')`);
}

// 見回りが書かない表の行(中身を控えて比べる)
function otherRows(scene) {
  return ['parallel_runs', 'slot_executions', 'rapid_runs', 'rapid_crosscheck_requests', 'final_crosscheck_requests']
    .map((table) => [table, pg.query(database(scene), `SELECT t::text FROM ${table} AS t ORDER BY 1`)]);
}

// 1 つの run の監視記録の保存だけを、管理 DB のエラーにする / 直す
function breakRecord(scene, runId) {
  pg.query(database(scene), `CREATE FUNCTION refuse_record() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'refused'; END $$;
    CREATE TRIGGER refuse_record BEFORE INSERT OR UPDATE ON monitor_records FOR EACH ROW WHEN (NEW.run_id = '${runId}') EXECUTE FUNCTION refuse_record()`);
}

function repairRecord(scene) {
  pg.query(database(scene), 'DROP TRIGGER IF EXISTS refuse_record ON monitor_records');
}

function dropTable(scene, name) {
  pg.query(database(scene), `DROP TABLE ${name}`);
}

function writeServiceFile(scene) {
  const file = path.join(scene.root, 'patrol-pg-service.conf');
  const stopped = { host: path.join(scene.root, 'no-such-socket'), port: 5432, user: 'nobody', dbname: 'none' };
  pg.writeServiceFile(file, CONN_REF, scene.dbStopped ? stopped : database(scene));
  return file;
}

// ---- 印と置き場 ----

function markPath(scene, name) {
  return path.join(scene.artifactRoot, 'hang-detector-notified', name);
}

function mark(scene, name, content) {
  anomaly.write(markPath(scene, name), content);
}

function readMark(scene, name) {
  return fs.existsSync(markPath(scene, name)) ? fs.readFileSync(markPath(scene, name), 'utf8') : null;
}

function markNames(scene) {
  const dir = path.dirname(markPath(scene, 'x'));
  return fs.existsSync(dir) ? fs.readdirSync(dir).sort() : [];
}

// 見回りの間だけ、権限を落とす(ファイルは次の 1 回だけ。見回りが書き直すため)
function lock(scene, target, mode) {
  assert.notEqual(process.getuid(), 0, 'environment: root can read anything; run the tests as a non-root user');
  scene.locks.set(target, mode);
}

function unlock(scene) {
  scene.locks.clear();
}

function withLocks(scene, action) {
  const targets = [...scene.locks];
  for (const [target, mode] of targets) {
    if (!fs.existsSync(target)) {
      fs.mkdirSync(target, { recursive: true });
    }
    fs.chmodSync(target, mode);
  }
  try {
    return action();
  } finally {
    for (const [target] of targets.reverse()) {
      const directory = fs.statSync(target).isDirectory();
      fs.chmodSync(target, directory ? 0o755 : 0o644);
      if (!directory) {
        scene.locks.delete(target);
      }
    }
  }
}

// ---- 起動 ----

function writeConfig(scene) {
  const lines = scene.envLines || (scene.mode === 'off' || !scene.connRef ? [] : [`HANG_DB_CONN_REF=${CONN_REF}`]);
  fs.writeFileSync(path.join(scene.configDir, 'hang-detector.env'), [...lines, ...scene.envExtra].map((line) => `${line}\n`).join(''));
  if (!scene.keepFlags) {
    fs.writeFileSync(path.join(scene.configDir, 'feature-flag.env'), [`RAPID_CROSSCHECK_MODE=${scene.mode}`, ...(scene.flagExtra || [])].map((line) => `${line}\n`).join(''));
  }
}

function unsandbox(scene, text) {
  return text.split(scene.artifactRoot).join('/var/relay-gate').split(scene.configDir).join('/etc/relay-gate');
}

// 見回りを 1 回起動する。結果は scene.patrol と scene.patrols(起動した順)
function patrol(scene, args = []) {
  writeConfig(scene);
  writeRuns(scene);
  if (scene.beforePatrol) {
    scene.beforePatrol();
    scene.beforePatrol = null;
  }
  const env = {
    ...process.env,
    PATH: `${scene.binDir}:${process.env.PATH}`,
    TZ: 'UTC',
    RELAY_GATE_ARTIFACT_ROOT: scene.artifactRoot,
    RELAY_GATE_CONFIG_DIR: scene.configDir,
    RELAY_GATE_LOG_DIR: scene.logDir,
  };
  delete env.RELAY_GATE_NOW;
  if (scene.now) {
    env.RELAY_GATE_NOW = scene.now;
  }
  if (scene.mode !== 'off') {
    env.PGSERVICEFILE = writeServiceFile(scene);
  }
  const proc = withLocks(scene, () => spawnSync(HANG_DETECTOR, args, { encoding: 'utf8', env }));
  const stderr = unsandbox(scene, proc.stderr);
  scene.patrol = { status: proc.status, stdout: proc.stdout, stderr, lines: stderr.split('\n').slice(0, -1) };
  scene.patrol.alerts = scene.patrol.lines.filter((line) => line.startsWith('alert:'));
  scene.patrols.push(scene.patrol);
  assert.equal(proc.stdout, '', 'hang-detector.sh prints nothing to stdout');
  return scene.patrol;
}

function dump(scene) {
  return scene.patrols.map((p, i) => `patrol ${i + 1}: status=${p.status}\n${p.stderr}`).join('');
}

function log(scene) {
  const file = path.join(scene.logDir, 'hang-detector.sh.log');
  return fs.existsSync(file) ? unsandbox(scene, fs.readFileSync(file, 'utf8')) : '';
}

module.exports = {
  CONN_REF, create, slot, addMonitorRecord, monitorRecords, monitorRecord, putRequest, requestStatus, addSlotExecution, otherRows, breakRecord, repairRecord, database, mark, markPath, readMark, markNames, lock, unlock,
  writeRuns, patrol, dump, log, dropTable,
};
