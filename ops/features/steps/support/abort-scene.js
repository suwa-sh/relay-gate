// 中止のコマンド(abort-*.sh)の Scenario の補助。tier BDD・UC BDD・ATDD の step が共有する(step も hook も登録しない)。
// run と依頼は「あるべき状態」に書き足し、コマンドを起動する直前にまとめて作る(Given の順によらない)。
// 動いている slot には、別のプロセスグループで動く本物のプロセスと、runner が残すのと同じ記録(impl-process.txt)を置く。
// 端末からの操作は script(1) の擬似端末で行い、プロンプトが出てから応答を入力する。
// 管理 DB は一時 PostgreSQL。表の更新は、文ごとにトランザクションの番号と件数を控えるトリガーで見る。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const anomaly = require('./anomaly-scene');
const pg = require('../../../../facade/features/steps/support/temp-postgres');
const { waitUntil } = require('../../../../facade/features/steps/support/verification');

const BIN = path.resolve(__dirname, '../../../bin');
const CONN_REF = 'relaygate-db';
const RUN_ID = '20260830T113000-JOB001-3f9a1c2e';
const FINAL_ID = '20260830T020000-final-1a2b3c4d';
const STARTED_AT = '2026-08-30T11:30:05Z';
const PROMPT = '[yes/no]: ';

// options: artifactRoot、configDir、sshBase、binDir、db(作成済みの管理 DB)、keepConfig(設定も run も作らない。本物の実行を中止する)
function create(root, options = {}) {
  const scene = anomaly.create(root, options);
  return Object.assign(scene, {
    configDir: options.configDir || path.join(root, 'config'),
    logDir: options.logDir || path.join(root, 'abort-log'),
    keepConfig: options.keepConfig || false,
    commandEnv: options.env || {},
    runId: RUN_ID,
    mode: 'background',
    slots: {},
    rows: {},
    runStatus: null,
    params: [],
    // 元の run の execution-spec.json の slot の節に足す値(リランの Scenario)
    slotSpec: {},
    // 出力の中の一時ディレクトリのパスを、仕様の例示のパスへ戻す組(前 → 後)
    paths: [],
    connRef: CONN_REF,
    request: null,
    final: null,
    finalEnv: [`FINAL_DB_CONN_REF=${CONN_REF}`],
    dbStopped: false,
    db: null,
    now: null,
    abort: null,
    aborts: [],
    processes: {},
  });
}

const roleDir = (scene, role) => path.join(anomaly.runDir(scene, scene.runId), role);

// slot のあるべき状態。files は role ディレクトリのファイル(名前 → 中身)
function slot(scene, role, { mode, files = {}, ...rest } = {}) {
  const current = (scene.slots[role] = scene.slots[role] || { mode: 'background', files: {} });
  Object.assign(current, mode ? { mode } : {}, rest);
  Object.assign(current.files, files);
  return current;
}

const isRunning = (s) => s.files['started-at.txt'] && !s.files['exitcode.txt'] && !s.files['aborted.txt'];

// 実装の代わりのプロセスを動かし、runner と同じ記録を残す
function startImplementation(scene, role, s) {
  const lock = path.join(anomaly.runDir(scene, scene.runId), 'running.lock');
  const [command, args] = s.mode === 'foreground' ? ['flock', [lock, 'sleep', '600']] : ['sleep', ['600']];
  const child = spawn(command, args, { stdio: 'ignore', detached: true });
  scene.children.push(child);
  scene.processes[role] = child.pid;
  if (s.mode === 'foreground') {
    waitUntil(() => spawnSync('flock', ['-n', lock, 'true']).status === 1, 'the running lock');
  }
  const stat = fs.readFileSync(`/proc/${child.pid}/stat`, 'utf8');
  const started = stat.slice(stat.lastIndexOf(')') + 2).split(' ')[19];
  const boot = fs.readFileSync('/proc/sys/kernel/random/boot_id', 'utf8').trim();
  const record = [child.pid, started, s.otherHost ? 'another-host' : os.hostname(), boot, fs.readlinkSync('/proc/self/ns/pid'), 'no'];
  anomaly.write(path.join(roleDir(scene, role), 'impl-process.txt'), `${record.join(' ')}\n`);
}

// 動いているか(終わって回収を待つだけのものは数えない)
function alive(pid) {
  try {
    const stat = fs.readFileSync(`/proc/${pid}/stat`, 'utf8');
    return stat[stat.lastIndexOf(')') + 2] !== 'Z';
  } catch {
    return false;
  }
}

function buildRun(scene) {
  if (Object.keys(scene.slots).length === 0 && !scene.withRun) {
    return;
  }
  const slots = Object.fromEntries(Object.entries(scene.slots).map(([role, s]) => [role, {
    mode: s.mode, hang_detect_limit_minutes: 60, host: s.host || null, user: s.host ? 'batch' : null, script: '/opt/app/job.sh', work_dir: '/opt/app', fixed_params: [], impl_version: 'v1',
    ...scene.slotSpec, ...s.spec,
  }]));
  const dir = anomaly.runDir(scene, scene.runId);
  const document = { run_id: scene.runId, parent_run_id: null, job_id: scene.runId.slice(16, -9), params: scene.params, rapid_crosscheck_mode: scene.mode, slots };
  anomaly.write(path.join(dir, 'execution-spec.json'), scene.specText || JSON.stringify(document, null, 2));
  for (const [role, s] of Object.entries(scene.slots)) {
    fs.mkdirSync(path.join(dir, role), { recursive: true });
    for (const [name, text] of Object.entries(s.files)) {
      anomaly.write(path.join(dir, role, name), text);
    }
    if (isRunning(s) && !s.host) {
      startImplementation(scene, role, s);
    }
  }
}

// ---- 管理 DB ----

const literal = (value) => (value === null || value === undefined || value === 'NULL' ? 'NULL' : `'${value}'`);
const TABLES = ['slot_executions', 'parallel_runs', 'rapid_crosscheck_requests', 'final_crosscheck_requests'];

function query(scene, sql) {
  return pg.query(scene.db, sql);
}

function derivedStatus(s) {
  if (s.files['exitcode.txt']) {
    return s.files['exitcode.txt'] === '0\n' ? 'SUCCEEDED' : 'FAILED';
  }
  return s.files['aborted.txt'] ? 'ABORTED' : 'RUNNING';
}

// slot 実行の行のあるべき値(Given に無ければ、成果物から決まる状態)
function rowOf(scene, role) {
  const s = scene.slots[role];
  return { ...(s && s.files['started-at.txt'] ? { status: derivedStatus(s) } : {}), ...scene.rows[role] };
}

function buildDatabase(scene) {
  scene.db = scene.db || pg.createDatabase();
  const jobId = scene.runId.slice(16, -9);
  const parameters = JSON.stringify(scene.params);
  // 中止した slot がある run は、管理 DB の並行稼働実行も中止になっている(slot 実行の行を RUNNING と決めた Scenario を除く)
  scene.runStatus = scene.runStatus || (['blue', 'green'].some((role) => rowOf(scene, role).status === 'ABORTED') ? 'ABORTED' : 'RUNNING');
  const statements = [`INSERT INTO parallel_runs (run_id, job_id, parameters, execution_spec_uri, status, requested_at)
    VALUES ('${scene.runId}', '${jobId}', '${parameters}', '${path.join(anomaly.runDir(scene, scene.runId), 'execution-spec.json')}', '${scene.runStatus}', '2026-08-30T11:30:00')`];
  for (const role of ['blue', 'green']) {
    const s = scene.slots[role];
    const row = rowOf(scene, role);
    if (row.status) {
      statements.push(`INSERT INTO slot_executions (run_id, slot, mode, artifact_dir, status, pid, started_at, completed_at)
        VALUES ('${scene.runId}', '${role}', '${s.mode}', '', '${row.status}', ${row.pid || 'NULL'}, '2026-08-30T11:30:05', ${literal(row.completedAt)})`);
    }
  }
  if (scene.bothSucceeded) {
    statements.push(`INSERT INTO rapid_runs (run_id, blue_status, blue_completed_at, green_status, green_completed_at, completion_status)
      VALUES ('${scene.runId}', 'SUCCEEDED', '2026-08-30T12:00:00', 'SUCCEEDED', '2026-08-30T12:30:00', 'BOTH_SUCCEEDED')`);
  }
  if (scene.request) {
    const r = scene.request;
    statements.push(`INSERT INTO rapid_crosscheck_requests (run_id, job_id, parameters, blue_exit_code, green_exit_code, status, worker_id, lease_until, requested_at, started_at, completed_at, exit_code)
      VALUES ('${scene.runId}', '${jobId}', '${parameters}', 0, 0, '${r.status}', ${literal(r.workerId)}, ${literal(r.leaseUntil)}, '2026-08-30T11:45:00', ${literal(r.startedAt)}, ${literal(r.completedAt)}, ${literal(r.exitCode)})`);
  }
  if (scene.final) {
    const f = scene.final;
    statements.push(`INSERT INTO final_crosscheck_requests (final_crosscheck_id, status, worker_id, lease_until, requested_at, started_at)
      VALUES ('${f.id}', '${f.status}', ${literal(f.workerId)}, ${literal(f.leaseUntil)}, '2026-08-30T02:00:00', ${literal(f.startedAt)})`);
  }
  query(scene, statements.join(';\n'));
  audit(scene);
}

// 表を更新する文ごとに、トランザクションの番号・表・件数を控える(0 件の文も残る)
function audit(scene) {
  query(scene, ["CREATE TABLE audit (id serial, tx bigint, target text, changed int)",
    `CREATE FUNCTION audit_update() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN INSERT INTO audit (tx, target, changed) SELECT txid_current(), TG_TABLE_NAME, count(*) FROM new_rows; RETURN NULL; END $$`,
    ...TABLES.map((table) => `CREATE TRIGGER audit_update AFTER UPDATE ON ${table} REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION audit_update()`),
  ].join(';\n'));
}

// [{ tx, target, changed }]
function updates(scene) {
  return query(scene, 'SELECT tx, target, changed FROM audit ORDER BY id').map((line) => {
    const [tx, target, changed] = line.split('|');
    return { tx, target, changed: Number(changed) };
  });
}

// 1 行を、列名 → 値の形で返す(無ければ null)
function row(scene, table, where) {
  const [line] = query(scene, `SELECT row_to_json(t) FROM ${table} AS t WHERE ${where}`);
  return line ? JSON.parse(line) : null;
}

const slotRow = (scene, role) => row(scene, 'slot_executions', `run_id = '${scene.runId}' AND slot = '${role}'`);
const runRow = (scene) => row(scene, 'parallel_runs', `run_id = '${scene.runId}'`);
const requestRow = (scene) => row(scene, 'rapid_crosscheck_requests', `run_id = '${scene.runId}'`);
const finalRow = (scene) => row(scene, 'final_crosscheck_requests', `final_crosscheck_id = '${scene.final.id}'`);

// ---- 起動 ----

function writeConfig(scene) {
  const file = (name, lines) => anomaly.write(path.join(scene.configDir, name), lines.map((line) => `${line}\n`).join(''));
  file('feature-flag.env', [`RAPID_CROSSCHECK_MODE=${scene.mode}`]);
  file('job-runtime.env', ['STOP_TIMEOUT_SEC=1']);
  if (scene.mode !== 'off') {
    file('rapid-crosscheck.env', [`RAPID_DB_CONN_REF=${scene.connRef}`]);
  }
  if (scene.finalEnv) {
    file('final-crosscheck.env', scene.finalEnv);
  }
}

function build(scene) {
  if (scene.built) {
    return;
  }
  scene.built = true;
  if (scene.keepConfig) {
    return;
  }
  writeConfig(scene);
  // seed … 管理 DB の行を自分で作る Scenario(参照系のコマンド)
  (scene.seed || buildDatabase)(scene);
  buildRun(scene);
  if (scene.onBuilt) {
    scene.onBuilt();
  }
}

function commandEnv(scene) {
  const env = {
    ...process.env, TZ: 'UTC', RELAY_GATE_ARTIFACT_ROOT: scene.artifactRoot, RELAY_GATE_CONFIG_DIR: scene.configDir, RELAY_GATE_LOG_DIR: scene.logDir, ...scene.commandEnv,
  };
  env.PATH = `${scene.binDir}:${env.PATH}`;
  delete env.RELAY_GATE_NOW;
  if (scene.now) {
    env.RELAY_GATE_NOW = scene.now;
  }
  if (scene.db && !scene.keepConfig) {
    env.PGSERVICEFILE = path.join(scene.root, 'abort-pg-service.conf');
    pg.writeServiceFile(env.PGSERVICEFILE, scene.connRef, scene.dbStopped ? { host: path.join(scene.root, 'no-such-socket'), port: 5432, user: 'nobody', dbname: 'none' } : scene.db);
  }
  return env;
}

let count = 0;

// コマンドを 1 回起動する。
// tty: true なら端末から起動し、プロンプトが出たら beforeAnswer を行ってから answer を入力する。
// tty: false なら標準入力は /dev/null(stdin: 'pipe' ならパイプ)
async function run(scene, name, args, { tty = false, answer = 'no', beforeAnswer = null, stdin = 'ignore', cwd = undefined } = {}) {
  build(scene);
  count += 1;
  const base = path.join(scene.root, `abort-${count}`);
  const command = path.join(BIN, name);
  const env = { ...commandEnv(scene), ABORT_OUT: `${base}.out`, ABORT_ERR: `${base}.err` };
  const connections = scene.db ? pg.connections(scene.db).length : 0;
  const quoted = [command, ...args].map((arg) => `'${arg}'`).join(' ');
  const shell = `${quoted} >"$ABORT_OUT" 2>"$ABORT_ERR"`;
  const child = tty
    ? spawn('script', ['-qec', shell, '/dev/null'], { cwd, env, stdio: ['pipe', 'ignore', 'ignore'] })
    : spawn('sh', ['-c', shell], { cwd, env, stdio: [stdin, 'ignore', 'ignore'] });
  const done = new Promise((resolve) => child.on('close', resolve));
  if (stdin === 'pipe' && !tty) {
    child.stdin.end('yes\n');
  }
  if (tty) {
    let ended = false;
    done.then(() => { ended = true; });
    while (!ended && !read(`${base}.err`).includes(PROMPT)) {
      await new Promise((resolve) => setTimeout(resolve, 30));
    }
    if (!ended) {
      if (beforeAnswer) {
        await beforeAnswer();
      }
      child.stdin.write(`${answer}\n`);
    }
  }
  const status = await done;
  if (tty) {
    child.stdin.destroy();
  }
  const unsandbox = (text) => [[scene.artifactRoot, '/var/relay-gate'], [scene.configDir, '/etc/relay-gate'], ...scene.paths]
    .reduce((rest, [from, to]) => rest.split(from).join(to), text);
  const result = { name, status, stdout: unsandbox(read(`${base}.out`)), stderr: unsandbox(read(`${base}.err`)) };
  result.lines = result.stdout.split('\n').slice(0, -1);
  result.errors = result.stderr.split('\n').filter((line) => line.length > 0);
  result.connections = (scene.db ? pg.connections(scene.db).length : 0) - connections;
  scene.abort = result;
  scene.aborts.push(result);
  return result;
}

function read(file) {
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '';
}

function log(scene, name = scene.abort.name) {
  return read(path.join(scene.logDir, `${name}.log`));
}

function dump(scene) {
  return `${scene.aborts.map((a) => `${a.name}: status=${a.status}\n${a.stdout}--- stderr\n${a.stderr}\n--- log\n${log(scene, a.name)}`).join('')}`;
}

// role ディレクトリのファイルの中身(無ければ null)
function roleFile(scene, role, name) {
  const file = path.join(roleDir(scene, role), name);
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null;
}

function assertStopped(scene, role) {
  assert.ok(scene.processes[role], `the ${role} process was not started`);
  assert.equal(alive(scene.processes[role]), false, `${role} is still running\n${dump(scene)}`);
}

module.exports = {
  CONN_REF, RUN_ID, FINAL_ID, STARTED_AT, create, slot, build, run, query, updates, row, slotRow, runRow, requestRow, finalRow,
  commandEnv, log, dump, roleDir, roleFile, alive, assertStopped,
};
