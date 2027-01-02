// UC BDD(②)step definition。UC「現在状態を確認して停止確認に応答する」「実行を ABORTED へ遷移させる」。
// 本番と検証の両方を止める・SSH 先の停止を確かめられない Scenario は、本物の relay-gate.sh を動かして中止する(support/abort-live.js)。
// ほかの step の本体は ops/features/steps/support/abort-steps.js(tier BDD と共有)。World・一時ディレクトリ・後始末は patrol.steps.js と同じ。
'use strict';
const cucumber = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const path = require('node:path');
const { literal } = require('./support/facade-harness');
const abortLive = require('./support/abort-live');
const a = require('../../../ops/features/steps/support/abort-scene');
const steps = require('../../../ops/features/steps/support/abort-steps');

const { Given, Then } = cucumber;

function sceneOf(world) {
  if (!world.scene) {
    world.scene = a.create(world.root);
    if ((world.flags || {}).RAPID_CROSSCHECK_MODE === 'off') {
      world.scene.mode = 'off';
    }
  }
  return world.scene;
}

// relay-foreground-slot-result.steps.js が受け持つ(world.flags に載る)
const MODE_OFF = 'RAPID_CROSSCHECK_MODE=off である';
const OWN = {
  pair: 'facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.blue.mode が foreground、slots.green.mode が background で、両方の実装が実行中である',
  bothStopped: '終了コード 0 で、blue と green の実装が止まり、blue/aborted.txt と green/aborted.txt が作成される',
  launcher: 'relay-gate.sh は終了コード 6 で終了し、標準エラーの最後の行が "relay-gate: status=aborted rerun=yes" で始まる',
  unreachable: 'blue(foreground)の実装が SSH 先で実行中で、SSH 先に接続できない',
  unconfirmed: '終了コード 6 で終了し、blue/aborted.txt は作成されず、blue/outcome.txt の内容は "stop-unconfirmed" である',
};
steps.register(cucumber, ['confirm-current-status-and-answer-stop-prompt', 'transition-execution-to-aborted']
  .map((name) => path.join(__dirname, '..', `${name}.feature`)), { sceneOf, except: (text) => text === MODE_OFF || Object.values(OWN).includes(text) });

Given(literal(OWN.pair), { timeout: 60000 }, function () {
  abortLive.startPair(this);
});

Then(literal(OWN.bothStopped), function () {
  assert.equal(this.scene.abort.status, 0, a.dump(this.scene));
  abortLive.assertBothStopped(this, this.scene);
});

Then(literal(OWN.launcher), { timeout: 60000 }, function () {
  return abortLive.assertLauncherAborted(this);
});

Given(literal(OWN.unreachable), { timeout: 60000 }, function () {
  return abortLive.startUnreachableBlue(this);
});

Then(literal(OWN.unconfirmed), function () {
  assert.equal(this.scene.abort.status, 6, a.dump(this.scene));
  assert.equal(a.roleFile(this.scene, 'blue', 'aborted.txt'), null);
  assert.equal(a.roleFile(this.scene, 'blue', 'outcome.txt'), 'stop-unconfirmed\n');
});
