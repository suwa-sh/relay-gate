// ATDD(①)step definition。UC「コンテナで業務ジョブを見届ける」。SPEC-015-01-1〜4 / SPEC-015-02-1〜3 / SPEC-015-03-1〜2
// (SPEC-015-01-5 は検証側の再実行 background-rerun.sh が要るため、リランを作る段で実装する)。
// 補助と、コンテナの代わりにするものは features/uc/steps/support/container-run.js。後始末は select-slot… の step ファイルにある。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const h = require('../../uc/steps/support/facade-harness');
const live = require('../../uc/steps/support/live-run');
const c = require('../../uc/steps/support/container-run');

const { literal } = h;
const LONG = { timeout: 60000 };
const ARTIFACTS = ['exitcode.txt', 'impl-exitcode.txt', 'impl-process.txt', 'started-at.txt', 'stderr.log', 'stdout.log'];

function defineSimpleJob(world) {
  c.defineJob(world, c.BLUE_ONLY, ['echo out', 'echo err >&2', 'exit 7']);
}

async function runJob(world) {
  c.startRelayGate(world);
  await c.finish(world);
  return { ...world.result, files: fs.readdirSync(path.join(world.artifactRoot, 'facade', world.containerRunId, 'blue')).sort() };
}

const EXPECTED = { status: 7, stdout: 'out\n', stderr: 'err\n', files: ARTIFACTS };

Given(literal('コンテナを使わない環境'), function () {
  defineSimpleJob(this);
});

Given(literal('業務処理のイメージに relay-gate のイメージを読み取り専用で重ねたコンテナ'), function () {
  defineSimpleJob(this);
  c.useContainers(this);
});

When(literal('業務ジョブを起動する'), LONG, async function () {
  this.outcome = await runJob(this);
});

Then(literal('番人なしで、これまでと同じ結果が返る'), function () {
  assert.deepEqual(this.outcome, EXPECTED);
  assert.ok(!fs.existsSync(path.join(this.logDir, 'entrypoint.sh.log')));
});

Then(literal('コンテナなしと同じ形の成果物が、マウントした置き場に残る'), function () {
  assert.deepEqual(this.outcome, EXPECTED);
  assert.ok(fs.existsSync(path.join(this.logDir, 'entrypoint.sh.log')));
});

Given(literal('コンテナを使わず起動スクリプトから起動した本番の実行中'), function () {
  c.defineJob(this, c.BLUE_ONLY, [live.WAIT_FOR_GO, 'echo done', 'exit 5']);
  c.startRelayGate(this);
  live.waitStarted(this, 'blue');
});

Given(literal('番人のもとで foreground の実行中'), function () {
  c.startWaitingBlue(this);
});

When(literal('facade だけを強制終了する'), LONG, killFacadeAndFinish);
When(literal('facade を強制終了する'), LONG, killFacadeAndFinish);

async function killFacadeAndFinish() {
  c.killFacade(this);
  live.letFinish(this, 'blue');
  await c.finish(this);
}

Then(literal('本番の終わりを待って、本番の本当の終了コードが返る'), function () {
  c.assertInterrupted(this, 5);
});

Then(literal('実装は最後まで動き、番人の終了コードは実装の終了コードと一致する'), function () {
  c.assertInterrupted(this, 5);
  assert.equal(c.roleFile(this, 'stdout.log'), 'done\n');
});

Given(literal('コンテナなしで動いている業務ジョブ'), LONG, async function () {
  defineSimpleJob(this);
  this.outcome = await runJob(this);
  assert.deepEqual(this.outcome, EXPECTED);
});

When(literal('起動スクリプトの設定だけをコンテナに変える'), LONG, async function () {
  c.useContainers(this);
  this.outcome = await runJob(this);
});

Then(literal('ジョブ定義を変えずにコンテナで動き、同じ形の結果が返る'), function () {
  assert.deepEqual(this.outcome, EXPECTED);
  assert.ok(fs.existsSync(path.join(this.logDir, 'entrypoint.sh.log')));
});

Given(literal('同梱したコマンドを使う構成'), function () {
  c.defineJob(this, c.BLUE_ONLY, ['echo "$PATH ${RELAY_GATE_JOB_PATH-unset}"']);
  c.useContainers(this, c.bundledLayout(this));
});

When(literal('実装から PATH を見る'), LONG, async function () {
  c.startRelayGate(this);
  await c.finish(this);
});

Then(literal('業務処理のイメージの元の値である'), function () {
  c.assertOriginalPath(this);
});

Given(literal('番人のもとで本番と検証を別のコンテナで動かし、検証が終わらない'), function () {
  c.defineJob(this, c.PARALLEL, [live.WAIT_FOR_GO, 'exit 3'], [live.WAIT_FOR_GO, 'exit 0']);
  c.useContainers(this);
  c.startRelayGate(this);
  live.waitStarted(this, 'blue');
  live.waitStarted(this, 'green');
});

When(literal('本番の実装が終わる'), LONG, async function () {
  live.letFinish(this, 'blue');
  await c.finish(this);
});

Then(literal('検証の終了を待たずに本番の終了コードが返る'), function () {
  assert.equal(this.result.status, 3, this.result.stderr);
  assert.ok(live.groupAlive(live.implementationGroup(this, this.containerRunId, 'green')));
});

Given(literal('土台のイメージに flock が無い'), function () {
  this.missingCommands = ['flock'];
});

Given(literal('コンテナを使わないサーバーに flock が無い'), function () {
  this.missingCommands = ['flock'];
});

// ひな形の RUN の行を、flock の無い PATH で実行する(イメージの作成の代わり)
When(literal('Containerfile のテンプレートでイメージを作る'), function () {
  c.runCheck(this, this.missingCommands);
});

When(literal('作成ガイドの確認の行を実行する'), function () {
  c.runCheck(this, this.missingCommands);
});

for (const text of ['flock の名前が出て、イメージの作成が失敗する', 'flock の名前が出て、0 以外で終わる']) {
  Then(literal(text), function () {
    assert.deepEqual(this.check, { status: 1, stdout: '', stderr: 'missing: flock\n' });
  });
}
