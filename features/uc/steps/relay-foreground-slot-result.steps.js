// UC BDD(②)step definition。uc_id=f0147a84(foreground slot の結果をジョブスケジューラへ中継する)。
// 「ジョブスケジューラが relay-gate.sh JOB001 を実行する」は select-slot-mode-and-launch-runners.steps.js の定義を使う。
// 実装は一時ディレクトリの本物のスクリプトで、標準の slot runner がローカル実行する(support/live-run.js)。
// 起動・管理 DB・後始末は support/facade-harness.js(後始末の After は select-slot… の step ファイルにある)。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const h = require('./support/facade-harness');
const live = require('./support/live-run');
const verification = require('../../../facade/features/steps/support/verification');

const { literal } = h;
const PARALLEL = 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background';
const PARALLEL_WITHOUT_DB = 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off';

function defineJob(world, flags, blue, green = ['exit 0']) {
  live.setStandardFlags(h, world, flags);
  live.writeImpl(world, 'blue', blue);
  live.writeImpl(world, 'green', green);
  if (!flags.includes('RAPID_CROSSCHECK_MODE=off')) {
    h.startManagementDb(world);
  }
}

function blueLog(world, name) {
  return fs.readFileSync(path.join(h.runDir(world), 'blue', name), 'utf8');
}

function assertSameAsBlue(world) {
  assert.equal(world.result.stdout, blueLog(world, 'stdout.log'));
  assert.equal(world.result.stderr, blueLog(world, 'stderr.log'));
}

function assertNoStatusLine(world) {
  assert.ok(!world.result.stderr.split('\n').some((line) => line.startsWith('relay-gate:')), h.dump(world));
}

// ---- foreground の 3 ファイルをそのまま中継する(SPEC-002-02) ----

// 「feature flag に … がある」は persist-execution-spec.steps.js の定義を使う
Given(literal('blue の実装は stdout に "processed 120 rows" を、stderr に "warn: skipped 2 rows" を出し終了コード 0 で終了する'), function () {
  defineJob(this, PARALLEL, ['printf "processed 120 rows"', 'printf "warn: skipped 2 rows" >&2', 'exit 0']);
});

Then(literal('ジョブスケジューラが受け取る標準出力は "processed 120 rows" とバイト単位で同一である'), function () {
  assert.equal(this.result.stdout, 'processed 120 rows');
});

Then(literal('標準エラーは "warn: skipped 2 rows" とバイト単位で同一である'), function () {
  assert.equal(this.result.stderr, 'warn: skipped 2 rows');
});

Then(literal('終了コードは 0 である'), function () {
  h.assertExit(this, 0);
});

Then(literal('標準出力・標準エラーに run_id や relay-gate の文字列は含まれない'), function () {
  for (const text of [this.result.stdout, this.result.stderr]) {
    assert.ok(!text.includes(this.runId) && !text.includes('relay-gate'), h.dump(this));
  }
});

// ---- 終了コード ----

Given(literal('blue の実装は終了コード 4 で終了する'), function () {
  defineJob(this, PARALLEL_WITHOUT_DB, ['echo e1 >&2', 'exit 4']);
});

Then(literal('ジョブスケジューラが受け取る終了コードは 4 である'), function () {
  h.assertExit(this, 4);
});

Then(literal('標準エラーは blue の stderr.log とバイト単位で同一で、"relay-gate:" で始まる行は無い'), function () {
  assertSameAsBlue(this);
  assertNoStatusLine(this);
});

Given(literal('blue の実装は stderr に "business error" を出し、1 回目は終了コード 6、2 回目は 3 で終了する'), function () {
  defineJob(this, PARALLEL_WITHOUT_DB, ['printf "business error" >&2', 'mkdir "$0.first" 2>/dev/null && exit 6', 'exit 3']);
});

When(literal('ジョブスケジューラが relay-gate.sh JOB001 を 2 回続けて実行する'), function () {
  this.results = [1, 2].map(() => {
    h.runRelayGate(this, ['JOB001']);
    return this.result;
  });
});

Then(literal('受け取る終了コードは 6 と 3 で、標準エラーはどちらも "business error" とバイト単位で同一である'), function () {
  assert.deepEqual(this.results.map(({ status, stderr }) => [status, stderr]), [[6, 'business error'], [3, 'business error']]);
});

Then(literal('2 回目の実装も起動される(1 回目はもう動いていない)'), function () {
  assert.equal(live.starts(this, 'blue').length, 2);
});

// ---- background と速報クロスチェックに影響されない ----

Given(literal('BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background で blue は終了コード 0、green は終了コード 1 で終了する'), function () {
  defineJob(this, PARALLEL, ['echo out', 'echo err >&2', 'exit 0'], ['echo green-out', 'exit 1']);
});

Then(literal('ジョブスケジューラが受け取る終了コードは 0 であり、標準出力・標準エラーは blue の stdout.log / stderr.log と同一である'), function () {
  h.assertExit(this, 0);
  assert.equal(this.result.stdout, 'out\n');
  assertSameAsBlue(this);
});

Given(literal('BLUE_MODE=foreground GREEN_MODE=background で blue は 5 秒、green は 600 秒で終了する'), function () {
  // 実装の代わりに、同じ時間だけ動くテスト用 runner を使う(600 秒待つ green は Scenario の終了時に止める)
  h.setFlags(this, PARALLEL_WITHOUT_DB);
  h.supplementFlags(this);
  h.setSlotBehavior(this, 'green', { kind: 'hold', sec: 600 });
  h.setSlotBehavior(this, 'blue', { kind: 'result', code: 0, delaySec: 5 });
});

Then(literal('facade は blue 終了後 10 秒以内に応答し、その時点で green は実行中である'), function () {
  h.assertExit(this, 0);
  const elapsedMs = this.facadeEndedAtMs - fs.statSync(`${h.runnerOf(this, 'blue')}.finished`).mtimeMs;
  assert.ok(elapsedMs <= 10000, `relay-gate.sh ended ${elapsedMs} ms after blue finished`);
  assert.ok(h.processAlive(h.runnerPid(h.runnerOf(this, 'green'))), 'green should still be running');
});

// ---- 並行稼働実行を閉じる(SPEC-011-01) ----

Given(literal('RAPID_CROSSCHECK_MODE=background で parallel_runs の run_id が RUNNING である'), function () {
  defineJob(this, PARALLEL, [live.WAIT_FOR_GO, 'exit 0'], [live.WAIT_FOR_GO, 'exit 0']);
  this.liveRun = h.startRelayGate(this, ['JOB001']);
  live.waitStarted(this, 'green');
  live.waitUntil(() => h.dbRows(this, 'SELECT status FROM parallel_runs')[0] === 'RUNNING', 'parallel_runs to be RUNNING');
});

When(literal('facade が foreground の 3 ファイルを中継し終え、検証の受け持ちが foreground の終了を確かめる'), { timeout: 60000 }, async function () {
  live.letFinish(this, 'blue');
  this.result = await this.liveRun.done;
  h.assertExit(this, 0);
  live.waitUntil(() => h.dbRows(this, 'SELECT status FROM parallel_runs')[0] !== 'RUNNING', 'parallel_runs to be closed');
});

Then(literal('parallel_runs の該当行は status=COMPLETED で completed_at が設定されている'), function () {
  assert.deepEqual(h.dbRows(this, 'SELECT status, completed_at IS NOT NULL FROM parallel_runs'), ['COMPLETED|t']);
});

Then(literal('green(background)がまだ実行中でも COMPLETED である'), function () {
  const [runId] = live.runIds(this);
  assert.ok(live.groupAlive(live.implementationGroup(this, runId, 'green')), 'green should still be running');
});

Given(literal('RAPID_CROSSCHECK_MODE=off である'), function () {
  defineJob(this, PARALLEL_WITHOUT_DB, ['exit 0']);
});

When(literal('facade が foreground の 3 ファイルを中継し終える'), function () {
  h.runRelayGate(this, ['JOB001']);
});

Then(literal('管理 DB への接続は発生しない'), function () {
  h.assertExit(this, 0);
  assert.ok(!h.psqlCalled(this), 'RDB client must not be called');
});

// ---- runner が消えたとき ----

Given(literal('blue runner が exitcode.txt を書く前に異常終了し、実装も動いておらず、終了コードの記録も無い'), function () {
  h.setFlags(this, `${PARALLEL} BLUE_IMPL=v1 GREEN_IMPL=v2`);
  h.supplementFlags(this);
  h.startManagementDb(this);
  h.writeExecutable(
    h.runnerOf(this, 'blue'),
    [
      '#!/usr/bin/env bash',
      'if [ "${1:-}" = "--help" ]; then echo "runner-if-version=1"; exit 0; fi',
      'date -u +%Y-%m-%dT%H:%M:%SZ >"$RELAY_GATE_ARTIFACT_ROOT/facade/$2/blue/started-at.txt"',
      'kill -KILL "$$"',
      '',
    ].join('\n'),
  );
});

When(literal('facade の wait が戻る'), function () {
  h.runRelayGate(this, ['JOB001']);
});

Then(literal('facade は終了コード 6 で終了する'), function () {
  h.assertExit(this, 6);
});

Then(literal('標準エラーの最後の行が "relay-gate: status=result-unknown rerun=check run_id=<run_id>" で始まる'), function () {
  const last = this.result.stderr.trimEnd().split('\n').pop();
  assert.ok(last.startsWith(`relay-gate: status=result-unknown rerun=check run_id=${this.runId}`), h.dump(this));
});

Then(
  literal('RAPID_CROSSCHECK_MODE=background の parallel_runs は COMPLETED になる(foreground の slot 実行は、中止まで RUNNING とみなす)'),
  function () {
    assert.deepEqual(h.dbRows(this, 'SELECT status FROM parallel_runs'), ['COMPLETED']);
    assert.deepEqual(verification.statusHistory(this.db, this.runId), ['STARTED', 'RUNNING', 'COMPLETED']);
  },
);

Given(literal('blue の実装が手元で実行中で、あと 5 秒で標準出力に "done" を書いて終了コード 0 で終わる'), function () {
  defineJob(this, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off', ['sleep 5', 'echo done', 'exit 0']);
  this.liveRun = h.startRelayGate(this, ['JOB001']);
  live.waitStarted(this, 'blue');
  [this.runId] = live.runIds(this);
});

When(literal('blue runner だけを強制終了する'), { timeout: 60000 }, async function () {
  const runners = live.pidsOf(`--run-id ${this.runId} --job-id JOB001 --role blue`);
  assert.ok(runners.length > 0, 'the runner should be running');
  runners.forEach((pid) => process.kill(pid, 'SIGKILL'));
  this.result = await this.liveRun.done;
});

Then(literal('標準出力が "done"、終了コードが 0 で、facade/<run_id>/blue/exitcode.txt に 0 がある'), function () {
  assert.equal(this.result.stdout, 'done\n');
  h.assertExit(this, 0);
  assert.equal(blueLog(this, 'exitcode.txt'), '0\n');
});

Then(literal('標準エラーに "relay-gate:" で始まる行は無い'), function () {
  assertNoStatusLine(this);
});

Given(literal('blue runner が exitcode.txt を書く前に異常終了した(started-at.txt のみ存在)'), function () {
  h.setFlags(this, `${PARALLEL} BLUE_IMPL=v1 GREEN_IMPL=v2`);
  h.supplementFlags(this);
  h.startManagementDb(this);
  h.writeExecutable(
    h.runnerOf(this, 'blue'),
    [
      '#!/usr/bin/env bash',
      'if [ "${1:-}" = "--help" ]; then echo "runner-if-version=1"; exit 0; fi',
      'date -u +%Y-%m-%dT%H:%M:%SZ >"$RELAY_GATE_ARTIFACT_ROOT/facade/$2/blue/started-at.txt"',
      'exit 1',
      '',
    ].join('\n'),
  );
});

Then(literal('標準エラーに "error: foreground runner result incomplete run_id=<run_id> role=blue" が出る'), function () {
  assert.equal(this.result.stdout, '');
  assert.equal(this.result.stderr, `error: foreground runner result incomplete run_id=${this.runId} role=blue\nartifact_dir: ${path.join(h.runDir(this), 'blue')}\n`);
});

Then(literal('RAPID_CROSSCHECK_MODE=background の parallel_runs は RUNNING のままである'), function () {
  assert.deepEqual(h.dbRows(this, 'SELECT status, completed_at IS NULL FROM parallel_runs'), ['RUNNING|t']);
});

When(literal('ジョブスケジューラが facade.sh JOB001 を実行する'), function () {
  h.runRelayGate(this, ['JOB001'], { facade: h.FACADE_SH });
});
