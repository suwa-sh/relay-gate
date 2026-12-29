// 本物の relay-gate.sh で SSH 先の実装を動かし、途中で接続を切って結果不明(6)で終わらせる補助(UC BDD と ATDD の step が共有する)。
// 見回り(hang-detector.sh)がまだ無いため、知らせた印は step が置く。切ったあとの接続はつながる状態に戻す。
'use strict';
const fs = require('node:fs');
const h = require('./facade-harness');
const live = require('./live-run');
const sshStub = require('../../../../facade/features/steps/support/ssh-stub');
const s = require('../../../../ops/features/steps/support/anomaly-scene');

// options: exitCode(切れたあとに終わる終了コード)、finished: false(動いたまま)、noRecord: true(記録を残せない接続先)
async function startCutRun(world, { exitCode = 0, finished = true, noRecord = false } = {}) {
  const body = [live.WAIT_FOR_GO, `exit ${exitCode}`];
  if (noRecord) {
    live.setStandardFlags(h, world, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off');
    live.writeImpl(world, 'blue', body, { host: 'host-blue-01', user: 'batch' });
    h.installSsh(world, 'remote', { noRecord: true });
    world.firstRun = h.startRelayGate(world, ['JOB001', '20260830']);
    live.waitStarted(world, 'blue');
    [world.remoteRunId] = live.runIds(world);
  } else {
    live.startRemoteBlue(h, world, body);
  }
  await live.cutRemote(h, world);
  live.assertResultUnknown(world);
  sshStub.reconnect(h.sshRecordFile(world));
  if (finished && !noRecord) {
    live.letFinish(world, 'blue');
    live.waitUntil(() => fs.existsSync(live.remoteRecord(h, world, 'exitcode')), 'the remote exit code record');
  }
  world.scene = s.create(world.root, {
    artifactRoot: world.artifactRoot,
    sshBase: h.sshRecordFile(world),
    binDir: h.sshBinDir(world),
  });
  s.addMark(world.scene, `${world.remoteRunId}.foreground.result-unknown`, 'NOTIFIED\n');
}

module.exports = { startCutRun };
