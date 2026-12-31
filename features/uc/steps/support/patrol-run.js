// 本物の relay-gate.sh が残した実行を、本物の hang-detector.sh で見回る補助(UC BDD と ATDD の step が共有する)。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const h = require('./facade-harness');
const live = require('./live-run');
const p = require('../../../../ops/features/steps/support/patrol-scene');

// 実行と同じ成果物ルート・設定・接続先の代わりを使い、いまの時刻で見回る。feature-flag.env は実行に使ったものをそのまま読む
function liveScene(world) {
  return p.create(world.root, {
    artifactRoot: world.artifactRoot,
    configDir: world.configDir,
    sshBase: h.sshRecordFile(world),
    binDir: h.sshBinDir(world),
    keepFlags: true,
    now: null,
  });
}

// blue(foreground)の実装が、合図を待って動いている状態にする
function startLiveBlue(world, body = [live.WAIT_FOR_GO, 'exit 0']) {
  live.setStandardFlags(h, world, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off');
  live.writeImpl(world, 'blue', body);
  world.firstRun = h.startRelayGate(world, ['JOB001', '20260830']);
  live.waitStarted(world, 'blue');
  [world.liveRunId] = live.runIds(world);
  world.scene = liveScene(world);
}

// 起動スクリプトだけを強制終了する
async function killLauncher(world) {
  process.kill(world.firstRun.child.pid, 'SIGKILL');
  live.waitUntil(() => released(path.join(world.artifactRoot, 'facade', world.liveRunId, 'receiver.lock')), 'the receiver lock to be released');
}

// 起動スクリプト・facade・runner・実装を、すべて強制終了する
async function killEverything(world) {
  const group = live.implementationGroup(world, world.liveRunId, 'blue');
  await killLauncher(world);
  live.pidsOf(world.liveRunId).forEach((pid) => {
    try {
      process.kill(pid, 'SIGKILL');
    } catch {
      // 先に終わった
    }
  });
  try {
    process.kill(-group, 'SIGKILL');
  } catch {
    // 先に終わった
  }
  live.waitUntil(() => released(path.join(world.artifactRoot, 'facade', world.liveRunId, 'running.lock')), 'the running lock to be released');
}

function released(file) {
  return require('node:child_process').spawnSync('flock', ['-n', '-s', file, 'true']).status === 0;
}

function assertRoleHasOnlyStarted(world) {
  const names = fs.readdirSync(path.join(world.artifactRoot, 'facade', world.liveRunId, 'blue'));
  assert.ok(names.includes('started-at.txt') && !names.includes('exitcode.txt') && !names.includes('aborted.txt'), names.join(' '));
}

module.exports = { liveScene, startLiveBlue, killLauncher, killEverything, assertRoleHasOnlyStarted };
