// 本物の relay-gate.sh で SSH 先の実装を動かし、途中で接続を切って結果不明(6)で終わらせる補助(UC BDD と ATDD の step が共有する)。
// 切ったあとの接続はつながる状態に戻し、本物の hang-detector.sh を 1 回動かして、結果不明を知らせた状態にする。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const h = require('./facade-harness');
const live = require('./live-run');
const sshStub = require('../../../../facade/features/steps/support/ssh-stub');
const patrolRun = require('./patrol-run');
const patrolScene = require('../../../../ops/features/steps/support/patrol-scene');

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
  world.scene = patrolRun.liveScene(world);
  const { status, alerts } = patrolScene.patrol(world.scene);
  assert.equal(status, 6, patrolScene.dump(world.scene));
  assert.match(alerts.join('\n'), new RegExp(`^alert: level=error kind=result-unknown run_id=${world.remoteRunId} role=blue job_id=JOB001 elapsed_minutes=\\d+$`));
}

module.exports = { startCutRun };
