// background-rerun.sh が検証用のコンテナの中で runner を起動する Scenario の補助(UC BDD と ATDD が共有する。step も hook も登録しない)。
// podman は container-run.js のスタブ(渡された環境変数だけを持つ別のプロセスとして、最初のプロセスを本物のまま動かす)。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const container = require('./container-run');
const r = require('../../../../ops/features/steps/support/rerun-scene');

// scene に、コンテナを使う設定と、確かめ方を足す
function attach(scene) {
  scene.useContainers = (target, { relayGateImage = 'relay-gate:1', jobImage = 'job:1' } = {}) => {
    const home = path.join(target.root, 'rerun-home');
    fs.mkdirSync(home, { recursive: true });
    fs.writeFileSync(path.join(home, 'relay-gate.env'), `LAUNCH_WITH=podman\nRELAY_GATE_IMAGE=${relayGateImage}\nJOB_IMAGE=${jobImage}\n`);
    Object.assign(target, { relayGateImage, jobImage });
    target.commandEnv.RELAY_GATE_HOME = home;
    container.installPodman(target.binDir);
  };
  Object.assign(scene, { assertContainer, assertContainerGone });
  return scene;
}

const nameOf = (scene) => `relay-gate-${r.newRunId(scene)}-verification`;
const stateFile = (scene, name) => path.join(scene.binDir, 'containers', name);

function assertContainer(scene, role = 'green') {
  const args = fs.readFileSync(stateFile(scene, 'args'), 'utf8').split('\n').slice(0, -1);
  assert.ok(args.includes(`--mount=type=image,source=${scene.relayGateImage},destination=/opt/relay-gate`), args.join('\n'));
  assert.ok(args.includes(`image=${scene.jobImage}`) && args.includes('--rm') && args.includes('--detach'), args.join('\n'));
  for (const [dir, option] of [[scene.configDir, ',readonly'], [scene.artifactRoot, ''], [scene.logDir, '']]) {
    assert.ok(args.includes(`--mount=type=bind,source=${dir},destination=${dir}${option}`), args.join('\n'));
  }
  const call = r.onlyCall(scene, role);
  assert.equal(call.env.CONTAINER, nameOf(scene));
  assert.equal(call.args[call.args.indexOf('--execution-spec') + 1], path.join(r.runDir(scene, r.newRunId(scene)), 'execution-spec.json'));
  // 標準出力の番号は、ホストから見たコンテナの最初のプロセス
  assert.equal(scene.abort.lines[2], `pid=${fs.readFileSync(stateFile(scene, nameOf(scene)), 'utf8').trim()}`);
}

function assertContainerGone(scene) {
  const pid = Number(fs.readFileSync(stateFile(scene, nameOf(scene)), 'utf8'));
  r.waitUntil(() => !require('../../../../ops/features/steps/support/abort-scene').alive(pid), 'the container to end');
}

module.exports = { attach };
