// 「別のコンテナで動く run を停止の印で止める」Scenario の step。本物の relay-gate.sh を動かし、プロセスが見えない場所から abort-blue.sh を使う。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const a = require('./abort-scene');
const h = require('../../../../features/uc/steps/support/facade-harness');
const live = require('../../../../features/uc/steps/support/live-run');
const abortLive = require('../../../../features/uc/steps/support/abort-live');

const RUNNING = '本番のコンテナで blue の runner と実装が実行中で、abort-blue.sh は同じ成果物の置き場をマウントした別のコンテナから使う';
const STOPPED = 'blue/stop-requested.txt を見た runner が実装を止めて blue/aborted.txt を公開し、abort-blue.sh は終了コード 0 で終わる';
const TEXTS = [RUNNING, STOPPED];

function register({ Given, Then }) {
  Given(h.literal(RUNNING), { timeout: 60000 }, function () {
    const sandbox = (file) => path.join(this.root, file);
    Object.assign(this, { sandbox, unsandbox: (text) => text.split(this.root).join(''), configDir: sandbox('/etc/relay-gate') });
    fs.mkdirSync(this.configDir, { recursive: true });
    const flags = 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off';
    abortLive.hideProcesses(abortLive.startPair(this, { flags }));
  });

  Then(h.literal(STOPPED), { timeout: 60000 }, async function () {
    const { scene } = this;
    assert.equal(scene.abort.status, 0, a.dump(scene));
    assert.ok(a.roleFile(scene, 'blue', 'stop-requested.txt'));
    assert.ok(a.roleFile(scene, 'blue', 'aborted.txt'));
    assert.equal(live.groupAlive(live.implementationGroup(this, scene.runId, 'blue')), false);
    // 止めたのは runner で、中止のコマンドではない
    assert.ok(!a.log(scene).includes('implementation stopped'), a.dump(scene));
    await abortLive.assertLauncherAborted(this);
  });
}

module.exports = { TEXTS, register };
