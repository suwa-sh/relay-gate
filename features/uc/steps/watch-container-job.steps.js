// UC BDD(②)step definition。UC「コンテナで業務ジョブを見届ける」。補助と、コンテナの代わりにするものは support/container-run.js。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const h = require('./support/facade-harness');
const live = require('./support/live-run');
const c = require('./support/container-run');
const { liveScene } = require('./support/patrol-run');
const p = require('../../../ops/features/steps/support/patrol-scene');

const { literal } = h;
const LONG = { timeout: 60000 };
const RELAYED_BYTES = 600000;

// ---- 正常系 ----

Given(literal('業務処理のイメージに relay-gate の本体を重ねたコンテナがあり、成果物の置き場をマウントしている'), function () {
  c.defineJob(this, c.BLUE_ONLY, ['echo out', 'echo err >&2', 'exit 7']);
  c.useContainers(this);
});

When(literal('番人を最初のプロセスとして JOB001 を起動する'), LONG, async function () {
  c.startRelayGate(this);
  await c.finish(this);
});

Then(literal('マウントした置き場に stdout.log / stderr.log / exitcode.txt が残り、番人の終了コードは exitcode.txt の値と一致する'), function () {
  assert.deepEqual(['stdout.log', 'stderr.log', 'exitcode.txt'].map((name) => c.roleFile(this, name)), ['out\n', 'err\n', '7\n']);
  assert.equal(this.result.status, 7, this.result.stderr);
  const args = fs.readFileSync(path.join(c.binDir(this), 'containers', 'args'), 'utf8').split('\n');
  assert.ok(args.includes(`--mount=type=bind,source=${this.artifactRoot},destination=${this.artifactRoot}`), args.join('\n'));
  assert.ok(args.includes('--mount=type=image,source=relay-gate:1,destination=/opt/relay-gate'), args.join('\n'));
});

Given(literal('コンテナを使わない環境である'), function () {
  c.defineJob(this, c.BLUE_ONLY, ['echo out', 'exit 7']);
});

When(literal('relay-gate.env の LAUNCH_WITH=host のまま relay-gate.sh JOB001 を起動する'), function () {
  h.runRelayGate(this, ['JOB001']);
});

Then(literal('番人は起動されず、これまでと同じ結果が返る'), function () {
  assert.deepEqual([this.result.status, this.result.stdout], [7, 'out\n']);
  assert.ok(!fs.existsSync(path.join(this.logDir, 'entrypoint.sh.log')));
});

Given(literal('relay-gate のコマンドを同梱した構成で、実装は PATH を標準出力に出す'), function () {
  c.defineJob(this, c.BLUE_ONLY, ['echo "$PATH ${RELAY_GATE_JOB_PATH-unset}"']);
  this.entrypoint = path.join(c.bundledLayout(this), 'facade', 'bin', 'entrypoint.sh');
});

When(literal('番人から JOB001 を起動する'), LONG, async function () {
  c.startEntrypoint(this, ['JOB001'], this.entrypoint);
  await c.finish(this);
});

Then(literal('標準出力の PATH は、業務処理のイメージの元の値である'), function () {
  c.assertOriginalPath(this);
});

// ---- 使うコマンドの確認 ----
// イメージの作成は、ひな形の RUN の行を、flock の無い PATH で実行して確かめる

Given(literal('Containerfile のテンプレートで、土台のイメージに flock が無い'), function () {
  this.missingCommands = ['flock'];
});

When(literal('イメージを作る'), function () {
  c.runCheck(this, this.missingCommands);
});

Then(literal('イメージの作成は確認の行で失敗し、標準エラーに "missing: flock" が出る'), function () {
  assert.deepEqual(this.check, { status: 1, stdout: '', stderr: 'missing: flock\n' });
});

Given(literal('コンテナを使わないサーバーに flock と setsid が無い'), function () {
  this.missingCommands = ['flock', 'setsid'];
});

When(literal('作成ガイドの確認の行をそのサーバーで実行する'), function () {
  c.runCheck(this, this.missingCommands);
});

Then(literal('標準エラーに flock と setsid の両方の名前が出て、終了コード 1 で終わる'), function () {
  assert.deepEqual(this.check, { status: 1, stdout: '', stderr: 'missing: flock setsid\n' });
});

// ---- facade が先に消えたとき ----

Given(literal('番人のもとで foreground の実装が実行中である'), function () {
  c.startWaitingBlue(this);
});

When(literal('facade を強制終了する'), LONG, async function () {
  c.killFacade(this);
  if (this.pausedOutput) {
    this.containerRun.child.stdout.resume();
  } else {
    live.letFinish(this, 'blue');
  }
  await c.finish(this);
});

Then(literal('実装は最後まで動き、番人は標準エラーに成果物の場所を 1 行出して、実装の終了コードで終わる'), function () {
  c.assertInterrupted(this, 5);
});

Then(literal('実装の出力は成果物の置き場の stdout.log / stderr.log に残る'), function () {
  assert.equal(this.result.stdout, '');
  assert.deepEqual([c.roleFile(this, 'stdout.log'), c.roleFile(this, 'stderr.log')], ['done\n', '']);
});

Given(literal('facade が foreground の出力を中継している'), function () {
  // 受け取り手が読むのを止めて、中継が途中で止まった状態にする
  c.defineJob(this, c.BLUE_ONLY, [`head -c ${RELAYED_BYTES} /dev/zero | tr '\\0' a`, 'exit 5']);
  c.startEntrypoint(this).child.stdout.pause();
  this.pausedOutput = true;
  live.waitUntil(() => h.executionLog(this).includes(' INFO relay started '), 'the relay to start');
  assert.ok(!h.executionLog(this).includes(' INFO relay finished '));
});

Then(literal('番人は出力を出し直さず、標準エラーに成果物の場所を 1 行出して、実装の終了コードで終わる'), function () {
  assert.ok(this.result.stdout.length <= RELAYED_BYTES, String(this.result.stdout.length));
  c.assertInterrupted(this, 5);
});

Given(literal('番人のもとで、手元の foreground の実装が実行中である'), function () {
  c.startWaitingBlue(this, [live.WAIT_FOR_GO, 'exit 4']);
});

When(literal('facade と foreground の runner を強制終了し、そのあと実装が終了コード 4 で終わる'), LONG, async function () {
  c.killFacade(this);
  c.killRunner(this);
  assert.equal(this.containerRun.child.exitCode, null);
  live.letFinish(this, 'blue');
  await c.finish(this);
});

Then(literal('番人は実装の終わりを待ち、終了コード 4 で終わる'), function () {
  c.assertInterrupted(this, 4);
});

// ---- 停止の要求と端末の切断 ----

for (const signal of ['TERM', 'INT', 'HUP']) {
  When(literal(`番人へ ${signal} を送る`), LONG, async function () {
    this.containerRun.child.kill(`SIG${signal}`);
    if (signal === 'HUP') {
      live.letFinish(this, 'blue');
    }
    await c.finish(this);
  });
}

Then(literal('実装のプロセスグループが消え、aborted.txt が公開され、番人は終了コード 6 で終わり、標準エラーの最後の行が "relay-gate: status=aborted" で始まる'), function () {
  c.assertAborted(this);
});

Then(literal('実装は最後まで動き、番人は実装の終了コードで終わる'), function () {
  assert.deepEqual([this.result.status, this.result.stdout, this.result.stderr], [5, 'done\n', '']);
});

// ---- 本番と検証の 2 つのコンテナ ----

Given(literal('本番のコンテナと検証用のコンテナを同じ run_id で起動し、background の実装は終わらない'), function () {
  c.defineJob(this, c.PARALLEL, [live.WAIT_FOR_GO, 'exit 0'], [live.WAIT_FOR_GO, 'exit 0']);
  c.useContainers(this);
  c.startRelayGate(this);
  live.waitStarted(this, 'blue');
  live.waitStarted(this, 'green');
});

When(literal('foreground の実装が 0 で終わる'), LONG, async function () {
  this.finishedAt = Date.now();
  live.letFinish(this, 'blue');
  await c.finish(this);
});

Then(literal('本番のコンテナは 10 秒以内に終了コード 0 で終わり、検証用のコンテナは動き続ける'), function () {
  assert.equal(this.result.status, 0, this.result.stderr);
  assert.ok(Date.now() - this.finishedAt <= 10000);
  assertVerificationIsRunning(this);
});

function assertVerificationIsRunning(world) {
  const pid = Number(fs.readFileSync(path.join(c.binDir(world), 'containers', `relay-gate-${world.containerRunId}-verification`), 'utf8'));
  assert.ok(h.processAlive(pid), 'the verification container should be running');
  assert.ok(live.groupAlive(live.implementationGroup(world, world.containerRunId, 'green')), 'the green implementation should be running');
}

Given(literal('GREEN_MODE=background で、番人を --only なしで起動する'), function () {
  c.defineJob(this, c.PARALLEL, ['echo out', 'exit 3']);
  c.startEntrypoint(this);
});

When(literal('JOB001 が終わり、hang-detector.sh を実行する'), LONG, async function () {
  await c.finish(this);
  this.scene = liveScene(this);
  p.patrol(this.scene);
});

Then(literal('foreground の結果はそのまま返り、green の skipped.txt は reason=single-container で、kind=verification-not-started の alert が 1 行出る'), function () {
  assert.deepEqual([this.result.status, this.result.stdout, this.result.stderr], [3, 'out\n', '']);
  assert.equal(c.roleFile(this, 'skipped.txt', 'green'), 'reason=single-container\n');
  assert.deepEqual(live.starts(this, 'green'), []);
  assertOneAlert(this, 'verification-not-started');
});

function assertOneAlert(world, kind) {
  const alerts = world.scene.patrol.lines.filter((line) => line.startsWith('alert: '));
  assert.equal(alerts.length, 1, p.dump(world.scene));
  assert.ok(alerts[0].includes(` kind=${kind} run_id=${world.containerRunId} `), alerts[0]);
}

Given(literal('本番のコンテナと検証用のコンテナを同じ run_id で起動し、background の実装は実行中である'), function () {
  c.defineJob(this, c.PARALLEL, [live.WAIT_FOR_GO, 'exit 0'], [live.WAIT_FOR_GO, 'exit 0']);
  c.useContainers(this);
  c.startRelayGate(this);
  live.waitStarted(this, 'blue');
  live.waitStarted(this, 'green');
});

When(literal('本番のコンテナを強制終了し、hang-detector.sh を実行する'), LONG, async function () {
  c.killContainer(`relay-gate-${live.runIds(this)[0]}`);
  await c.finish(this);
  assert.equal(this.result.status, 6, this.result.stderr);
  this.scene = liveScene(this);
  p.patrol(this.scene);
});

Then(literal('kind=run-vanished の alert が 1 行出て、検証用のコンテナは動き続ける'), function () {
  assertOneAlert(this, 'run-vanished');
  assertVerificationIsRunning(this);
});
