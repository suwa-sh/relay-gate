// UC BDD(②)と ATDD(①)の step definition。検証側の順番(REQ-018)。どちらの feature も同じ文を使う
// (features/atdd/steps/order-background.steps.js は、このファイルを読み込むだけ)。補助は support/background-order-run.js。
// 仕様の「前のジョブ」は LOAD、「次のジョブ」は SUM。World の root は configure-feature-flags.steps.js の Before が作る。
'use strict';
const { Given, When, Then, After, AfterAll } = require('@cucumber/cucumber');
const o = require('./support/background-order-run');

const { assert } = o;
const LONG = { timeout: 120000 };

function sceneOf(world) {
  world.orderScene = world.orderScene || o.create(world.root);
  return world.orderScene;
}

After(LONG, async function () {
  if (this.orderScene) {
    await o.cleanup(this.orderScene);
  }
});

AfterAll(function () {
  o.pg.stopTempPostgres();
});

// 前のジョブを動かし、本番が終わって検証側の実装が動いているところまで進める
async function previousRunning(world) {
  const s = sceneOf(world);
  o.hold(s, 'green', 'LOAD');
  world.previous = await o.job(s, 'LOAD');
  await o.until(() => o.calls(s, 'green').includes('start LOAD'), 'the previous background to start');
}

async function previousFailed(world) {
  const s = sceneOf(world);
  o.exitWith(s, 'green', 'LOAD', 9);
  world.previous = await o.job(s, 'LOAD');
  await o.waitGreen(s, world.previous.runId, 'exitcode.txt');
}

async function startNext(world) {
  world.next = await o.job(sceneOf(world), 'SUM');
}

// ---- 順番(SPEC-018-01) ----

Given('前のジョブの本番が終わってから次のジョブの本番が始まり、前のジョブの検証側がまだ動いている', LONG, async function () {
  await previousRunning(this);
});

Given('前のジョブの本番と次のジョブの本番が重なっており、前のジョブの検証側がまだ動いている', LONG, async function () {
  const s = sceneOf(this);
  o.hold(s, 'green', 'LOAD');
  o.hold(s, 'blue', 'LOAD');
  this.previousJob = o.start(s, 'facade', 'relay-gate.sh', ['LOAD']);
  await o.until(() => o.calls(s, 'green').includes('start LOAD'), 'the previous background to start');
});

Given('検証側の順番の制御を切った設定で、前のジョブの検証側がまだ動いている', LONG, async function () {
  o.config(sceneOf(this), 'job-runtime.env', ['BACKGROUND_ORDER=off']);
  await previousRunning(this);
});

When('次のジョブの検証側を起動する', LONG, async function () {
  await startNext(this);
});

Then('次の本番の結果は待たずに返り、次の検証側の実装は前の検証側が終わってから始まる', LONG, async function () {
  const s = sceneOf(this);
  assert.equal(this.next.result.status, 0, this.next.result.stderr);
  await o.waitGreen(s, this.next.runId, 'waiting.txt');
  assert.match(o.green(s, this.next.runId, 'waiting.txt'), new RegExp(`^run_id=${this.previous.runId}$`, 'm'));
  await o.pause(1500);
  assert.deepEqual(o.calls(s, 'green'), ['start LOAD'], o.dump(s));
  o.release(s, 'green', 'LOAD');
  await o.waitGreen(s, this.next.runId, 'exitcode.txt');
  assert.deepEqual(o.calls(s, 'green'), ['start LOAD', 'end LOAD', 'start SUM', 'end SUM']);
});

Then('次の検証側の実装は前の検証側を待たずに始まる', LONG, async function () {
  const s = sceneOf(this);
  await o.waitGreen(s, this.next.runId, 'exitcode.txt');
  assert.deepEqual(o.calls(s, 'green'), ['start LOAD', 'start SUM', 'end SUM'], o.dump(s));
  assert.equal(o.green(s, this.next.runId, 'waiting.txt'), null);
});

// ---- 前が正常に終わらなかったとき(SPEC-018-02) ----

Given('前のジョブの検証側が失敗している', LONG, async function () {
  await previousFailed(this);
});

Given('前のジョブの検証側が、待つ上限を過ぎても終わらない', LONG, async function () {
  o.config(sceneOf(this), 'job-runtime.env', ['BACKGROUND_WAIT_LIMIT_SEC=1']);
  await previousRunning(this);
});

// 次の検証側が動き終わり、成功しなかった前の実行が記録に残っていることを確かめる
async function startedAlthough(world, result) {
  const s = sceneOf(world);
  await o.waitGreen(s, world.next.runId, 'exitcode.txt');
  assert.ok(o.calls(s, 'green').includes('end SUM'));
  assert.equal(o.green(s, world.next.runId, 'predecessors.txt'), `run_id=${world.previous.runId} result=${result}\n`);
}

Then('次の検証側の実装は動き、成功しなかった前の実行が記録に残る', LONG, async function () {
  await startedAlthough(this, 'failed');
});

Then('次の検証側の実装は動き、前が終わらなかったことが記録に残る', LONG, async function () {
  await startedAlthough(this, 'timeout');
});

// ---- 見回り・リラン(SPEC-018-03) ----

Given('次のジョブの検証側が、前の検証側の終わりを待っている', LONG, async function () {
  await previousRunning(this);
  await startNext(this);
  await o.waitGreen(sceneOf(this), this.next.runId, 'waiting.txt');
});

When('見回りを動かす', LONG, async function () {
  this.patrol = await o.command(sceneOf(this), 'ops', 'hang-detector.sh');
});

Then('待っている検証側は異常として知らせない', function () {
  assert.equal(this.patrol.status, 0, this.patrol.stderr);
  assert.ok(!this.patrol.stderr.includes('alert:'), this.patrol.stderr);
});

Given('前のジョブの検証側が失敗し、次のジョブの検証側がそのまま動いた', LONG, async function () {
  await previousFailed(this);
  await startNext(this);
  await o.waitGreen(sceneOf(this), this.next.runId, 'exitcode.txt');
});

When('前のジョブから順に検証側をリランする', LONG, async function () {
  const s = sceneOf(this);
  o.exitWith(s, 'green', 'LOAD', 0);
  this.reruns = [];
  for (const source of [this.previous.runId, this.next.runId]) {
    const rerun = await o.command(s, 'ops', 'background-rerun.sh', ['--source-run-id', source, '--role', 'green']);
    assert.equal(rerun.status, 0, rerun.stderr);
    const runId = rerun.stdout.match(/^run_id=(.+)$/m)[1];
    await o.waitGreen(s, runId, 'exitcode.txt');
    this.reruns.push(runId);
  }
});

Then('どちらの検証側も正常に終わる', function () {
  const s = sceneOf(this);
  assert.deepEqual(this.reruns.map((runId) => o.green(s, runId, 'exitcode.txt')), ['0\n', '0\n']);
  assert.deepEqual(o.calls(s, 'green').slice(-4), ['start LOAD', 'end LOAD', 'start SUM', 'end SUM']);
});

// ---- 確報(SPEC-018-04) ----

const requests = (s) => Number(o.pg.query(s.db, 'SELECT count(*) FROM final_crosscheck_requests')[0]);

Given('検証側がまだ動いている', LONG, async function () {
  o.database(sceneOf(this));
  await previousRunning(this);
});

Given('検証側が失敗している', LONG, async function () {
  o.database(sceneOf(this));
  await previousFailed(this);
});

When('確報クロスチェックを起動する', function () {
  this.final = o.start(sceneOf(this), 'final', 'final-crosscheck-runner.sh');
});

Then('検証側が終わってから、確報比較依頼が登録される', LONG, async function () {
  const s = sceneOf(this);
  await o.pause(2500);
  assert.equal(requests(s), 0);
  o.release(s, 'green', 'LOAD');
  await o.until(() => requests(s) === 1, 'the final request');
  assert.notEqual(o.green(s, this.previous.runId, 'exitcode.txt'), null);
});

Then('成功していない検証側の run_id が標準エラーに出て、終了コードは比較ツールのままである', LONG, async function () {
  const s = sceneOf(this);
  await o.until(() => requests(s) === 1, 'the final request');
  await o.command(s, 'final', 'final-crosscheck-worker.sh', ['--once', '--worker-id', 'w1']);
  const result = await this.final.done;
  assert.equal(result.status, 3, result.stderr);
  assert.ok(result.stderr.includes(`warn: background is not succeeded run_id=${this.previous.runId} role=green result=failed\n`), result.stderr);
});

// ---- 速報(SPEC-018-05) ----

Given('前の検証側が失敗したまま動いた検証側の速報比較が終わっている', LONG, async function () {
  const s = sceneOf(this);
  o.database(s);
  o.flags(s, 'background');
  await previousFailed(this);
  await startNext(this);
  await o.until(() => o.pg.query(s.db, `SELECT run_id FROM rapid_crosscheck_requests WHERE run_id = '${this.next.runId}'`).length === 1, 'the rapid request');
  await o.command(s, 'rapid', 'rapid-crosscheck-worker.sh', ['--once', '--worker-id', 'w1']);
});

When('速報比較結果を参照する', LONG, async function () {
  this.shown = await o.command(sceneOf(this), 'rapid', 'rapid-crosscheck-result.sh', ['--run-id', this.next.runId]);
});

Then('成功していなかった前の実行の run_id が出る', function () {
  const lines = this.shown.stdout.split('\n').slice(0, -1);
  assert.equal(lines.length, 10, this.shown.stdout + this.shown.stderr);
  assert.equal(lines[9], `predecessors_failed=${this.previous.runId}`);
  assert.ok(lines.includes('request_status=FAILED'), this.shown.stdout);
});
