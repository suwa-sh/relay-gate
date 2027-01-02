// ATDD(①)step definition。速報クロスチェックの 5 つの UC と「監視記録を保存する」。
//   SPEC-001-01-6 / SPEC-005-01-1〜7 / SPEC-005-02-1〜8・10 / SPEC-005-03-1〜6 / SPEC-005-04-2・3 / SPEC-005-05-1 / SPEC-005-06-1・2・5 /
//   SPEC-007-01-1・2 / SPEC-007-02-1・2 / SPEC-008-02-1 / SPEC-008-03-1・3〜5 / SPEC-008-05-1 / SPEC-008-06-1〜3 / SPEC-011-02-1・2
// 対象外: SPEC-005-02-9・SPEC-011-06-2・3(リランのコマンドが要る)
// 完了通知は、本物の relay-gate.sh・標準の slot runner・rapid-crosscheck-runner.sh をつないで起こす(features/uc/steps/support/crosscheck-run.js)。
// 依頼の処理は、管理 DB の行を置いて worker を動かす(rapid-crosscheck/features/steps/support/crosscheck-scene.js)。
// World と Before / After、後始末は、ほかの ATDD の step と同じ(list-unsettled-anomalies.steps.js の冒頭)。
'use strict';
const { Given, When, Then, After } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const YAML = require('yaml');
const h = require('../../uc/steps/support/facade-harness');
const live = require('../../uc/steps/support/live-run');
const run = require('../../uc/steps/support/crosscheck-run');
const job = require('../../uc/steps/support/business-job');
const patrolRun = require('../../uc/steps/support/patrol-run');
const pg = require('../../../facade/features/steps/support/temp-postgres');
const p = require('../../../ops/features/steps/support/patrol-scene');
const anomaly = require('../../../ops/features/steps/support/anomaly-scene');
const { files, exitCode, assertAlerts, RUN } = require('../../../ops/features/steps/support/patrol-steps');
const c = require('../../../rapid-crosscheck/features/steps/support/crosscheck-scene');

const { literal } = h;
const T = { timeout: 60000 };
const CONTRACT = path.join(__dirname, '../../../docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml');
const RDRA = path.join(__dirname, '../../../docs/rdra/latest');
const BLUE_HELD = { flags: 'BLUE_MODE=background GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=background', blue: run.HOLD };
const GREEN_HELD = { green: run.HOLD };

// 確報の受け入れ条件と同じ文は、確報の Scenario では final-crosscheck.steps.js が World に置いた処理を使う
const forEither = (text, rapid) => async function () {
  const final = this.finalSteps && this.finalSteps[text];
  return (final || rapid).call(this);
};

After(function () {
  if (this.crosscheck) {
    c.cleanup(this.crosscheck);
  }
});

const rapidRun = (world) => run.row(world, 'rapid_runs');
const liveRequest = (world) => run.row(world, 'rapid_crosscheck_requests');
const requestCount = (world) => Number(h.dbRows(world, 'SELECT count(*) FROM rapid_crosscheck_requests')[0]);

async function start(world, options) {
  run.prepare(world, options);
  await run.run(world);
}

// 待たせてある slot を終わらせ、完了通知まで見届ける
function finish(world, role) {
  live.letFinish(world, role);
  world.notified = run.waitNotice(world, role);
  run.settle(world);
}

function assertNoUri(world, table) {
  const names = h.dbRows(world, `SELECT column_name FROM information_schema.columns WHERE table_name = '${table}'`);
  assert.ok(names.length > 0 && names.every((name) => !/uri|artifact|path/.test(name)), names.join(' '));
}

// ---- 完了通知(SPEC-001-01-6、SPEC-005-01、SPEC-011-02-1) ----

Given(literal('RAPID_CROSSCHECK_RUNNER と RAPID_CROSSCHECK_WORKER が設定されている'), function () {
  run.prepare(this);
  // worker の実体は、運用者が起動するときに feature flag の値から取り出す
  this.worker = path.join(c.BIN, 'rapid-crosscheck-worker.sh');
  h.setFlags(this, `RAPID_CROSSCHECK_WORKER=${this.worker}`);
});

When(literal('slot が完了する'), T, async function () {
  if (!this.notice) {
    run.prepare(this, { flags: `BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=${this.rapidMode}` });
  }
  await run.run(this);
  run.settle(this);
});

Then(literal('slot runner は RAPID_CROSSCHECK_RUNNER へ完了通知(blue-completed / green-completed)を送り、速報クロスチェック worker の実体は RAPID_CROSSCHECK_WORKER で解決される'), T, function () {
  for (const role of ['blue', 'green']) {
    assert.equal(run.waitNotice(this, role).status, 0);
  }
  const flags = h.parseEnv(fs.readFileSync(path.join(this.configDir, 'feature-flag.env'), 'utf8'));
  const tool = c.writeTool(c.create(this.root), 'compare.sh', { exit: 0 });
  fs.appendFileSync(path.join(this.configDir, 'rapid-crosscheck.env'), `RAPID_COMPARE_COMMAND=${tool} {job_id}\n`);
  const worked = run.command(this, path.basename(flags.RAPID_CROSSCHECK_WORKER), ['--once']);
  assert.equal(flags.RAPID_CROSSCHECK_WORKER, this.worker);
  assert.equal(worked.status, 0, worked.stderr);
  assert.equal(liveRequest(this).status, 'SUCCEEDED');
});

Given(literal('blue が完了した'), T, async function () {
  await start(this, { blue: ['exit 3'], green: run.HOLD });
});

Given(literal('green が未完了'), T, async function () {
  await start(this, GREEN_HELD);
  live.waitStarted(this, 'green');
});

When(literal('blue runner が完了通知を送る'), T, function () {
  this.notified = run.waitNotice(this, 'blue');
});

Then(literal('速報クロスチェック runner に blue-completed(run_id, job_id, exit_code) が届き、rapid_run の blue 側完了結果(状態と終了コード)が登録され、成果物 URI は登録されない'), function () {
  assert.equal(this.notified.args, `blue-completed --run-id ${this.runId} --job-id JOB001 --exit-code 3`);
  assert.equal(rapidRun(this).blue_status, 'FAILED');
  // 終了コードは slot 実行の行に残る(rapid_runs は状態と日時だけを持つ)
  live.waitUntil(() => run.slotRow(this, 'blue').exit_code === 3, 'the exit code of blue');
  assertNoUri(this, 'rapid_runs');
});

Given(literal('完了通知の引数'), T, async function () {
  await start(this, {});
  this.args = run.waitNotice(this, 'blue').args.split(' ');
});

When(literal('引数の一覧を確認する'), T, forEither('引数の一覧を確認する', function () {
  this.options = this.args.filter((arg) => arg.startsWith('--'));
}));

Then(literal('run_id・job_id・exit_code だけで、成果物ディレクトリや artifact_uri を指定する引数は無い'), function () {
  assert.deepEqual(this.options, ['--run-id', '--job-id', '--exit-code']);
  assert.equal(this.args.length, 7);
  assert.ok(!this.args.some((arg) => arg.includes('/')), this.args.join(' '));
});

Then(literal('blue runner は green の状態を参照せず終了する'), function () {
  h.assertExit(this, 0);
  assert.equal(run.slotRow(this, 'green').status, 'RUNNING');
  assert.equal(rapidRun(this).green_status, null);
});

Given(literal('完了通知の送信が失敗した'), T, async function () {
  await start(this, { green: ['echo out; echo err >&2', ...run.HOLD] });
  live.waitStarted(this, 'green');
  run.waitNotice(this, 'blue');
  run.breakUpdate(this, 'green');
});

When(literal('slot runner が終了する'), T, function () {
  finish(this, 'green');
});

Then(literal('終了コードは実装スクリプトの exitcode のままで、Runner Result は変更されず、実行ログに警告が残る'), function () {
  assert.equal(this.notified.status, 6);
  assert.equal(run.slotRow(this, 'green').status, 'SUCCEEDED');
  assert.deepEqual(run.files(this, 'green'), { 'stdout.log': 'out\n', 'stderr.log': 'err\n', 'exitcode.txt': '0\n' });
  run.assertLogged(this, 'standard-runner.sh', `WARN completion notice failed run_id=${this.runId} role=green runner=${run.NOTICE} exit_code=6`);
});

Given(literal('運用者が同一引数で速報クロスチェック runner を再実行して完了通知を再送した'), T, async function () {
  await start(this, GREEN_HELD);
  const first = run.waitNotice(this, 'blue');
  this.before = rapidRun(this);
  this.again = run.command(this, 'rapid-crosscheck-runner.sh', first.args.split(' '), { RELAY_GATE_NOW: '2030-01-01T00:00:00Z' });
});

When(literal('完了結果を確認する'), function () {
  this.after = rapidRun(this);
});

Then(literal('完了結果は一度だけ登録される(冪等・先勝ち)'), function () {
  assert.equal(this.again.status, 0, this.again.stderr);
  assert.equal(this.before.blue_status, 'SUCCEEDED');
  assert.deepEqual(this.after, this.before);
});

Given(literal('blue と green がともに終了コード 0 で終わったが、完了通知の失敗で速報比較依頼が無い'), T, async function () {
  await start(this, GREEN_HELD);
  live.waitStarted(this, 'green');
  run.waitNotice(this, 'blue');
  run.breakUpdate(this, 'green');
  finish(this, 'green');
  assert.equal(liveRequest(this), null);
  // 完了通知の時間切れと送り直しを待つ時間が過ぎてから見回る
  this.scene = Object.assign(patrolRun.liveScene(this), {
    db: this.db, mode: 'background', now: new Date(Date.now() + 700 * 1000).toISOString().replace(/\.\d+Z$/, 'Z'),
  });
});

Then(literal('比較の抜けとして異常の一覧に残る'), function () {
  assertAlerts(this.scene, ['compare-missing']);
  assert.deepEqual(anomaly.list(this.scene).rows.map((row) => [row.kind, row.run_id]), [['compare-missing', this.runId]]);
});

Given(literal('abort-blue で中止した後に実装が走り切り exitcode.txt が公開された'), T, async function () {
  await start(this, BLUE_HELD);
  live.waitStarted(this, 'blue');
  run.waitNotice(this, 'green');
  run.abort(this, 'blue');
  live.letFinish(this, 'blue');
  live.waitUntil(() => fs.existsSync(path.join(h.runDir(this), 'blue/exitcode.txt')), 'blue/exitcode.txt');
});

When(literal('blue runner が終了する'), T, function () {
  run.settle(this);
});

Then(literal('blue runner は中止状態を判断せず通常どおり完了通知(blue-completed)を送る'), function () {
  assert.equal(run.waitNotice(this, 'blue').args, `blue-completed --run-id ${this.runId} --job-id JOB001 --exit-code 0`);
  assert.equal(rapidRun(this).blue_status, 'SUCCEEDED');
});

Given(literal('完了通知を受けた'), T, async function () {
  await start(this, { green: ['exit 4'] });
  run.settle(this);
});

When(literal('rapid_run を確認する'), function () {
  this.rapid = rapidRun(this);
});

Then(literal('blue / green の状態と終了コードが記録され、成果物 URI の列は無い'), function () {
  assert.deepEqual([this.rapid.blue_status, this.rapid.green_status], ['SUCCEEDED', 'FAILED']);
  // 終了コードは slot 実行の行に残る
  assert.deepEqual(['blue', 'green'].map((slot) => run.slotRow(this, slot).exit_code), [0, 4]);
  assertNoUri(this, 'rapid_runs');
});

// ---- 依頼の作成(SPEC-005-02、SPEC-005-04) ----

for (const mode of ['background', 'foreground']) {
  Given(literal(`RAPID_CROSSCHECK_MODE=${mode}`), function () {
    this.rapidMode = mode;
  });
}

for (const text of ['runner が完了通知を送信し、速報管理 DB に完了結果と比較依頼が書き込まれる', 'background と同じく runner が完了通知を送信し、速報管理 DB に完了結果と比較依頼が書き込まれる']) {
  Then(literal(text), function () {
    for (const role of ['blue', 'green']) {
      assert.equal(run.notice(this, role).status, 0);
      assert.equal(rapidRun(this)[`${role}_status`], 'SUCCEEDED');
    }
    assert.equal(liveRequest(this).status, 'REQUESTED');
  });
}

Given(literal('blue と green が両方成功で完了'), T, async function () {
  await start(this, GREEN_HELD);
  run.waitNotice(this, 'blue');
  assert.equal(requestCount(this), 0);
});

When(literal('後に完了した側の通知が届く'), T, function () {
  finish(this, 'green');
});

Given(literal('green が先に完了し blue が後に完了'), T, async function () {
  await start(this, BLUE_HELD);
  run.waitNotice(this, 'green');
  assert.equal(requestCount(this), 0);
});

When(literal('両通知が処理される'), T, function () {
  finish(this, 'blue');
});

for (const text of ['比較依頼が 1 件だけ作成される', '比較依頼は重複せず 1 件である']) {
  Then(literal(text), function () {
    assert.equal(requestCount(this), 1);
    assert.equal(liveRequest(this).status, 'REQUESTED');
  });
}

Given(literal('blue が非 0 で終了'), T, async function () {
  await start(this, { blue: ['exit 1'], green: run.HOLD });
});

When(literal('green が成功で完了する'), T, function () {
  finish(this, 'green');
});

Then(literal('比較依頼は作成されない'), function () {
  assert.equal(this.notified.status, 0);
  assert.equal(requestCount(this), 0);
});

Given(literal('両系成功で速報比較依頼が作成された'), T, async function () {
  await start(this, {});
  run.settle(this);
});

When(literal('依頼レコードとそれが同一トランザクションで参照する列を確認する'), function () {
  this.request = liveRequest(this);
});

Then(literal('run_id・job_id・parameters・blue の exit_code・green の exit_code が取れ、成果物 URI の列は無い'), function () {
  const { run_id: runId, job_id: jobId, parameters, blue_exit_code: blue, green_exit_code: green } = this.request;
  assert.deepEqual([runId, jobId, JSON.parse(parameters), blue, green], [this.runId, 'JOB001', ['20260830'], 0, 0]);
  assertNoUri(this, 'rapid_crosscheck_requests');
});

Given(literal('並行稼働実行が ABORTED'), function () {
  this.crosscheck = c.create(this.root);
  c.row(this.crosscheck, 'parallel_runs', c.RUN, { status: 'ABORTED' });
  c.row(this.crosscheck, 'rapid_runs', c.RUN, { blue_status: 'SUCCEEDED' });
});

Given(literal('並行稼働実行は COMPLETED だが対象 slot の slot 実行が ABORTED'), function () {
  this.crosscheck = c.create(this.root);
  c.row(this.crosscheck, 'parallel_runs', c.RUN, { status: 'COMPLETED' });
  c.row(this.crosscheck, 'slot_executions', c.RUN, { status: 'ABORTED' }, 'green');
  c.row(this.crosscheck, 'rapid_runs', c.RUN, { blue_status: 'SUCCEEDED' });
});

Given(literal('並行稼働実行が ABORTED で片系が成功済み'), function () {
  this.crosscheck = c.create(this.root);
  c.row(this.crosscheck, 'parallel_runs', c.RUN, { status: 'ABORTED' });
  c.row(this.crosscheck, 'rapid_runs', c.RUN, { blue_status: 'SUCCEEDED' });
});

for (const text of ['後から完了通知を受ける', 'もう片系の完了通知を受ける']) {
  When(literal(text), T, function () {
    return c.exec(this.crosscheck, 'rapid-crosscheck-runner.sh', ['green-completed', '--run-id', c.RUN, '--job-id', 'JOB001', '--exit-code', '0']);
  });
}

function assertOnlyTheFact(scene) {
  assert.equal(scene.result.status, 0, c.dump(scene));
  const rapid = c.read(scene, 'rapid_runs');
  assert.deepEqual([rapid.green_status, rapid.completion_status], ['SUCCEEDED', 'BOTH_SUCCEEDED']);
  assert.deepEqual(c.table(scene, 'rapid_crosscheck_requests'), []);
  assert.match(c.log(scene, 'rapid-crosscheck-runner.sh'), / WARN rapid request not created /);
}

Then(literal('速報比較依頼は作成されず、完了事実だけが記録される'), function () {
  assertOnlyTheFact(this.crosscheck);
});

Then(literal('両系成功でも速報比較依頼は作成されず、実行ログに警告が残る'), function () {
  assertOnlyTheFact(this.crosscheck);
});

Given(literal('foreground の blue が完了して並行稼働実行が COMPLETED になった後に background の green を abort-green で中止した'), T, async function () {
  await start(this, GREEN_HELD);
  live.waitStarted(this, 'green');
  run.waitNotice(this, 'blue');
  assert.equal(run.row(this, 'parallel_runs').status, 'COMPLETED');
  run.abort(this, 'green');
});

When(literal('green の実装が走り切って完了通知を送る'), T, function () {
  finish(this, 'green');
});

Then(literal('速報比較依頼は作成されず、実行ログに警告が残る'), function () {
  assert.equal(requestCount(this), 0);
  run.assertLogged(this, 'rapid-crosscheck-runner.sh', `WARN rapid request not created run_id=${this.runId} role=green reason=slot_execution_aborted`);
});

Given(literal('abort-blue で ABORTED にした slot の実装が走り切って exitcode.txt を公開した'), T, async function () {
  await start(this, BLUE_HELD);
  live.waitStarted(this, 'blue');
  run.waitNotice(this, 'green');
  run.abort(this, 'blue');
  finish(this, 'blue');
  assert.equal(run.files(this, 'blue')['exitcode.txt'], '0\n');
});

When(literal('管理 DB を確認する'), T, forEither('管理 DB を確認する', function () {
  this.tables = pg.query(this.db || c.database(this.crosscheck), "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public'");
}));

Then(literal('slot_executions.status は ABORTED のままである'), function () {
  assert.equal(run.slotRow(this, 'blue').status, 'ABORTED');
});

// ---- worker(SPEC-005-03、SPEC-005-06、SPEC-007、SPEC-011-02-2) ----

const OUT = { stdout: ' diff_count=2\n\t- JOB001,差分\n\n', stderr: 'warn: two rows differ\n' };

// 依頼を 1 件置く。command は設定の起動コマンド
function requested(world, { tool = {}, command, request = {}, env = {} } = {}) {
  const scene = c.create(world.root);
  world.crosscheck = scene;
  c.writeTool(scene, 'compare.sh', { ...OUT, ...tool });
  c.row(scene, 'rapid_crosscheck_requests', c.RUN, { parameters: '["p1","p2"]', ...request });
  Object.assign(scene.env, command ? { RAPID_COMPARE_COMMAND: command } : {}, env);
  return scene;
}

function work(scene, args = ['--once', '--worker-id', 'worker-01']) {
  return c.exec(scene, 'rapid-crosscheck-worker.sh', args);
}

const processed = (world) => c.read(world.crosscheck, 'rapid_crosscheck_requests');

Given(literal('REQUESTED の速報比較依頼がある'), function () {
  requested(this, { command: '/opt/compare/compare.sh {job_id} {blue_exit_code} {green_exit_code}' });
});

for (const text of ['worker が poll する', 'worker が依頼を処理する', 'worker が結果を保存する', 'worker が run_id=R1・job_id=J1・parameters=p1 p2 の依頼を処理する']) {
  When(literal(text), T, forEither(text, async function () {
    await work(this.crosscheck);
  }));
}

Then(literal('依頼を claim し、設定の起動コマンドのプレースホルダを依頼レコードの値で置換して比較ツールを起動し、stdout・stderr・exit_code を依頼レコードに保存する'), function () {
  const request = processed(this);
  assert.equal(request.worker_id, 'worker-01');
  assert.deepEqual(c.toolArgs(this.crosscheck, 'compare.sh'), ['JOB001', '0', '0']);
  assert.deepEqual([request.stdout, request.stderr, request.exit_code], [OUT.stdout, OUT.stderr, 0]);
});

Given(literal('起動コマンドが {job_id} と {run_id} と {params} を含む'), function () {
  requested(this, { command: '/opt/compare/compare.sh {job_id} {run_id} {params}' });
});

// 例示の R1・J1 は、run_id と job_id の形式に合う値に読み替える
Then(literal('比較ツールは J1・R1・p1 p2 に置換された引数で起動される'), function () {
  assert.deepEqual(c.toolArgs(this.crosscheck, 'compare.sh'), ['JOB001', c.RUN, 'p1', 'p2']);
});

Given(literal('比較ツールの起動に失敗した'), T, forEither('比較ツールの起動に失敗した', function () {
  requested(this, { command: '/opt/compare/missing.sh {job_id}' });
}));

Then(literal('依頼は FAILED で終端し、error_summary に起動失敗の理由が残る'), T, forEither('依頼は FAILED で終端し、error_summary に起動失敗の理由が残る', function () {
  const request = processed(this);
  assert.equal(request.status, 'FAILED');
  assert.ok(request.completed_at);
  assert.equal(request.error_summary, 'launch failed');
}));

Given(literal('比較ツールが終了コード 0 を返した'), function () {
  requested(this, { tool: { exit: 0 } });
});

Then(literal('依頼は SUCCEEDED になり、stdout・stderr はそのまま依頼レコードに保存され、別の比較結果レコードは作成されない'), function () {
  const request = processed(this);
  assert.deepEqual([request.status, request.stdout, request.stderr], ['SUCCEEDED', OUT.stdout, OUT.stderr]);
  assertNoResultTable(c.database(this.crosscheck));
});

function assertNoResultTable(db) {
  assert.deepEqual(pg.query(db, "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public' AND table_name LIKE '%result%'"), []);
}

Given(literal('比較ツールが非 0 の終了コードを返した'), function () {
  requested(this, { tool: { exit: 3 } });
});

Then(literal('依頼は FAILED になり、exit_code にその値が保存される'), function () {
  assert.deepEqual([processed(this).status, processed(this).exit_code], ['FAILED', 3]);
});

Given(literal('worker が依頼を処理した'), T, forEither('worker が依頼を処理した', async function () {
  requested(this);
  anomaly.write(path.join(this.crosscheck.artifactRoot, 'facade', c.RUN, 'blue/exitcode.txt'), '0\n');
  this.before = anomaly.snapshot({ artifactRoot: this.crosscheck.artifactRoot, sshBase: path.join(this.root, 'none') });
  await work(this.crosscheck);
  assert.equal(processed(this).status, 'SUCCEEDED');
}));

When(literal('runner 側の成果物ディレクトリを確認する'), function () {
  this.after = anomaly.snapshot({ artifactRoot: this.crosscheck.artifactRoot, sshBase: path.join(this.root, 'none') });
});

Then(literal('worker が書いたファイルは無い'), T, forEither('worker が書いたファイルは無い', function () {
  assert.equal(Object.keys(this.before).length, 1);
  assert.deepEqual(this.after, this.before);
}));

Given(literal('速報比較が比較 NG または FAILED'), T, function () {
  run.prepare(this, { blue: ['echo blue', 'echo note >&2'], green: ['exit 1'] });
  this.baseline = job.run(this);
  job.assertRelayed(this, 'blue');
  assert.equal(job.files(this, 'green')['exitcode.txt'], '1\n');
  assert.equal(rapidRun(this).completion_status, 'ANY_FAILED');

  live.writeImpl(this, 'green', ['exit 0']);
  job.run(this);
  this.published = run.files(this, 'blue');
  const request = job.compare(this, { exit: 1, stdout: 'compare: 3 rows differ' });
  assert.deepEqual([request.status, request.exit_code], ['FAILED', 1]);
  assert.equal(run.row(this, 'parallel_runs').status, 'COMPLETED');
});

When(literal('foreground ジョブの結果を確認する'), function () {
  this.after = run.files(this, 'blue');
});

Then(literal('ジョブスケジューラへの応答は速報の結果に影響されない'), function () {
  h.assertExit(this, 0);
  assert.equal(this.result.stdout, 'blue\n');
  job.assertRelayed(this, 'blue');
  assert.deepEqual(this.result, this.baseline);
  assert.deepEqual(this.after, this.published);
});

Given(literal('速報クロスチェック設定に管理 DB 接続参照名・lease 期間・poll 間隔が定義されている'), function () {
  this.rapidSettings = { RAPID_LEASE_SEC: '120', RAPID_POLL_INTERVAL_SEC: '1' };
});

When(literal('RAPID_CROSSCHECK_MODE=background で slot runner が完了通知を送り worker が依頼を claim する'), T, async function () {
  // 完了通知
  run.prepare(this);
  await run.run(this);
  run.settle(this);
  // 依頼が無いところから worker を始め、待っている間に依頼を足す
  this.crosscheck = c.create(path.join(this.root, 'worker'));
  Object.assign(this.crosscheck.env, this.rapidSettings);
  c.writeTool(this.crosscheck, 'compare.sh', { exit: 0 });
  const worker = c.start(this.crosscheck, 'rapid-crosscheck-worker.sh', ['--worker-id', 'worker-01']);
  await new Promise((resolve) => { setTimeout(resolve, 1500); });
  this.pollsBefore = pg.connections(this.crosscheck.db).length;
  const insert = (table, columns, values) => pg.query(this.crosscheck.db, `INSERT INTO ${table} (${columns}) VALUES (${values})`);
  insert('parallel_runs', 'run_id, job_id, parameters, execution_spec_uri, status, requested_at', `'${c.RUN}', 'JOB001', '[]', '', 'COMPLETED', now()`);
  insert('rapid_runs', 'run_id, completion_status', `'${c.RUN}', 'REQUEST_CREATED'`);
  insert('rapid_crosscheck_requests', 'run_id, job_id, parameters, blue_exit_code, green_exit_code, status, requested_at', `'${c.RUN}', 'JOB001', '[]', 0, 0, 'REQUESTED', '2026-08-30T11:00:00'`);
  const deadline = Date.now() + 15000;
  while (processed(this).status !== 'SUCCEEDED') {
    assert.ok(Date.now() < deadline, c.dump(this.crosscheck));
    await new Promise((resolve) => { setTimeout(resolve, 200); });
  }
  worker.child.kill('SIGTERM');
  await worker.done;
});

Then(literal('設定された参照名で管理 DB に接続し、設定された lease 期間と poll 間隔で claim と poll が行われる'), function () {
  assert.equal(rapidRun(this).completion_status, 'REQUEST_CREATED');
  // 1.5 秒の間に、1 秒ごとの poll が 2 回以上ある(参照名は、設定に書いたものだけが管理 DB に結び付いている)
  assert.ok(this.pollsBefore >= 2, String(this.pollsBefore));
  const [seconds] = pg.query(this.crosscheck.db, 'SELECT round(extract(epoch FROM lease_until - started_at)) FROM rapid_crosscheck_requests');
  assert.ok(Math.abs(Number(seconds) - 120) <= 2, seconds);
});

Given(literal('速報クロスチェック設定に速報の比較ツール起動コマンドが 1 行で定義されている'), function () {
  requested(this, { command: '/opt/compare/compare.sh --job {job_id} --date=2026-08-30 {params}' });
});

Then(literal('その 1 行を依頼レコードの値で置換して比較ツールを起動する'), function () {
  assert.deepEqual(c.toolArgs(this.crosscheck, 'compare.sh'), ['--job', 'JOB001', '--date=2026-08-30', 'p1', 'p2']);
});

When(literal('速報クロスチェック設定が存在しない'), T, function () {
  assert.ok(!fs.existsSync(path.join(this.configDir, 'rapid-crosscheck.env')));
  live.setStandardFlags(h, this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off');
  live.writeImpl(this, 'blue', ['exit 0']);
  live.writeImpl(this, 'green', ['exit 0']);
  h.runRelayGate(this, ['JOB001', '20260830']);
});

Then(literal('slot 実行は設定なしで実行できる'), function () {
  h.assertExit(this, 0);
  assert.ok(!h.psqlCalled(this));
});

Given(literal('CLAIMED の依頼の lease_until が経過し未開始'), function () {
  Object.assign(requested(this, { request: { status: 'CLAIMED', worker_id: 'worker-00', lease_until: '2026-08-30T11:50:00' } }), { now: '2026-08-30T11:51:00Z' });
});

When(literal('別の worker が poll する'), T, async function () {
  await work(this.crosscheck, ['--once', '--worker-id', 'worker-02']);
});

Then(literal('依頼は REQUESTED に戻り再取得できる'), function () {
  assert.deepEqual([processed(this).status, processed(this).worker_id], ['SUCCEEDED', 'worker-02']);
  assert.equal(c.toolCalls(this.crosscheck), 1);
});

Given(literal('RUNNING の依頼'), T, async function () {
  const scene = requested(this, { tool: { before: ['while [ ! -e "$0.go" ]; do sleep 0.05; done'] } });
  this.worker = c.start(scene, 'rapid-crosscheck-worker.sh', ['--once', '--worker-id', 'worker-01']);
  const deadline = Date.now() + 15000;
  while (processed(this).status !== 'RUNNING') {
    assert.ok(Date.now() < deadline, JSON.stringify(processed(this)));
    await new Promise((resolve) => { setTimeout(resolve, 100); });
  }
});

When(literal('worker が exitcode=0 で完了する'), T, async function () {
  fs.writeFileSync(path.join(this.crosscheck.root, 'opt/compare/compare.sh.go'), '');
  await this.worker.done;
});

Then(literal('SUCCEEDED になる'), function () {
  assert.equal(processed(this).status, 'SUCCEEDED', c.dump(this.crosscheck));
});

Given(literal('worker が依頼を claim した'), T, async function () {
  await work(requested(this, { request: {} }));
});

Given(literal('比較ツールが差分の詳細を標準出力に出した'), T, async function () {
  await work(requested(this, { tool: { exit: 3 } }));
});

When(literal('依頼レコードを確認する'), function () {
  this.request = processed(this);
});

Then(literal('worker_id と lease_until が設定されている'), function () {
  assert.equal(this.request.worker_id, 'worker-01');
  assert.ok(this.request.lease_until > this.request.started_at);
});

Then(literal('その標準出力が加工されずに stdout 列に保存されている'), function () {
  assert.equal(this.request.stdout, OUT.stdout);
});

Given(literal('速報比較が完了した'), T, async function () {
  await work(requested(this, { tool: { exit: 3 } }));
});

Then(literal('comparison_result のテーブルは存在せず、依頼レコードの stdout・stderr・exit_code に結果がある'), function () {
  assert.ok(this.tables.includes('rapid_crosscheck_requests'));
  assertNoResultTable(c.database(this.crosscheck));
  const request = processed(this);
  assert.deepEqual([request.stdout, request.stderr, request.exit_code], [OUT.stdout, OUT.stderr, 3]);
});

// ---- 見回り(SPEC-008-02-1、SPEC-008-03、SPEC-008-05-1、SPEC-008-06) ----

Given(literal('ジョブマップの hang_detect_limit_minutes を変更した'), T, async function () {
  live.setStandardFlags(h, this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off');
  live.writeImpl(this, 'blue', ['exit 0']);
  live.writeImpl(this, 'green', [live.WAIT_FOR_GO]);
  const file = path.join(this.configDir, 'green-job-map.csv');
  const lines = fs.readFileSync(file, 'utf8').split('\n');
  const column = lines[0].split(',').indexOf('hang_detect_limit_minutes');
  fs.writeFileSync(file, lines.map((line, i) => (i > 0 && line ? line.split(',').map((cell, j) => (j === column ? '90' : cell)).join(',') : line)).join('\n'));
});

When(literal('次回以降の run を実行する'), T, async function () {
  await run.run(this);
  live.waitStarted(this, 'green');
});

Then(literal('新しい上限が execution-spec.json に反映され判定に使われる'), T, function () {
  const spec = JSON.parse(fs.readFileSync(path.join(h.runDir(this), 'execution-spec.json'), 'utf8'));
  assert.equal(spec.slots.green.hang_detect_limit_minutes, 90);
  this.scene = patrolRun.liveScene(this);
  for (const [minutes, kinds] of [[85, []], [95, ['hang-suspected']]]) {
    this.scene.now = new Date(Date.now() + minutes * 60000).toISOString().replace(/\.\d+Z$/, 'Z');
    p.patrol(this.scene);
    assertAlerts(this.scene, kinds);
  }
});

function patrolScene(world) {
  world.scene = Object.assign(p.create(world.root), { mode: 'background' });
  return world.scene;
}

const statusOf = (world, role) => p.monitorRecord(world.scene, RUN, role).monitor_status;

Given(literal('速報比較依頼が FAILED'), T, function () {
  p.putRequest(patrolScene(this), RUN, 'FAILED', { exitCode: 3 });
});

Then(literal('速報クロスチェック異常として通知される'), function () {
  assertAlerts(this.scene, ['rapid-crosscheck-error']);
});

Given(literal('ハング疑いを通知した実行がその後正常終了した'), T, function () {
  files(patrolScene(this), RUN, 'green', {});
  p.patrol(this.scene);
  assertAlerts(this.scene, ['hang-suspected']);
  exitCode(this.scene, RUN, 'green', '0');
  this.scene.now = '2026-08-30T12:55:00Z';
  p.patrol(this.scene);
});

When(literal('監視記録を確認する'), function () {
  this.record = p.monitorRecord(this.scene, RUN, 'green');
});

Then(literal('警告時の経過時間が記録されている'), function () {
  assert.deepEqual([this.record.monitor_status, this.record.elapsed_minutes_at_alert, this.record.elapsed_minutes], ['COMPLETED', '74', '84']);
});

Given(literal('ハング疑いを通知した速報比較依頼がその後 FAILED または比較 NG になった'), T, function () {
  p.putRequest(patrolScene(this), RUN, 'RUNNING');
  p.patrol(this.scene);
  assertAlerts(this.scene, ['hang-suspected']);
  p.putRequest(this.scene, RUN, 'FAILED', { exitCode: 3 });
});

Then(literal('監視状態は比較異常通知済みへ遷移し、その依頼の warning の行が標準エラーに出て、検証側の異常だけなら検知ジョブは警告終了(終了コード 3)で終わる'), function () {
  assert.equal(statusOf(this, 'rapid-crosscheck'), 'COMPARE_ERROR_NOTIFIED');
  assertAlerts(this.scene, ['rapid-crosscheck-error']);
  assert.match(this.scene.patrol.alerts[0], /^alert: level=warning /);
  assert.equal(this.scene.patrol.status, 3);
});

Given(literal('ハング疑いを通知した background slot がその後 ABORTED になった'), T, function () {
  files(patrolScene(this), RUN, 'green', {});
  p.patrol(this.scene);
  files(this.scene, RUN, 'green', { 'aborted.txt': '2026-08-30T12:46:00Z\n' });
});

Then(literal('監視記録は中止済みとして正常終了で終端し、以後再判定されない'), function () {
  const before = p.monitorRecord(this.scene, RUN, 'green');
  assert.equal(before.monitor_status, 'COMPLETED');
  this.scene.now = '2026-08-30T13:45:00Z';
  p.patrol(this.scene);
  assertAlerts(this.scene, []);
  assert.deepEqual(p.monitorRecord(this.scene, RUN, 'green'), before);
});

const tsv = (name) => fs.readFileSync(path.join(RDRA, name), 'utf8').split('\n').map((line) => line.split('\t'));

Given(literal('バリエーション「監視状態」と状態モデル「監視状態」'), function () {
  this.variation = tsv('バリエーション.tsv').find((cells) => cells.includes('監視状態'));
  this.states = tsv('状態.tsv').filter((cells) => cells.includes('監視状態'));
});

When(literal('値集合を比較する'), function () {
  this.values = this.variation[this.variation.indexOf('監視状態') + 1].split('、').map((value) => value.trim());
  const column = this.states[0].indexOf('監視状態');
  this.names = [...new Set(this.states.flatMap((cells) => [cells[column + 1], cells[column + 3]]).filter((name) => name))];
});

Then(literal('同じ 6 値である'), function () {
  assert.equal(this.values.length, 6, this.values.join(' '));
  assert.deepEqual([...this.names].sort(), [...this.values].sort());
});

Given(literal('ハング検知定期ジョブ設定'), function () {
  this.hangConfig = YAML.parse(fs.readFileSync(CONTRACT, 'utf8')).config_files.find((file) => file.file === 'hang-detector.env');
  this.contractKeys = this.hangConfig.keys;
});

When(literal('設定項目を確認する'), function () {
  this.names = this.contractKeys.map((key) => key.name);
});

Then(literal('管理 DB 接続参照名と任意の通知コマンドの項目があり、通知の宛先・件名の項目は無い'), function () {
  assert.ok(this.names.includes('HANG_DB_CONN_REF') && this.names.includes('NOTIFY_COMMAND'), this.names.join(' '));
  assert.ok(!this.names.some((name) => /MAIL|SMTP|SUBJECT|RECIPIENT|ADDRESS|_TO$/.test(name)), this.names.join(' '));
});
