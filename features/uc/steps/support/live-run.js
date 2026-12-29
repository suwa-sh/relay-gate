// 実行中の relay-gate.sh を外から見る Scenario(停止・切断・強制終了・同じジョブの重なり・置き場の不備)の補助(step も hook も登録しない)。
// UC BDD と ATDD の step が共有する。実装は一時ディレクトリに置く本物のスクリプトで、標準の slot runner がローカル実行する。
// 実装は、始まると PID を <script>.started に 1 行足し、合図のファイル <script>.go ができるまで動き続ける。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const sshStub = require('../../../../facade/features/steps/support/ssh-stub');
const { waitUntil } = require('../../../../facade/features/steps/support/verification');

const JOB_MAP_HEADER = 'job_id,work_dir,script,fixed_params,hang_detect_limit_minutes';
const WAIT_FOR_GO = 'until [ -e "$0.go" ]; do sleep 0.1; done';

function implOf(world, slot) {
  return path.join(world.root, 'live', `${slot}-impl.sh`);
}

// slot の実装とジョブマップの行を置く。remote({ host, user })を渡すと SSH 実行の行にする(接続先の代わりは ssh のスタブ)
function writeImpl(world, slot, body, remote = null) {
  const script = implOf(world, slot);
  fs.mkdirSync(path.dirname(script), { recursive: true });
  fs.writeFileSync(script, ['#!/usr/bin/env bash', 'echo "$$" >>"$0.started"', ...body, ''].join('\n'), { mode: 0o755 });
  const [header, target] = remote ? [`host,user,${JOB_MAP_HEADER}`, `${remote.host},${remote.user},`] : [JOB_MAP_HEADER, ''];
  fs.writeFileSync(path.join(world.configDir, `${slot}-job-map.csv`), `${header}\n${target}JOB001,${path.dirname(script)},${script},[],60\n`);
  return script;
}

function starts(world, slot) {
  const file = `${implOf(world, slot)}.started`;
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8').split('\n').filter((line) => line.length > 0) : [];
}

function waitStarted(world, slot, count = 1) {
  waitUntil(() => starts(world, slot).length >= count, `${slot} implementation to start`);
}

function letFinish(world, slot) {
  fs.writeFileSync(`${implOf(world, slot)}.go`, '');
}

// feature flag を、両 slot とも標準の slot runner(リポジトリの実体)で組み立てる
function setStandardFlags(h, world, text) {
  h.setFlags(world, text);
  const runner = path.join(h.FACADE_HOME, 'runners', 'standard-runner.sh');
  world.flags.BLUE_RUNNER = runner;
  world.flags.GREEN_RUNNER = runner;
  h.supplementFlags(world);
}

function setRuntimeLimits(world, text) {
  fs.writeFileSync(path.join(world.configDir, 'job-runtime.env'), text);
}

// 相手のシグナルを既定のまま受け取り、ほかと別のプロセスグループで動くように起動する。
// 戻り値の done は、終わったときの { status, stdout, stderr } で解決する
function start(world, command, args, env) {
  const child = spawn(command, args, { cwd: world.root, env, stdio: ['ignore', 'pipe', 'pipe'], detached: true });
  const run = { child, stdout: '', stderr: '' };
  child.stdout.on('data', (chunk) => { run.stdout += chunk; });
  child.stderr.on('data', (chunk) => { run.stderr += chunk; });
  run.done = new Promise((resolve) => child.on('close', (code) => resolve({ status: code, stdout: run.stdout, stderr: run.stderr })));
  world.liveRuns = (world.liveRuns || []).concat(run);
  return run;
}

function runIds(world) {
  const root = path.join(world.artifactRoot, 'facade');
  return fs.existsSync(root) ? fs.readdirSync(root).sort() : [];
}

// コマンドラインに pattern を含むプロセスの PID
function pidsOf(pattern) {
  const proc = spawnSync('pgrep', ['-f', '--', pattern], { encoding: 'utf8' });
  return proc.stdout.split('\n').filter((line) => line.length > 0).map(Number);
}

// プロセスグループに、終了していないプロセスが残っているか(回収を待つだけのゾンビは数えない)
function groupAlive(pid) {
  const proc = spawnSync('ps', ['-e', '-o', 'pgid=', '-o', 'stat='], { encoding: 'utf8' });
  return proc.stdout.split('\n').some((line) => {
    const [group, stat] = line.trim().split(/\s+/);
    return Number(group) === pid && !stat.startsWith('Z');
  });
}

// 実装の記録(impl-process.txt)にあるプロセスグループの番号
function implementationGroup(world, runId, slot) {
  return Number(fs.readFileSync(path.join(world.artifactRoot, 'facade', runId, slot, 'impl-process.txt'), 'utf8').split(' ')[0]);
}

// 接続を受け付けるが何も返さない管理 DB の代わりを立て、参照名を結び付ける
function startSilentDatabase(h, world) {
  const portFile = path.join(world.root, 'silent-db.port');
  const code = `require('net').createServer(() => {}).listen(0, '127.0.0.1', function () { require('fs').writeFileSync(${JSON.stringify(portFile)}, String(this.address().port)); })`;
  world.silentDb = spawn(process.execPath, ['-e', code], { stdio: 'ignore' });
  waitUntil(() => fs.existsSync(portFile) && fs.readFileSync(portFile, 'utf8').length > 0, 'silent database');
  world.pgServiceFile = path.join(world.root, 'pg_service.conf');
  fs.writeFileSync(world.pgServiceFile, `[${h.CONN_REF}]\nhost=127.0.0.1\nport=${fs.readFileSync(portFile, 'utf8')}\ndbname=relay_gate\n`);
  fs.writeFileSync(path.join(world.configDir, 'rapid-crosscheck.env'), `RAPID_DB_CONN_REF=${h.CONN_REF}\n`);
}

function assertNotRoot() {
  assert.notEqual(process.getuid(), 0, 'environment: root can write anywhere; run the tests as a non-root user');
}

function lockArtifactRoot(world) {
  assertNotRoot();
  world.lockedDir = path.join(world.root, 'artifacts');
  fs.mkdirSync(world.lockedDir, { recursive: true });
  fs.chmodSync(world.lockedDir, 0o555);
}

// 1 つ目の実装(終了コード 3)が合図を待って動いている状態にする。2 つ目の実装はすぐに終了コード 5 で終わる
function startOverlappingJob(h, world) {
  setStandardFlags(h, world, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off');
  writeImpl(world, 'blue', ['mkdir "$0.first" 2>/dev/null || exit 5', WAIT_FOR_GO, 'exit 3']);
  world.firstRun = h.startRelayGate(world, ['JOB001', '20260830']);
  waitStarted(world, 'blue');
}

// blue(foreground)の実装を SSH 先で動かし始め、接続先の記録に番号が残るまで待つ
function startRemoteBlue(h, world, body) {
  setStandardFlags(h, world, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off');
  writeImpl(world, 'blue', body, { host: 'host-blue-01', user: 'batch' });
  h.installSsh(world, 'remote');
  world.firstRun = h.startRelayGate(world, ['JOB001', '20260830']);
  waitStarted(world, 'blue');
  [world.remoteRunId] = runIds(world);
  waitUntil(() => fs.existsSync(remoteRecord(h, world, 'pid')), 'the remote pid record');
}

function remoteRecord(h, world, name) {
  return sshStub.recordFile(h.sshRecordFile(world), world.remoteRunId, 'blue', name);
}

function remoteBlueFile(world, name) {
  const file = path.join(world.artifactRoot, 'facade', world.remoteRunId, 'blue', name);
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null;
}

async function cutRemote(h, world) {
  sshStub.cut(h.sshRecordFile(world));
  world.firstResult = await world.firstRun.done;
}

function assertResultUnknown(world) {
  assert.equal(world.firstResult.status, 6, world.firstResult.stderr);
  assert.equal(remoteBlueFile(world, 'outcome.txt'), 'result-unknown\n');
  assert.equal(remoteBlueFile(world, 'exitcode.txt'), '6\n');
  assert.match(world.firstResult.stderr.trimEnd().split('\n').at(-1), /^relay-gate: status=result-unknown rerun=check /);
}

function usesArtifactRoot(pid, artifactRoot) {
  try {
    return fs.readFileSync(`/proc/${pid}/environ`, 'utf8').split('\0').includes(`RELAY_GATE_ARTIFACT_ROOT=${artifactRoot}`);
  } catch {
    return false;
  }
}

function kill(pid) {
  try {
    process.kill(pid, 'SIGKILL');
  } catch {
    // 既に終わっている
  }
}

// 残ったプロセスを止める(この Scenario の run_id をコマンドラインに持つものと、記録にある実装のグループだけ)
function cleanup(world) {
  if (world.silentDb) {
    world.silentDb.kill('SIGKILL');
  }
  for (const run of world.liveRuns || []) {
    if (run.child.exitCode === null && run.child.signalCode === null) {
      kill(-run.child.pid);
    }
  }
  if (world.lockedDir) {
    fs.chmodSync(world.lockedDir, 0o755);
  }
  if (!world.artifactRoot || !fs.existsSync(path.join(world.root, 'live'))) {
    return;
  }
  // 固定の run_id を使うほかのテストのプロセスを止めないよう、この Scenario の置き場を環境変数に持つものに限る
  for (const runId of runIds(world)) {
    pidsOf(runId).filter((pid) => usesArtifactRoot(pid, world.artifactRoot)).forEach(kill);
  }
  for (const slot of ['blue', 'green']) {
    for (const pid of starts(world, slot)) {
      // 番号の使い回しを避けるため、その実装のスクリプトを動かしているときだけ止める
      if (pidsOf(implOf(world, slot)).includes(Number(pid))) {
        kill(Number(pid));
      }
    }
  }
}

module.exports = {
  WAIT_FOR_GO,
  waitUntil,
  implOf,
  writeImpl,
  starts,
  waitStarted,
  letFinish,
  setStandardFlags,
  setRuntimeLimits,
  start,
  runIds,
  pidsOf,
  groupAlive,
  implementationGroup,
  startSilentDatabase,
  lockArtifactRoot,
  startOverlappingJob,
  startRemoteBlue,
  remoteRecord,
  remoteBlueFile,
  cutRemote,
  assertResultUnknown,
  cleanup,
};
