// 異常の一覧(list-anomalies.sh)の Scenario の補助。tier BDD・UC BDD・ATDD の step が共有する(step も hook も登録しない)。
// 日時や組み合わせを決めて見る Scenario のため、通知済みの印と最後に見回った日時は、契約 shared_rules.hang_alert.notified_mark の形で step が置く
// (hang-detector.sh が作った印を一覧で見る確認は、patrol-steps.js と features/uc/steps/support/cut-run.js)。
// 接続先の代わりは ssh のスタブ(facade/features/steps/support/ssh-stub.js)。プロセスは本物を動かして、番号と開始時刻を記録に書く。
// 書くのは Scenario ごとの一時ディレクトリの中だけ。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const sshStub = require('../../../../facade/features/steps/support/ssh-stub');

const LIST_ANOMALIES = path.resolve(__dirname, '../../../bin/list-anomalies.sh');
const COLUMNS = ['kind', 'level', 'run_id', 'role', 'job_id', 'detected_at', 'process', 'exit_code', 'rerun', 'next'];
const HOUR_MS = 3600 * 1000;

// options: artifactRoot、sshBase(スタブの記録の先頭)、binDir(スタブの置き場)。省略すると root の下に作る
function create(root, options = {}) {
  const scene = {
    root,
    artifactRoot: options.artifactRoot || path.join(root, 'artifacts'),
    sshBase: options.sshBase || path.join(root, 'ssh-calls'),
    binDir: options.binDir || path.join(root, 'bin'),
    children: [],
    env: {},
  };
  fs.mkdirSync(path.join(scene.artifactRoot, 'facade'), { recursive: true });
  return scene;
}

function installSsh(scene, options = {}) {
  sshStub.install(scene.binDir, scene.sshBase, 'remote', options);
}

function write(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text);
}

function runDir(scene, runId) {
  return path.join(scene.artifactRoot, 'facade', runId);
}

// run の成果物を置く。files は role ディレクトリのファイル(名前 → 中身)
function addRun(scene, runId, { role = 'blue', mode = 'foreground', host = null, files = {} } = {}) {
  const slot = { mode, host, user: host ? 'batch' : null, script: '/opt/app/job.sh', work_dir: '/opt/app', fixed_params: [] };
  write(path.join(runDir(scene, runId), 'execution-spec.json'), JSON.stringify({ run_id: runId, job_id: runId.slice(16, -9), params: [], slots: { [role]: slot } }));
  if (mode === 'foreground') {
    write(path.join(runDir(scene, runId), 'running.lock'), `${role}\n`);
  }
  for (const [name, text] of Object.entries(files)) {
    write(path.join(runDir(scene, runId), role, name), text);
  }
}

const RESULT_UNKNOWN = { 'outcome.txt': 'result-unknown\n', 'exitcode.txt': '6\n' };

// 結果不明で終わった SSH の実行と、その印
function addRemoteResultUnknown(scene, runId, host, at) {
  addRun(scene, runId, { host, files: RESULT_UNKNOWN });
  addMark(scene, `${runId}.foreground.result-unknown`, 'NOTIFIED\n', at);
}

function markPath(scene, name) {
  return path.join(scene.artifactRoot, 'hang-detector-notified', name);
}

function addMark(scene, name, content, at = new Date()) {
  write(markPath(scene, name), content);
  fs.utimesSync(markPath(scene, name), at, at);
  patrolled(scene);
}

function patrolled(scene) {
  write(path.join(scene.artifactRoot, 'hang-detector-last-run.txt'), '2026-08-30T12:00:00\n');
}

function hoursAgo(hours) {
  return new Date(Date.now() - hours * HOUR_MS);
}

// 別のプロセスグループで動き続ける本物のプロセスを始め、記録に書く「番号 開始時刻 boot_id」を返す
function startProcess(scene) {
  const child = spawn('sleep', ['600'], { stdio: 'ignore', detached: true });
  scene.children.push(child);
  return processRecord(child.pid);
}

function bootId() {
  return fs.readFileSync('/proc/sys/kernel/random/boot_id', 'utf8').trim();
}

function processRecord(pid) {
  const stat = fs.readFileSync(`/proc/${pid}/stat`, 'utf8');
  return `${pid} ${stat.slice(stat.lastIndexOf(')') + 2).split(' ')[19]} ${bootId()}\n`;
}

// もう無いプロセスの記録
function goneProcess() {
  const { pid } = spawnSync('true');
  return `${pid} 1 ${bootId()}\n`;
}

// ロックのファイルを、別のプロセスが持ったままにする
function holdLock(scene, file) {
  scene.children.push(spawn('flock', [file, 'sleep', '600'], { stdio: 'ignore', detached: true }));
  for (let i = 0; i < 100; i += 1) {
    if (spawnSync('flock', ['-n', file, 'true']).status === 1) {
      return;
    }
    spawnSync('sleep', ['0.05']);
  }
  throw new Error(`the lock is not held: ${file}`);
}

// 接続先の記録(pid / exitcode)を置く
function addRemoteRecord(scene, runId, files, role = 'blue') {
  for (const [name, text] of Object.entries(files)) {
    write(sshStub.recordFile(scene.sshBase, runId, role, name), text);
  }
}

function list(scene, args = []) {
  const started = Date.now();
  const proc = spawnSync(LIST_ANOMALIES, args, {
    encoding: 'utf8',
    env: { ...process.env, PATH: `${scene.binDir}:${process.env.PATH}`, RELAY_GATE_ARTIFACT_ROOT: scene.artifactRoot, ...(scene.now ? { RELAY_GATE_NOW: scene.now } : {}), ...scene.env },
  });
  scene.result = {
    status: proc.status,
    stdout: proc.stdout,
    stderr: proc.stderr,
    lines: proc.stdout.split('\n').slice(0, -1),
    elapsedMs: Date.now() - started,
  };
  if (scene.result.lines.length >= 2) {
    assert.equal(scene.result.lines[1], COLUMNS.join('\t'));
  }
  scene.result.rows = scene.result.lines.slice(2).map((line) => Object.fromEntries(line.split('\t').map((cell, i) => [COLUMNS[i], cell])));
  return scene.result;
}

function rowOf(scene, runId) {
  const rows = scene.result.rows.filter((row) => row.run_id === runId);
  assert.equal(rows.length, 1, dump(scene));
  return rows[0];
}

function assertRow(scene, runId, expected) {
  const row = rowOf(scene, runId);
  for (const [key, value] of Object.entries(expected)) {
    assert.equal(row[key], value, `${key}\n${dump(scene)}`);
  }
}

function dump(scene) {
  return `status=${scene.result.status}\nstdout:\n${scene.result.stdout}\nstderr:\n${scene.result.stderr}`;
}

function sshCalls(scene) {
  return sshStub.readCalls(scene.sshBase).filter((args) => sshStub.purposeOf(args) === 'status');
}

// 成果物・印・接続先の記録の、ファイル名・更新日時・中身
function snapshot(scene) {
  const files = {};
  const walk = (dir) => {
    for (const entry of fs.existsSync(dir) ? fs.readdirSync(dir, { withFileTypes: true }) : []) {
      const file = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        walk(file);
      } else {
        files[file] = [fs.statSync(file).mtimeMs, fs.readFileSync(file, 'utf8')];
      }
    }
  };
  walk(scene.artifactRoot);
  walk(`${scene.sshBase}.home`);
  return files;
}

// scene.onCleanup … 本物の relay-gate.sh を動かした Scenario の後始末
function cleanup(scene) {
  if (scene && scene.onCleanup) {
    scene.onCleanup();
  }
  for (const child of scene ? scene.children : []) {
    try {
      process.kill(-child.pid, 'SIGKILL');
    } catch {
      // 既に終わっている
    }
  }
}

module.exports = {
  RESULT_UNKNOWN, create, installSsh, addRun, addRemoteResultUnknown, addMark, patrolled, hoursAgo, startProcess, goneProcess, holdLock,
  addRemoteRecord, list, rowOf, assertRow, dump, sshCalls, snapshot, cleanup, write, runDir,
};
