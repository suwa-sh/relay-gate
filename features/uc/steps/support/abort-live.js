// 本物の relay-gate.sh が動かしている実行を、本物の abort-*.sh で中止する補助(UC BDD・ATDD・ops の tier BDD が共有する。step も hook も登録しない)。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const h = require('./facade-harness');
const live = require('./live-run');
const crosscheck = require('./crosscheck-run');
const a = require('../../../../ops/features/steps/support/abort-scene');

// いま動いている(または終わった)実行と同じ置き場・設定・管理 DB・接続先の代わりを使う
function liveScene(world, runId) {
  const scene = a.create(world.root, {
    artifactRoot: world.artifactRoot,
    configDir: world.configDir,
    logDir: world.logDir,
    sshBase: h.sshRecordFile(world),
    binDir: h.sshBinDir(world),
    db: world.db,
    env: h.launchEnv(world),
    keepConfig: true,
  });
  scene.runId = runId;
  scene.db = world.db || null;
  scene.onCleanup = () => h.cleanup(world);
  world.scene = scene;
  return scene;
}

// blue(foreground)と green(background)の実装が、どちらも合図を待って動いている状態にする
function startPair(world, { flags = 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off', blue = crosscheck.HOLD, green = crosscheck.HOLD } = {}) {
  crosscheck.prepare(world, { flags, blue, green });
  live.setRuntimeLimits(world, 'STOP_TIMEOUT_SEC=5\n');
  world.firstRun = h.startRelayGate(world, ['JOB001', '20260830']);
  live.waitStarted(world, 'blue');
  if (!flags.includes('GREEN_MODE=off')) {
    live.waitStarted(world, 'green');
  }
  [world.runId] = live.runIds(world);
  world.runIds = [world.runId];
  return liveScene(world, world.runId);
}

// blue(foreground)の実装が SSH 先で動いていて、接続は切れ、つなぎ直せない状態にする
async function startUnreachableBlue(world) {
  live.setRuntimeLimits(world, 'STOP_TIMEOUT_SEC=1\n');
  live.startRemoteBlue(h, world, crosscheck.HOLD);
  fs.writeFileSync(`${h.sshRecordFile(world)}.down`, '');
  return liveScene(world, world.remoteRunId);
}

// 別のコンテナの代わり: 中止のコマンドから、本番のプロセスが見えず、PID 名前空間も違うようにする
function hideProcesses(scene) {
  const dir = path.join(scene.root, 'other-container-bin');
  h.writeExecutable(path.join(dir, 'ps'), '#!/bin/sh\nexit 0\n');
  h.writeExecutable(path.join(dir, 'readlink'), '#!/bin/sh\necho "pid:[1]"\n');
  scene.commandEnv.PATH = `${dir}:${scene.commandEnv.PATH}`;
}

function abort(scene, name, args = ['--yes'], options = {}) {
  return a.run(scene, name, ['--run-id', scene.runId, ...args], options);
}

const answerYes = (scene, name) => abort(scene, name, [], { tty: true, answer: 'yes' });

function assertBothStopped(world, scene) {
  for (const role of ['blue', 'green']) {
    assert.ok(a.roleFile(scene, role, 'aborted.txt'), `${role}\n${a.dump(scene)}`);
    assert.equal(live.groupAlive(live.implementationGroup(world, scene.runId, role)), false, role);
  }
}

// 起動スクリプトが、中止として終わったこと
async function assertLauncherAborted(world) {
  const result = await world.firstRun.done;
  assert.equal(result.status, 6, result.stderr);
  assert.match(result.stderr.trimEnd().split('\n').at(-1), /^relay-gate: status=aborted rerun=yes/);
}

module.exports = { liveScene, startPair, startUnreachableBlue, hideProcesses, abort, answerYes, assertBothStopped, assertLauncherAborted };
