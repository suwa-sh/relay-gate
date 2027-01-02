// ATDD(①)step definition。リランの 4 つの UC と、履歴・結果の見方。
//   SPEC-009-01-1・2 / SPEC-009-02-1 / SPEC-009-03-1〜3 / SPEC-009-04-1 / SPEC-005-02-9 / SPEC-011-06-2・3 / SPEC-012-01-1 / SPEC-012-02-1 /
//   SPEC-014-05-4 / SPEC-015-01-5
// 元の run は、管理 DB の行と成果物を置いて作る(ops/features/steps/support/abort-scene.js、rerun-scene.js)。起動した runner・実装・完了通知・
// worker は本物を動かす。ジョブスケジューラの起動から見る Scenario は、本物の relay-gate.sh を動かす(facade-harness.js)。
// World と Before / After、後始末は、ほかの ATDD の step と同じ(list-unsettled-anomalies.steps.js の冒頭)。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const h = require('../../uc/steps/support/facade-harness');
const live = require('../../uc/steps/support/live-run');
const { attach } = require('../../uc/steps/support/rerun-container');
const a = require('../../../ops/features/steps/support/abort-scene');
const r = require('../../../ops/features/steps/support/rerun-scene');
const { done, recreate, worker, runWorker } = require('../../../ops/features/steps/support/rerun-steps');
const { STARTED } = require('../../../ops/features/steps/support/abort-steps');
const c = require('../../../rapid-crosscheck/features/steps/support/crosscheck-scene');

const { literal } = h;
const T = { timeout: 60000 };
const REAL_NOTICE = path.join(c.BIN, 'rapid-crosscheck-runner.sh');

function fixture(world) {
  world.scene = attach(r.extend(a.create(path.join(world.root, 'rerun'))));
  return world.scene;
}

// リランして、新しい run_id を返す
async function rerun(scene, source, role) {
  await r.rerun(scene, source, role);
  assert.equal(scene.abort.status, 0, a.dump(scene));
  return r.newRunId(scene);
}

const parentOf = (scene, runId) => a.row(scene, 'parallel_runs', `run_id = '${runId}'`).parent_run_id;
const statusOf = (scene, runId) => a.row(scene, 'parallel_runs', `run_id = '${runId}'`).status;

// ---- 新しい run_id と系譜(SPEC-009-01) ----

Given(literal('完了済みの background green 実行 R1'), function () {
  a.slot(fixture(this), 'green', { files: done(0) });
});

When(literal('--source-run-id R1 --role green でリランする'), T, async function () {
  this.reran = await rerun(this.scene, a.RUN_ID, 'green');
});

Then(literal('新しい run_id R2 が発行され R2.parent_run_id = R1 となる'), T, function () {
  assert.notEqual(this.reran, a.RUN_ID);
  assert.equal(parentOf(this.scene, this.reran), a.RUN_ID);
  assert.equal(r.spec(this.scene, this.reran).parent_run_id, a.RUN_ID);
  r.finish(this.scene, this.reran, 'green');
  assert.equal(r.file(this.scene, this.reran, 'green', 'exitcode.txt'), '0\n');
});

Given(literal('R2 をさらにリランして R3 を作った'), T, async function () {
  a.slot(fixture(this), 'green', { files: done(1) });
  this.lineage = [a.RUN_ID];
  for (let i = 0; i < 2; i += 1) {
    const runId = await rerun(this.scene, this.lineage.at(-1), 'green');
    r.finish(this.scene, runId, 'green');
    this.lineage.push(runId);
  }
});

When(literal('R3 の parent_run_id をたどる'), T, function () {
  return a.run(this.scene, 'run-lineage.sh', ['--run-id', this.lineage[2]]);
});

Then(literal('R2 → R1 と追跡できる'), function () {
  const [r1, r2, r3] = this.lineage;
  assert.equal(this.scene.abort.status, 0, a.dump(this.scene));
  assert.deepEqual(this.scene.abort.lines.slice(1).map((line) => line.split('\t').slice(0, 3)), [['2', r3, r2], ['1', r2, r1], ['0', r1, '-']]);
});

// ---- 元の設定での起動(SPEC-009-02) ----

const NEW_IMPL = '/opt/app/impl-new.sh';

Given(literal('元の run 以降にジョブマップが変更された'), function () {
  const scene = fixture(this);
  a.slot(scene, 'green', { files: done(1) });
  r.writeImpl(scene, NEW_IMPL);
  fs.mkdirSync(scene.configDir, { recursive: true });
  fs.writeFileSync(path.join(scene.configDir, 'green-job-map.csv'),
    r.sandbox(scene, `job_id,work_dir,script,fixed_params,hang_detect_limit_minutes,map_version\nJOB001,/opt/app,${NEW_IMPL},[],90,v2\n`));
});

When(literal('リランする'), T, async function () {
  this.reran = await rerun(this.scene, a.RUN_ID, 'green');
  r.finish(this.scene, this.reran, 'green');
});

Then(literal('元の execution-spec.json の設定で起動される'), function () {
  assert.deepEqual(r.spec(this.scene, this.reran).slots, r.spec(this.scene, a.RUN_ID).slots);
  assert.equal(r.implCalls(this.scene).length, 1);
  assert.deepEqual(r.implCalls(this.scene, NEW_IMPL), []);
});

// ---- 対象の限定(SPEC-009-03、SPEC-014-05-4) ----

function assertRefused(scene, code, message) {
  assert.equal(scene.abort.status, code, a.dump(scene));
  assert.ok(scene.abort.errors[0].startsWith(message), a.dump(scene));
  assert.deepEqual(r.runIds(scene), scene.before.runs);
  assert.deepEqual(r.calls(scene, r.RUNNER.blue).concat(r.calls(scene, r.RUNNER.green)), []);
}

Given(literal('元の実行で blue が foreground'), function () {
  a.slot(fixture(this), 'blue', { mode: 'foreground', files: done(1) });
});

When(literal('--role blue でリランする'), T, function () {
  return r.rerun(this.scene, a.RUN_ID, 'blue');
});

Then(literal('リランせずエラー終了する'), function () {
  assertRefused(this.scene, 3, `error: source run is not rerunnable run_id=${a.RUN_ID} role=blue `);
});

Given(literal('元の green 実行が RUNNING'), function () {
  a.slot(fixture(this), 'green', { files: STARTED });
});

When(literal('--role green でリランする'), T, function () {
  return r.rerun(this.scene, a.RUN_ID, 'green');
});

Then(literal('実行中である旨のエラーで終了し、中止を促す'), function () {
  assertRefused(this.scene, 3, `error: source run is not rerunnable run_id=${a.RUN_ID} role=green `);
  assert.match(this.scene.abort.errors[0], / status=RUNNING/);
  assert.equal(this.scene.abort.errors[1], `hint: abort the run with abort-green.sh --run-id ${a.RUN_ID} before rerun`);
});

Given(literal('速報比較依頼が ABORTED'), function () {
  const scene = fixture(this);
  scene.request = { status: 'ABORTED' };
  a.slot(scene, 'green', { files: done(0) });
});

When(literal('--role rapid-crosscheck でリランする'), T, async function () {
  this.reran = await rerun(this.scene, a.RUN_ID, 'rapid-crosscheck');
});

Then(literal('新しい比較依頼だけが作成され、業務ジョブは再実行されない'), function () {
  const { scene } = this;
  assert.deepEqual(a.query(scene, 'SELECT run_id, status FROM rapid_crosscheck_requests ORDER BY requested_at'), [`${a.RUN_ID}|ABORTED`, `${this.reran}|REQUESTED`]);
  assert.deepEqual(a.query(scene, `SELECT 1 FROM slot_executions WHERE run_id = '${this.reran}'`), []);
  assert.deepEqual(r.calls(scene, r.RUNNER.green), []);
  assert.deepEqual(r.implCalls(scene), []);
  assert.deepEqual(r.runIds(scene), scene.before.runs);
});

Given(literal('成果物は消えたが管理 DB の行が残っている期限切れの実行'), function () {
  fixture(this).noRunDir = true;
});

When(literal('その実行を background 側リランしようとする'), T, function () {
  return r.rerun(this.scene, a.RUN_ID, 'green');
});

Then(literal('リランは元の execution-spec.json が無いことを標準エラーに出して非 0 の終了コードで終わる'), function () {
  assert.equal(statusOf(this.scene, a.RUN_ID), 'RUNNING');
  assertRefused(this.scene, 3, `error: execution-spec not found run_id=${a.RUN_ID} path: `);
});

// ---- foreground の復旧(SPEC-009-04) ----

// 1 回目だけ終了コード 1 で終わる業務ジョブ
function failingOnce(world) {
  live.setStandardFlags(h, world, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off');
  live.writeImpl(world, 'blue', ['echo "processed $*"', '[ "$(wc -l <"$0.started")" -ge 2 ]']);
}

const schedulerRun = async (world) => h.startRelayGate(world, ['JOB001', '20260830']).done;

Given(literal('foreground がエラー終了した'), T, async function () {
  failingOnce(this);
  assert.equal((await schedulerRun(this)).status, 1);
  [this.failedRunId] = live.runIds(this);
});

When(literal('復旧する'), T, async function () {
  // background-rerun.sh は受け付けず、正規ジョブの再実行を案内する
  const root = path.join(this.root, 'recover');
  fs.mkdirSync(root);
  const scene = a.create(root, { artifactRoot: this.artifactRoot, configDir: this.configDir, keepConfig: true });
  this.refused = await a.run(scene, 'background-rerun.sh', ['--source-run-id', this.failedRunId, '--role', 'blue']);
  this.recovered = await schedulerRun(this);
});

Then(literal('ジョブスケジューラの正規ジョブを再実行する'), function () {
  assert.equal(this.refused.status, 3, this.refused.stderr);
  assert.ok(this.refused.errors.some((line) => line.startsWith('hint: rerun the scheduler job instead')), this.refused.stderr);
  assert.equal(this.recovered.status, 0, this.recovered.stderr);
  assert.equal(live.starts(this, 'blue').length, 2);
  // どちらも正規ジョブの起動で、background 側のリランではない
  const parents = live.runIds(this).map((runId) => JSON.parse(fs.readFileSync(path.join(this.artifactRoot, 'facade', runId, 'execution-spec.json'), 'utf8')).parent_run_id);
  assert.deepEqual(parents, [null, null]);
});

// ---- リランした run の比較と終わり(SPEC-005-02-9、SPEC-011-06) ----

// 完了通知が本物の速報クロスチェックの登録まで届く、中止した run のリラン
async function rerunAborted(world) {
  const scene = fixture(world);
  scene.flags.RAPID_CROSSCHECK_RUNNER = REAL_NOTICE;
  a.slot(scene, 'green', { files: { ...STARTED, 'aborted.txt': '2026-08-30T12:40:00Z\n' } });
  world.reran = await rerun(scene, a.RUN_ID, 'green');
}

Given(literal('中止した run を background-rerun でリランした'), T, function () {
  return rerunAborted(this);
});

When(literal('新しい run の両系が成功する'), T, function () {
  const args = ['blue-completed', '--run-id', this.reran, '--job-id', 'JOB001', '--exit-code', '0'];
  const proc = spawnSync(REAL_NOTICE, args, { encoding: 'utf8', env: a.commandEnv(this.scene) });
  assert.equal(proc.status, 0, proc.stderr);
  r.finish(this.scene, this.reran, 'green');
});

Then(literal('新しい run_id で速報比較依頼が作成される'), T, function () {
  const requests = () => a.query(this.scene, 'SELECT run_id, status FROM rapid_crosscheck_requests');
  r.waitUntil(() => requests().length > 0, 'the comparison request');
  assert.deepEqual(requests(), [`${this.reran}|REQUESTED`]);
  assert.equal(statusOf(this.scene, a.RUN_ID), 'ABORTED');
});

Given(literal('--role rapid-crosscheck でリランした parallel_run'), T, async function () {
  // 比較が成功するものと、差分が見つかるもの
  this.compared = [];
  for (const exit of [0, 1]) {
    const scene = r.extend(a.create(path.join(this.root, `compared-${exit}`)));
    await recreate(scene);
    c.writeTool(worker(scene), 'compare.sh', { exit });
    this.compared.push(scene);
  }
  [this.scene] = this.compared;
});

When(literal('速報比較依頼が SUCCEEDED または FAILED になる'), T, async function () {
  for (const scene of this.compared) {
    assert.equal(statusOf(scene, scene.names.R2), 'RUNNING');
    await runWorker(scene);
  }
});

Then(literal('parallel_run は COMPLETED になる'), T, function () {
  if (this.compared) {
    assert.deepEqual(this.compared.map((scene) => a.row(scene, 'rapid_crosscheck_requests', `run_id = '${scene.names.R2}'`).status), ['SUCCEEDED', 'FAILED']);
    this.compared.forEach((scene) => assert.equal(statusOf(scene, scene.names.R2), 'COMPLETED', a.dump(scene)));
    return;
  }
  r.waitUntil(() => statusOf(this.scene, this.reran) === 'COMPLETED', 'the run to be COMPLETED');
});

Given(literal('--role green でリランした parallel_run'), T, function () {
  return rerunAborted(this);
});

When(literal('background green slot が終端する'), T, function () {
  assert.equal(statusOf(this.scene, this.reran), 'RUNNING');
  r.finish(this.scene, this.reran, 'green');
});

// ---- 結果と履歴の見方(SPEC-012-01-1、SPEC-012-02-1) ----

function launchHeadless(world, file, args) {
  const env = h.launchEnv(world);
  for (const key of ['TERM', 'DISPLAY', 'WAYLAND_DISPLAY', 'RELAY_GATE_HOME']) {
    delete env[key];
  }
  const proc = spawnSync(file, args, { cwd: world.root, env, stdio: ['ignore', 'pipe', 'pipe'], timeout: 30000, encoding: 'utf8' });
  const name = [path.basename(file), ...args].join(' ');
  assert.equal(proc.error, undefined, name);
  assert.equal(proc.signal, null, name);
  assert.ok(Number.isInteger(proc.status), name);
  return { name, status: proc.status, stdout: proc.stdout, stderr: proc.stderr };
}

Given(literal('任意のスクリプトを起動'), T, async function () {
  const scene = fixture(this);
  a.slot(scene, 'green', { files: done(1) });
  // 画面の無い端末と同じ環境で、成功と、受け付けないときを起こす
  Object.assign(scene.commandEnv, { DISPLAY: undefined, WAYLAND_DISPLAY: undefined, TERM: undefined });
  this.shown = [];
  for (const [name, ...args] of [['list-anomalies.sh'], ['run-lineage.sh', '--run-id', a.RUN_ID], ['hang-detect-trend.sh'], ['abort-green.sh', '--run-id', a.RUN_ID],
    ['background-rerun.sh', '--source-run-id', a.RUN_ID, '--role', 'green'], ['run-lineage.sh', '--run-id', 'abc']]) {
    this.shown.push(await a.run(scene, name, args));
  }
  live.setStandardFlags(h, this, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off');
  live.writeImpl(this, 'blue', ['echo "blue: processed 120 rows"', 'echo "blue: warn skipped 2 rows" >&2']);
  const bin = path.join(h.FACADE_HOME, 'bin');
  h.flushFlags(this);
  this.facadeCommands = [
    launchHeadless(this, path.join(bin, 'facade.sh'), ['JOB001']),
    launchHeadless(this, path.join(bin, 'validate-config.sh'), ['--feature-flag', this.envPath]),
    launchHeadless(this, this.flags.BLUE_RUNNER, ['--help']),
    launchHeadless(this, path.join(bin, 'facade.sh'), []),
  ];
});

When(literal('結果を確認する'), function () {
  this.codes = this.shown.map(({ status }) => status);
});

Then(literal('GUI を必要とせず標準出力・標準エラー・終了コードで判定できる'), function () {
  assert.deepEqual(this.codes, [0, 0, 0, 2, 0, 2], this.shown.map(({ name, stderr }) => `${name}: ${stderr}`).join('\n'));
  for (const { status, stdout, stderr } of this.shown) {
    assert.ok(status === 0 ? stdout.length > 0 : /^error: /m.test(stderr));
  }
  const [facade, validate, runnerHelp, facadeNoJob] = this.facadeCommands;
  assert.deepEqual(this.facadeCommands.map(({ status }) => status), [0, 0, 0, 2], JSON.stringify(this.facadeCommands));
  assert.equal(facade.stdout, 'blue: processed 120 rows\n');
  assert.equal(facade.stderr, 'blue: warn skipped 2 rows\n');
  assert.ok(runnerHelp.stdout.includes('runner-if-version=1'), runnerHelp.stdout);
  assert.ok(facadeNoJob.stderr.split('\n').includes('error: JOB_ID required'), facadeNoJob.stderr);
  for (const { name, stdout, stderr } of [...this.shown, ...this.facadeCommands]) {
    assert.ok(!/\u001b/.test(stdout + stderr), `${name} must not write terminal control sequences`);
  }
});

Given(literal('ジョブが実行された'), T, async function () {
  failingOnce(this);
  this.history = [await schedulerRun(this), await schedulerRun(this)];
});

When(literal('履歴を調べる'), function () {
  // ジョブ ID を含む成果物名と終了コードを照合して、実行履歴ごとの run_id を探す。
  this.found = live.runIds(this).map((runId) => ({
    runId,
    exitCode: fs.readFileSync(path.join(this.artifactRoot, 'facade', runId, 'blue', 'exitcode.txt'), 'utf8').trim(),
    stdout: fs.readFileSync(path.join(this.artifactRoot, 'facade', runId, 'blue', 'stdout.log'), 'utf8'),
    logged: fs.readFileSync(path.join(this.logDir, 'facade.sh.log'), 'utf8').split('\n').filter((line) => line.includes(` ${runId} `)),
  }));
});

Then(literal('ジョブスケジューラの実行履歴と relay-gate の成果物・実行ログで追跡できる'), function () {
  // 2 つの実行は同じ秒に始まることがある(run_id の順が起動の順とは限らない)ため、終了コードの順で比べる
  const byExitCode = (rows) => rows.sort(([left], [right]) => left - right);
  assert.deepEqual(byExitCode(this.found.map(({ exitCode, stdout }) => [Number(exitCode), stdout])), byExitCode(this.history.map(({ status, stdout }) => [status, stdout])));
  for (const { status } of this.history) {
    const matches = this.found.filter(({ runId, exitCode }) => /^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$/.test(runId) && exitCode === String(status));
    assert.equal(matches.length, 1, `one run for JOB001 with exit code ${status}`);
  }
  this.found.forEach(({ runId, logged, exitCode }) => {
    const runDir = path.join(this.artifactRoot, 'facade', runId);
    assert.equal(JSON.parse(fs.readFileSync(path.join(runDir, 'execution-spec.json'), 'utf8')).run_id, runId);
    for (const name of ['started-at.txt', 'stdout.log', 'stderr.log', 'exitcode.txt']) {
      assert.ok(fs.existsSync(path.join(runDir, 'blue', name)), `blue/${name} should exist for ${runId}`);
    }
    assert.ok(logged.some((line) => line.includes('INFO run started ')) && logged.some((line) => line.includes(` exit_code=${exitCode}`)), logged.join('\n'));
    assert.ok(logged.some((line) => line.includes(' slot started slot=blue mode=foreground ')), logged.join('\n'));
    assert.ok(logged.some((line) => line.includes(` relay started run_id=${runId} role=blue exit_code=${exitCode} `)), logged.join('\n'));
    assert.ok(logged.some((line) => line.includes(` relay finished run_id=${runId} `)), logged.join('\n'));
    assert.ok(h.standardRunnerLogEntries(this, runId).length > 0, `missing slot runner log for ${runId}`);
  });
});

// ---- コンテナの中でのリラン(SPEC-015-01-5) ----

Given(literal('コンテナを使う設定で、検証側の実行が失敗して終わった run'), function () {
  const scene = fixture(this);
  scene.useContainers(scene);
  a.slot(scene, 'green', { files: done(1) });
});

When(literal('検証側の再実行を起動する'), T, async function () {
  this.reran = await rerun(this.scene, a.RUN_ID, 'green');
});

Then(literal('検証用のコンテナの中で runner が起動し、新しい run_id の成果物がマウントした置き場に残る'), T, function () {
  this.scene.assertContainer(this.scene);
  r.finish(this.scene, this.reran, 'green');
  assert.equal(r.file(this.scene, this.reran, 'green', 'exitcode.txt'), '0\n');
  this.scene.assertContainerGone(this.scene);
});
