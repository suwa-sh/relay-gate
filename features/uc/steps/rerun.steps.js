// UC BDD(②)step definition。UC「リラン対象を検証する」「元の execution-spec.json から復元して新しい run_id で起動する」「速報比較依頼だけを新規作成する」。
// step の本体は ops/features/steps/support/rerun-steps.js(tier BDD と共有)。起動した runner から先(標準の slot runner・実装・完了通知・worker)も
// 本物を動かす。コンテナの操作コマンドだけはスタブ(support/rerun-container.js)。World・一時ディレクトリ・後始末は patrol.steps.js と同じ。
'use strict';
const cucumber = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const path = require('node:path');
const order = require('./support/background-order-run');
const { literal } = require('./support/facade-harness');
const { attach } = require('./support/rerun-container');
const a = require('../../../ops/features/steps/support/abort-scene');
const r = require('../../../ops/features/steps/support/rerun-scene');
const { textsOf } = require('../../../ops/features/steps/support/fact-steps');
const steps = require('../../../ops/features/steps/support/rerun-steps');
const c = require('../../../rapid-crosscheck/features/steps/support/crosscheck-scene');

const T = { timeout: 60000 };

function sceneOf(world) {
  if (!world.scene || !world.scene.rerun) {
    world.scene = attach(r.extend(world.scene && world.scene.aborts ? world.scene : a.create(world.root)));
    if ((world.flags || {}).RAPID_CROSSCHECK_MODE === 'off') {
      world.scene.mode = 'off';
    }
  }
  return world.scene;
}

// relay-foreground-slot-result.steps.js(world.flags に載る)、中止と見回りの step(abort.steps.js、patrol.steps.js)が受け持つ
const shared = ['RAPID_CROSSCHECK_MODE=off である', 'RAPID_CROSSCHECK_MODE=background である',
  ...textsOf(...['confirm-current-status-and-answer-stop-prompt', 'transition-execution-to-aborted'].map((name) => path.join(__dirname, '..', `${name}.feature`)))];
// リランした結果が速報比較に回る Scenario(完了通知も本物の rapid-crosscheck-runner.sh が受ける)
const COMPARE = {
  given: 'RAPID_CROSSCHECK_MODE=background で、R1 の blue は成功(rapid_runs の blue_status が SUCCEEDED)、green は失敗(exitcode.txt が 1)で終わっている',
  when: 'R1 の green をリランし、新しい run の green が成功する',
  carried: '新しい run の rapid_runs は、リランした時点で blue_status が SUCCEEDED、completion_status が ONE_COMPLETED である',
  request: '新しい run_id の速報比較依頼が REQUESTED で 1 件作られ、R1 の依頼は作られない',
};

steps.register(cucumber, ['validate-rerun-target', 'restore-execution-spec-and-rerun-with-new-run-id', 'recreate-rapid-crosscheck-request-only']
  .map((name) => path.join(__dirname, '..', `${name}.feature`)), { sceneOf, except: (text) => order.owns(text) || shared.includes(text) || Object.values(COMPARE).includes(text) });

cucumber.Given(literal(COMPARE.given), T, function () {
  const scene = sceneOf(this);
  scene.flags.RAPID_CROSSCHECK_RUNNER = path.join(c.BIN, 'rapid-crosscheck-runner.sh');
  a.slot(scene, 'blue', { mode: 'foreground', files: steps.done(0) });
  a.slot(scene, 'green', { files: steps.done(1) });
  a.build(scene);
  a.query(scene, `INSERT INTO rapid_runs (run_id, blue_status, blue_completed_at, green_status, green_completed_at, completion_status)
    VALUES ('${a.RUN_ID}', 'SUCCEEDED', '2026-08-30T12:00:00', 'FAILED', '2026-08-30T12:30:00', 'ANY_FAILED')`);
});

cucumber.When(literal(COMPARE.when), T, async function () {
  await r.rerun(this.scene, a.RUN_ID, 'green');
  assert.equal(this.scene.abort.status, 0, a.dump(this.scene));
  this.reran = r.newRunId(this.scene);
  this.carried = a.row(this.scene, 'rapid_runs', `run_id = '${this.reran}'`);
  r.finish(this.scene, this.reran, 'green');
});

cucumber.Then(literal(COMPARE.carried), function () {
  assert.deepEqual([this.carried.blue_status, this.carried.blue_completed_at, this.carried.green_status, this.carried.completion_status], ['SUCCEEDED', '2026-08-30T12:00:00', null, 'ONE_COMPLETED']);
});

cucumber.Then(literal(COMPARE.request), T, function () {
  const requests = () => a.query(this.scene, 'SELECT run_id, status FROM rapid_crosscheck_requests');
  r.waitUntil(() => requests().length > 0, 'the comparison request');
  assert.deepEqual(requests(), [`${this.reran}|REQUESTED`]);
});
