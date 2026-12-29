// ATDD(①)step definition。中止の 2 つの UC。
//   SPEC-010-01-1〜8 / SPEC-010-02-1〜5 / SPEC-010-03-1〜3 / SPEC-011-06-1(SPEC-010-03-4・5 は select-slot-mode-and-launch-runners.steps.js)
// 実行を止める Scenario は、本物の relay-gate.sh を動かして中止する(features/uc/steps/support/abort-live.js)。
// 依頼の状態が決まっている Scenario は、管理 DB の行と成果物を置いて中止する(ops/features/steps/support/abort-scene.js)。
// World と Before / After、後始末は、ほかの ATDD の step と同じ(list-unsettled-anomalies.steps.js の冒頭)。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { literal } = require('../../uc/steps/support/facade-harness');
const live = require('../../uc/steps/support/live-run');
const abortLive = require('../../uc/steps/support/abort-live');
const a = require('../../../ops/features/steps/support/abort-scene');
const { STARTED } = require('../../../ops/features/steps/support/abort-steps');
const p = require('../../../ops/features/steps/support/patrol-scene');
const patrol = require('../../../ops/features/steps/support/patrol-steps');
const c = require('../../../rapid-crosscheck/features/steps/support/crosscheck-scene');

const T = { timeout: 60000 };
const WITH_DB = 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background';
const FINAL = 'abort-final-crosscheck.sh';
const RAPID = 'abort-rapid-crosscheck.sh';

// 管理 DB の行と成果物を置いた scene。name は、同じ Scenario で複数作るときの置き場の名前
function fixture(world, name, setUp) {
  const scene = a.create(path.join(world.root, name));
  setUp(scene);
  world.fixtures = (world.fixtures || []).concat(scene);
  // 後始末は、代表の scene に任せる
  world.scene = world.fixtures[0];
  world.scene.onCleanup = () => world.fixtures.slice(1).forEach((other) => require('../../../ops/features/steps/support/anomaly-scene').cleanup(other));
  return scene;
}

// 比較の依頼がある run。green は動いている
function withRequest(world, status, name = status) {
  return fixture(world, name, (scene) => {
    a.slot(scene, 'green', { files: STARTED });
    scene.request = { status, workerId: status === 'REQUESTED' ? null : 'worker-01', completedAt: /REQUESTED|CLAIMED|RUNNING/.test(status) ? null : '2026-08-30T12:00:00' };
  });
}

const yes = { tty: true, answer: 'yes' };

async function abortAll(world, name, options = yes) {
  for (const scene of world.fixtures) {
    const id = name === FINAL ? scene.final.id : scene.runId;
    await a.run(scene, name, ['--run-id', id], options);
  }
}

// ---- 実行の中止(SPEC-010-01、SPEC-010-03) ----

Given(literal('green が background かつ RUNNING'), T, function () {
  abortLive.startPair(this, { flags: WITH_DB });
});

When(literal('abort-green --run-id を実行し yes と答える'), T, function () {
  return abortLive.answerYes(this.scene, 'abort-green.sh');
});

Then(literal('green slot が ABORTED になる'), T, async function () {
  assertAborted(this, 'green');
  // 本番(blue)は止めない
  assert.ok(live.groupAlive(live.implementationGroup(this, this.runId, 'blue')));
  live.letFinish(this, 'blue');
  assert.equal((await this.firstRun.done).status, 0);
});

function assertAborted(world, role) {
  const { scene } = world;
  assert.equal(scene.abort.status, 0, a.dump(scene));
  assert.ok(a.roleFile(scene, role, 'aborted.txt'));
  assert.equal(live.groupAlive(live.implementationGroup(world, scene.runId, role)), false);
}

Given(literal('blue が foreground かつ RUNNING で、green が background かつ RUNNING'), T, function () {
  abortLive.startPair(this);
});

When(literal('abort-blue --run-id を実行して yes と答える'), T, function () {
  return abortLive.answerYes(this.scene, 'abort-blue.sh');
});

Then(literal('blue と green の処理が止まり、両方の slot が ABORTED になる'), T, function () {
  assert.equal(this.scene.abort.status, 0, a.dump(this.scene));
  abortLive.assertBothStopped(this, this.scene);
  return abortLive.assertLauncherAborted(this);
});

Given(literal('RAPID_CROSSCHECK_MODE=off で background slot が RUNNING(exitcode.txt も aborted.txt も無い)'), T, function () {
  abortLive.startPair(this, { flags: 'BLUE_MODE=background GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off' });
});

When(literal('abort-blue を実行して yes と答える'), T, function () {
  return abortLive.answerYes(this.scene, 'abort-blue.sh');
});

Then(literal('aborted.txt が書かれ、background-rerun で同じ run をリランできる'), T, async function () {
  assertAborted(this, 'blue');
  live.letFinish(this, 'green');
  await this.firstRun.done;
  live.letFinish(this, 'blue');
  const command = path.resolve(__dirname, '../../../ops/bin/background-rerun.sh');
  const proc = spawnSync(command, ['--source-run-id', this.runId, '--role', 'blue'], { encoding: 'utf8', env: a.commandEnv(this.scene) });
  assert.equal(proc.status, 0, proc.stderr);
  assert.equal(live.starts(this, 'blue').length, 2);
});

Given(literal('exitcode.txt が無く aborted.txt がある slot'), function () {
  this.scene = p.create(this.root);
  this.scene.mode = 'background';
  patrol.files(this.scene, patrol.RUN, 'green', { 'aborted.txt': '2026-08-30T12:40:00Z\n' });
});

When(literal('状態を導出する'), T, async function () {
  p.patrol(this.scene);
  // 中止のコマンドが示す今の状態
  this.shown = a.create(this.root, { artifactRoot: this.scene.artifactRoot, keepConfig: true });
  this.shown.runId = patrol.RUN;
  this.shown.configDir = path.join(this.root, 'config-off');
  fs.mkdirSync(this.shown.configDir);
  fs.writeFileSync(path.join(this.shown.configDir, 'feature-flag.env'), 'RAPID_CROSSCHECK_MODE=off\n');
  await abortLive.abort(this.shown, 'abort-green.sh');
});

Then(literal('ABORTED と判定され、ハング検知は中止済みとして監視記録を終端する'), function () {
  assert.equal(this.shown.abort.lines[4], 'status=ABORTED', a.dump(this.shown));
  assert.equal(p.monitorRecord(this.scene, patrol.RUN, 'green').monitor_status, 'COMPLETED', p.dump(this.scene));
  patrol.assertAlerts(this.scene, []);
});

Given(literal('RAPID_CROSSCHECK_MODE=background で background slot を中止した'), T, async function () {
  abortLive.startPair(this, { flags: WITH_DB });
  await abortLive.answerYes(this.scene, 'abort-green.sh');
  live.letFinish(this, 'blue');
  await this.firstRun.done;
  // 「管理 DB を確認する」は速報比較・確報比較の Scenario と同じ文(rapid-crosscheck.steps.js)
  this.finalSteps = { '管理 DB を確認する': () => { this.checked = a.slotRow(this.scene, 'green'); } };
});

Then(literal('aborted.txt の書き込みに加えて管理 DB の状態も ABORTED になっている'), function () {
  assertAborted(this, 'green');
  assert.equal(this.checked.status, 'ABORTED');
});

Given(literal('REQUESTED の速報比較依頼がある run'), function () {
  withRequest(this, 'REQUESTED');
});

Given(literal('CLAIMED または RUNNING の速報比較依頼がある run'), function () {
  withRequest(this, 'CLAIMED');
  withRequest(this, 'RUNNING');
});

When(literal('abort-blue または abort-green を実行して yes と答える'), T, function () {
  return abortAll(this, 'abort-green.sh');
});

Then(literal('その依頼も ABORTED になる'), function () {
  assertSlotAndRequest(this.scene, 'ABORTED');
});

Then(literal('slot は ABORTED になるが依頼の状態は変更されない'), function () {
  this.fixtures.forEach((scene) => assertSlotAndRequest(scene, scene.request.status));
});

function assertSlotAndRequest(scene, status) {
  assert.equal(scene.abort.status, 0, a.dump(scene));
  a.assertStopped(scene, 'green');
  assert.equal(a.slotRow(scene, 'green').status, 'ABORTED');
  assert.equal(a.requestRow(scene).status, status);
}

Given(literal('両系の完了通知で速報比較依頼が REQUESTED で作成された直後'), function () {
  withRequest(this, 'REQUESTED').bothSucceeded = true;
});

When(literal('運用者が abort-blue または abort-green で slot を中止して yes と答える'), T, function () {
  return abortAll(this, 'abort-green.sh');
});

Then(literal('slot と依頼の両方が ABORTED になり、その後の完了通知でも速報比較依頼は再作成されない'), T, function () {
  const { scene } = this;
  assertSlotAndRequest(scene, 'ABORTED');
  const args = ['green-completed', '--run-id', scene.runId, '--job-id', 'JOB001', '--exit-code', '0'];
  const proc = spawnSync(path.join(c.BIN, 'rapid-crosscheck-runner.sh'), args, { encoding: 'utf8', env: a.commandEnv(scene) });
  assert.equal(proc.status, 0, proc.stderr);
  assert.deepEqual(a.query(scene, 'SELECT status FROM rapid_crosscheck_requests'), ['ABORTED']);
});

// ---- 比較の依頼の中止(SPEC-010-02) ----

Given(literal('速報比較依頼が RUNNING'), function () {
  withRequest(this, 'RUNNING');
});

Given(literal('速報比較依頼が REQUESTED または CLAIMED'), function () {
  withRequest(this, 'REQUESTED');
  withRequest(this, 'CLAIMED');
});

When(literal('abort-rapid-crosscheck --run-id を実行し yes と答える'), T, function () {
  return abortAll(this, RAPID);
});

When(literal('abort-rapid-crosscheck を実行して yes と答える'), T, function () {
  return abortAll(this, RAPID);
});

Then(literal('依頼が ABORTED になる'), function () {
  assert.equal(this.scene.abort.status, 0, a.dump(this.scene));
  assert.equal(a.requestRow(this.scene).status, 'ABORTED');
});

// 本物の worker を 1 回動かし、比較ツールが呼ばれないことを見る
async function assertWorkerDoesNothing(scene) {
  const worker = c.create(scene.root, { configDir: scene.configDir, db: scene.db });
  worker.seeded = true;
  await c.exec(worker, 'rapid-crosscheck-worker.sh', ['--once', '--worker-id', 'worker-01']);
  assert.equal(c.toolCalls(worker), 0, c.dump(worker));
  assert.equal(a.requestRow(scene).status, 'ABORTED');
}

Then(literal('その依頼は ABORTED になり、worker は比較を開始しない'), T, async function () {
  for (const scene of this.fixtures) {
    assert.equal(a.requestRow(scene).status, 'ABORTED', a.dump(scene));
    await assertWorkerDoesNothing(scene);
  }
});

Given(literal('CLAIMED の速報比較依頼が abort-rapid-crosscheck で ABORTED になった'), T, function () {
  withRequest(this, 'CLAIMED');
  return abortAll(this, RAPID);
});

When(literal('claim 済みの worker が RUNNING への条件付き UPDATE を行う'), function () {
  this.updated = a.query(this.scene, `UPDATE rapid_crosscheck_requests SET status = 'RUNNING', started_at = now()
    WHERE run_id = '${this.scene.runId}' AND status = 'CLAIMED' AND worker_id = 'worker-01' RETURNING 1`).length;
});

Then(literal('更新件数は 0 件で、worker は比較を開始せず終了する'), T, function () {
  assert.equal(this.updated, 0);
  return assertWorkerDoesNothing(this.scene);
});

Given(literal('速報比較依頼が SUCCEEDED / FAILED / ABORTED の終端状態'), function () {
  ['SUCCEEDED', 'FAILED', 'ABORTED'].forEach((status) => withRequest(this, status));
});

When(literal('abort-rapid-crosscheck を実行する'), T, function () {
  return abortAll(this, RAPID);
});

Given(literal('確報比較依頼が RUNNING でない'), function () {
  ['REQUESTED', 'CLAIMED', 'SUCCEEDED', 'FAILED', 'ABORTED'].forEach((status) => fixture(this, status, (scene) => {
    scene.final = { id: a.FINAL_ID, status };
  }));
});

When(literal('abort-final-crosscheck を実行する'), T, function () {
  return abortAll(this, FINAL);
});

Then(literal('状態を変更せずエラー終了する'), function () {
  for (const scene of this.fixtures) {
    assert.equal(scene.abort.status, 3, a.dump(scene));
    assert.match(scene.abort.stderr, /^error: request is not abortable /m);
    assert.deepEqual(a.updates(scene), []);
  }
});

// ---- 停止確認(SPEC-010-03) ----

Given(literal('中止スクリプトを起動'), T, function () {
  withRequest(this, 'RUNNING').final = { id: a.FINAL_ID, status: 'RUNNING' };
  a.slot(this.scene, 'blue', { files: STARTED });
});

When(literal('確認に no と答える'), T, async function () {
  for (const name of ['abort-blue.sh', 'abort-green.sh', RAPID, FINAL]) {
    await abortAll(this, name, { tty: true, answer: 'no' });
  }
});

Then(literal('状態は変更されず終了する'), function () {
  const { scene } = this;
  assert.deepEqual(scene.aborts.map(({ status }) => status), [3, 3, 3, 3], a.dump(scene));
  assert.deepEqual(a.updates(scene), []);
  for (const role of ['blue', 'green']) {
    assert.ok(a.alive(scene.processes[role]));
    assert.equal(a.roleFile(scene, role, 'aborted.txt'), null);
    assert.equal(a.roleFile(scene, role, 'stop-requested.txt'), null);
  }
});

Given(literal('RUNNING の slot に abort-blue または abort-green を起動'), T, function () {
  abortLive.startPair(this, { flags: 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off' });
});

When(literal('yes と答える'), T, function () {
  return abortLive.answerYes(this.scene, 'abort-blue.sh');
});

Then(literal('処理が止まり、止まったことを確かめてから ABORTED になる'), T, function () {
  assertAborted(this, 'blue');
  return abortLive.assertLauncherAborted(this);
});

Given(literal('SSH 先に接続できず停止を確かめられない'), T, function () {
  return abortLive.startUnreachableBlue(this);
});

When(literal('abort-blue または abort-green で yes と答える'), T, function () {
  return abortLive.answerYes(this.scene, 'abort-blue.sh');
});

Then(literal('aborted.txt は書かれず、停止未確認として終わる'), function () {
  assert.equal(this.scene.abort.status, 6, a.dump(this.scene));
  assert.equal(a.roleFile(this.scene, 'blue', 'aborted.txt'), null);
  assert.equal(a.roleFile(this.scene, 'blue', 'outcome.txt'), 'stop-unconfirmed\n');
});

// ---- 作られた直後の並行稼働実行(SPEC-011-06-1) ----

Given(literal('STARTED の parallel_run'), function () {
  withRequest(this, 'REQUESTED').runStatus = 'STARTED';
});

When(literal('中止スクリプトで yes と答える'), T, function () {
  return abortAll(this, 'abort-green.sh');
});

Then(literal('parallel_run は ABORTED になる'), function () {
  assert.equal(a.runRow(this.scene).status, 'ABORTED', a.dump(this.scene));
});
