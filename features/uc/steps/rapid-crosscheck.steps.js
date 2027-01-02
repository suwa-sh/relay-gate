// UC BDD(②)step definition。速報クロスチェックの 5 つの UC。
//   - 完了通知を送る UC と、中止のあとに実装が走り切る Scenario は、本物の relay-gate.sh・標準の slot runner・rapid-crosscheck-runner.sh を
//     つないで動かす(support/crosscheck-run.js)。run_id は実行のたびに決まるので、仕様の例示の run_id は、その実行の run_id に読み替える
//   - ほかの Scenario は、書かれた管理 DB の行を置いてコマンドを動かす(rapid-crosscheck/features/steps/support/crosscheck-steps.js。tier BDD と共有)
// World と Before / After は configure-feature-flags.steps.js、後始末(h.cleanup と一時 PostgreSQL の停止)は
// select-slot-mode-and-launch-runners.steps.js、stepText は patrol.steps.js のものを使う。
'use strict';
const cucumber = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const order = require('./support/background-order-run');
const YAML = require('yaml');
const h = require('./support/facade-harness');
const live = require('./support/live-run');
const run = require('./support/crosscheck-run');
const patrolRun = require('./support/patrol-run');
const pg = require('../../../facade/features/steps/support/temp-postgres');
const p = require('../../../ops/features/steps/support/patrol-scene');
const c = require('../../../rapid-crosscheck/features/steps/support/crosscheck-scene');
const steps = require('../../../rapid-crosscheck/features/steps/support/crosscheck-steps');

const { Given, When, Then, After } = cucumber;
const { literal } = h;
const RUN = c.RUN;
const LOCAL = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d$/;

function sceneOf(world) {
  world.crosscheck = world.crosscheck || c.create(world.root);
  return world.crosscheck;
}

After(function () {
  if (this.crosscheck) {
    c.cleanup(this.crosscheck);
  }
});

// ---- 管理 DB の行から始める Scenario ----

// このファイルの下で受け持つ文
const OWN = [
  'RAPID_CROSSCHECK_MODE=background で run_id=', 'その後、運用者が background の green に', '中止後も green の実装が走り切って exitcode.txt=`0` を公開し、',
  '中止後も blue の実装が走り切って', '実行ログ rapid-crosscheck-runner.sh.log に `WARN rapid request not created run_id=20260830T113000-JOB001-3f9a1c2e role=green',
  'slot_executions(run_id, blue).status は', 'blue/exitcode.txt の中身は', '契約 config_files[', '速報クロスチェック設定(rapid-crosscheck.env)の所有者',
  '管理 DB 接続参照名・lease 期間', 'worker はこれらの値を読むだけで',
];
// relay-foreground-slot-result.steps.js が受け持つ(world.result を見る)
const SHARED = ['終了コードは 0 である', '終了コードは 3 である'];
const LIVE = [
  '終了コードは 0 で stdout に `completion_status=BOTH_SUCCEEDED`、`request_status=-`、`requested_at=-` が出て、rapid_crosscheck_requests に同 run_id の行は無い',
  'rapid_runs.green_status は `SUCCEEDED`、completion_status は `BOTH_SUCCEEDED` のまま(REQUEST_CREATED にならない)で、green の Runner Result(exitcode.txt=`0`)と green runner の終了コードは変わらない',
];
const feature = (name) => path.join(__dirname, '..', `${name}.feature`);
steps.register(cucumber, [
  'create-rapid-crosscheck-request-on-both-succeeded', 'claim-rapid-crosscheck-request', 'run-per-job-comparison-and-register-result', 'view-rapid-crosscheck-result',
].map(feature), { sceneOf, except: (text) => order.owns(text) || LIVE.includes(text) || SHARED.includes(text) || OWN.some((start) => text.startsWith(start)) });

// ---- 設定の所有者 ----

const CONTRACT = path.join(__dirname, '../../../docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml');

Given(literal('契約 config_files[rapid-crosscheck.env] の owner が `基盤適用設計者(設定所有区分: 速報クロスチェック設定。RDRA 情報「速報クロスチェック設定」)` で、バリエーション「設定所有区分」の値に `速報クロスチェック設定` がある'), function () {
  this.rapidConfig = YAML.parse(fs.readFileSync(CONTRACT, 'utf8')).config_files.find((file) => file.file === 'rapid-crosscheck.env');
  // 契約の owner には、この後に補足が続く
  assert.ok(this.rapidConfig.owner.startsWith('基盤適用設計者(設定所有区分: 速報クロスチェック設定。RDRA 情報「速報クロスチェック設定」'), this.rapidConfig.owner);
  const variations = fs.readFileSync(path.join(__dirname, '../../../docs/rdra/latest/バリエーション.tsv'), 'utf8').split('\n');
  assert.ok(variations.some((line) => line.includes('設定所有区分') && line.includes('速報クロスチェック設定')));
});

When(literal('速報クロスチェック設定(rapid-crosscheck.env)の所有者を確認する'), async function () {
  // ほかの設定ファイルに同じキーを書いても、worker は読まない(1 件目の期限は rapid-crosscheck.env の 300 秒で決まる)
  const scene = sceneOf(this);
  Object.assign(scene, { now: '2026-08-30T11:45:40Z' });
  scene.env.RAPID_LEASE_SEC = '300';
  c.row(scene, 'rapid_crosscheck_requests', RUN);
  fs.writeFileSync(path.join(scene.configDir, 'hang-detector.env'), 'RAPID_LEASE_SEC=7\nRAPID_POLL_INTERVAL_SEC=7\n');
  scene.mode = 'background\nRAPID_LEASE_SEC=7';
  await steps.command(scene, 'rapid-crosscheck-worker.sh --once --worker-id worker-01');
});

Then(literal('管理 DB 接続参照名・lease 期間・worker の poll 間隔の正本は速報クロスチェック設定であり、所有者は基盤適用設計者である'), function () {
  const names = this.rapidConfig.keys.map((key) => key.name);
  for (const name of ['RAPID_DB_CONN_REF', 'RAPID_LEASE_SEC', 'RAPID_POLL_INTERVAL_SEC']) {
    assert.ok(names.includes(name), names.join(' '));
  }
  assert.match(this.rapidConfig.owner, /^基盤適用設計者/);
});

Then(literal('worker はこれらの値を読むだけで、他の設定ファイル(feature-flag.env / hang-detector.env)から lease 期間・poll 間隔を読まない'), function () {
  steps.assertColumn(this.crosscheck, steps.request(this.crosscheck), 'lease_until', '2026-08-30T11:50:40');
});

// ---- 中止のあとに実装が走り切る(両系成功時に速報比較依頼を作成する) ----

Given(literal(`RAPID_CROSSCHECK_MODE=background で run_id=${RUN}, job_id=JOB001 の foreground の blue が exitcode.txt=\`0\` で完了して facade が結果を中継し、parallel_runs の status が COMPLETED、slot_executions(run_id, blue).status=SUCCEEDED、rapid_runs が blue_status=SUCCEEDED, green_status=NULL, completion_status=ONE_COMPLETED である`), { timeout: 60000 }, async function () {
  run.prepare(this, { green: run.HOLD });
  await run.run(this);
  live.waitStarted(this, 'green');
  assert.equal(run.waitNotice(this, 'blue').status, 0);
  assert.equal(run.row(this, 'parallel_runs').status, 'COMPLETED');
  assert.equal(run.slotRow(this, 'blue').status, 'SUCCEEDED');
  const rapid = run.row(this, 'rapid_runs');
  assert.deepEqual([rapid.blue_status, rapid.green_status, rapid.completion_status], ['SUCCEEDED', null, 'ONE_COMPLETED']);
});

Given(literal(`その後、運用者が background の green に \`abort-green.sh --run-id ${RUN}\` を実行して yes と答え、facade/${RUN}/green/aborted.txt が公開され、slot_executions(run_id, green).status=ABORTED になった(parallel_runs は COMPLETED のまま)`), function () {
  run.abort(this, 'green');
});

When(literal(`中止後も green の実装が走り切って exitcode.txt=\`0\` を公開し、green runner が \`rapid-crosscheck-runner.sh green-completed --run-id ${RUN} --job-id JOB001 --exit-code 0\` を起動する`), { timeout: 60000 }, function () {
  live.letFinish(this, 'green');
  this.notified = run.waitNotice(this, 'green');
  run.settle(this);
  assert.equal(this.notified.args, `green-completed --run-id ${this.runId} --job-id JOB001 --exit-code 0`);
});

Then(literal(LIVE[0]), function () {
  assert.equal(this.notified.status, 0);
  steps.assertHas({ results: [], logDir: this.logDir, configDir: this.configDir, root: this.root }, this.notified.stdout.split('\n'),
    ['completion_status=BOTH_SUCCEEDED', 'request_status=-', 'requested_at=-']);
  assert.equal(run.row(this, 'rapid_crosscheck_requests'), null);
});

Then(literal(`実行ログ rapid-crosscheck-runner.sh.log に \`WARN rapid request not created run_id=${RUN} role=green reason=slot_execution_aborted\` が残る`), function () {
  run.assertLogged(this, 'rapid-crosscheck-runner.sh', `WARN rapid request not created run_id=${this.runId} role=green reason=slot_execution_aborted`);
});

Then(literal(LIVE[1]), function () {
  const rapid = run.row(this, 'rapid_runs');
  assert.deepEqual([rapid.green_status, rapid.completion_status], ['SUCCEEDED', 'BOTH_SUCCEEDED']);
  assert.equal(run.files(this, 'green')['exitcode.txt'], '0\n');
  assert.ok(run.log(this, 'standard-runner.sh').includes(` INFO notify finished run_id=${this.runId} role=green exit_code=0`));
});

Given(literal(`RAPID_CROSSCHECK_MODE=background で run_id=${RUN}, job_id=JOB001 の background の blue に運用者が \`abort-blue.sh --run-id ${RUN}\` を実行して yes と答え、facade/${RUN}/blue/aborted.txt が公開され、slot_executions(run_id, blue).status=ABORTED になった`), { timeout: 60000 }, async function () {
  run.prepare(this, { flags: 'BLUE_MODE=background GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=background', blue: run.HOLD });
  await run.run(this);
  live.waitStarted(this, 'blue');
  run.waitNotice(this, 'green');
  run.abort(this, 'blue');
});

When(literal("中止後も blue の実装が走り切って exitcode.txt=`0` を公開し、blue runner の終端 UPDATE(`WHERE status='RUNNING'`)が 0 件で終わった後に管理 DB を確認する"), { timeout: 60000 }, function () {
  live.letFinish(this, 'blue');
  run.waitNotice(this, 'blue');
  run.settle(this);
});

Then(literal('slot_executions(run_id, blue).status は `ABORTED` のままである(ファイル正本の導出値 SUCCEEDED へ再同期しない。条件「slot 実行の状態導出規則」)'), function () {
  assert.equal(run.slotRow(this, 'blue').status, 'ABORTED');
});

Then(literal('blue/exitcode.txt の中身は `0` のままである'), function () {
  assert.equal(run.files(this, 'blue')['exitcode.txt'], '0\n');
});

// ---- 速報クロスチェック runner へ完了通知を送信する ----
// 設定の Given は値を控えるだけにし、実装の中身が決まる When で起動する。
// rapid_runs の行は、検証の受け持ちが登録する(実行の前に行だけを置くことはない)

const NOTICE_ARGS = (role, code = 0) => `${role}-completed --run-id ${RUN} --job-id JOB001 --exit-code ${code}`;

function plan(world, options) {
  world.crosscheckPlan = { ...world.crosscheckPlan, ...options };
}

async function launch(world, options = {}) {
  run.prepare(world, { ...world.crosscheckPlan, ...options });
  if (world.crosscheckPlan && world.crosscheckPlan.connRef) {
    // 参照名の結び付けを、仕様の例示の名前に変える(psql と runner が同じ設定を読む)
    fs.writeFileSync(path.join(world.configDir, 'rapid-crosscheck.env'), `RAPID_DB_CONN_REF=${world.crosscheckPlan.connRef}\n`);
    pg.writeServiceFile(world.pgServiceFile, world.crosscheckPlan.connRef, world.db);
  }
  await run.run(world);
}

const rapidRun = (world) => run.row(world, 'rapid_runs');

function assertNotice(world, role, code = 0) {
  const sent = run.waitNotice(world, role);
  assert.equal(sent.args, NOTICE_ARGS(role, code).replace(RUN, world.runId));
  assert.equal(run.notice(world, role, 1), null, 'the notice is sent only once');
  return sent;
}

for (const [text, mode] of [
  ['feature flag 設定に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh が定義されている', 'background'],
  ['feature flag 設定に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=foreground RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh が定義されている', 'foreground'],
  ['feature flag 設定に RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh が定義されている', 'background'],
]) {
  Given(literal(text), function () {
    plan(this, { flags: `BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=${mode}` });
  });
}

for (const text of [`rapid_runs に run_id=${RUN}, blue_status=NULL, green_status=NULL の行がある`, `rapid_runs に run_id=${RUN}, blue_status=NULL の行がある`,
  `rapid_runs に run_id=${RUN}, green_status=NULL の行がある`]) {
  Given(literal(text), function () {
    this.expectsRow = true;
  });
}

Given(literal(`facade/${RUN}/blue/exitcode.txt の中身が \`0\` である`), function () {
  plan(this, { blue: ['exit 0'], green: run.HOLD });
});

When(literal('blue runner が実装実行を終えて Runner Result を公開する'), { timeout: 60000 }, async function () {
  await launch(this);
});

Then(literal(`検証の受け持ちは \`${run.NOTICE} ${NOTICE_ARGS('blue')}\` を起動する(送信先は環境変数 RAPID_CROSSCHECK_RUNNER の値。成果物のファイルパスは引数に含まれない)`), function () {
  assertNotice(this, 'blue');
  run.assertLogged(this, 'facade.sh', `INFO notify started role=blue run_id=${this.runId} runner=${run.NOTICE}`);
});

Then(literal('rapid_runs の blue_status は `SUCCEEDED`、blue_completed_at はローカル ISO 8601(タイムゾーン指示子なし)の値である'), function () {
  assert.equal(rapidRun(this).blue_status, 'SUCCEEDED');
  assert.match(rapidRun(this).blue_completed_at, LOCAL);
});

Then(literal('green_status は NULL のままである'), function () {
  assert.equal(rapidRun(this).green_status, null);
});

Given(literal('速報クロスチェック設定 $RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env に `RAPID_DB_CONN_REF=relaygate-db` の行があり、認証情報の値は含まれない'), function () {
  plan(this, { connRef: 'relaygate-db', green: run.HOLD });
});

When(literal('blue(foreground)が exit_code=0 で実装実行を終え、検証の受け持ちが完了通知を送る'), { timeout: 60000 }, async function () {
  await launch(this);
  assertNotice(this, 'blue');
});

Then(literal('速報クロスチェック runner は参照名 `relaygate-db` から解決した接続情報で管理 DB に接続し、rapid_runs.blue_status は `SUCCEEDED` になる'), function () {
  assert.equal(rapidRun(this).blue_status, 'SUCCEEDED');
});

Then(literal('速報クロスチェック runner の終了コードは 0 で、rapid-crosscheck.env 以外から接続先を解決しない'), function () {
  assert.equal(run.notice(this, 'blue').status, 0);
  // 参照名は rapid-crosscheck.env にしか書かれていない。psql へ渡した接続先は、その参照名だけ
  const refs = new Set([...fs.readFileSync(this.psqlLog, 'utf8').matchAll(/ (service=\S+)$/gm)].map((m) => m[1]));
  assert.deepEqual([...refs], ["service='relaygate-db'"]);
});

When(literal('green runner が exit_code=0 で実装実行を終えて Runner Result を公開する'), { timeout: 60000 }, async function () {
  await launch(this);
  run.settle(this);
});

Then(literal(`green runner は \`${run.NOTICE} ${NOTICE_ARGS('green')}\` を起動する`), function () {
  assertNotice(this, 'green');
  run.assertLogged(this, 'standard-runner.sh', `INFO notify started role=green run_id=${this.runId} runner=${run.NOTICE}`);
});

Then(literal('rapid_runs の green_status は `SUCCEEDED` になる(background のときと同じ)'), function () {
  assert.equal(rapidRun(this).green_status, 'SUCCEEDED');
});

Given(literal(`RAPID_CROSSCHECK_MODE=background で run_id=${RUN} の green slot が RUNNING である`), function () {
  plan(this, { blue: ['exit 3'], green: run.HOLD });
});

When(literal('blue(foreground)が exit_code=3 で終わり、検証の受け持ちが完了通知を送る'), { timeout: 60000 }, async function () {
  await launch(this);
  assertNotice(this, 'blue', 3);
});

Then(literal('rapid-crosscheck-runner.sh は終了コード 0 で終了し rapid_runs.blue_status は `FAILED` になる'), function () {
  assert.equal(run.notice(this, 'blue').status, 0);
  assert.equal(rapidRun(this).blue_status, 'FAILED');
});

Then(literal('検証の受け持ちは green の状態を参照せず、blue runner の終了コードは exitcode.txt の `3` のままである'), function () {
  assert.equal(run.slotRow(this, 'green').status, 'RUNNING');
  assert.equal(this.result.status, 3);
  assert.equal(run.files(this, 'blue')['exitcode.txt'], '3\n');
});

Given(literal(`RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=${run.NOTICE} で run_id=${RUN} の green slot(background)に対して運用者が abort-green を実行し、facade/${RUN}/green/aborted.txt が公開されている`), { timeout: 60000 }, async function () {
  await launch(this, { green: run.HOLD });
  live.waitStarted(this, 'green');
  run.waitNotice(this, 'blue');
  run.abort(this, 'green');
});

Given(literal(`中止後も green の実装スクリプトが走り切り、facade/${RUN}/green/exitcode.txt が \`0\` で公開された`), function () {
  live.letFinish(this, 'green');
  live.waitUntil(() => fs.existsSync(path.join(h.runDir(this), 'green/exitcode.txt')), 'green/exitcode.txt');
});

When(literal('green runner が Runner Result の公開に続けて完了通知を送る'), { timeout: 60000 }, function () {
  run.settle(this);
});

Then(literal(`green runner は aborted.txt の有無を判断せず \`${run.NOTICE} ${NOTICE_ARGS('green')}\` を通常どおり起動する`), function () {
  assertNotice(this, 'green');
});

Then(literal('rapid_runs.green_status は `SUCCEEDED` になり、比較依頼の要否は green runner ではなく速報クロスチェック runner(dispatcher)が判断する(条件「中止済み run の比較依頼作成除外」。UC「両系成功時に速報比較依頼を作成する」)'), function () {
  assert.equal(rapidRun(this).green_status, 'SUCCEEDED');
  assert.equal(run.row(this, 'rapid_crosscheck_requests'), null);
  assert.match(run.notice(this, 'green').stderr, /^warn: rapid request not created /);
});

Given(literal('feature flag 設定に BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off が定義されている'), function () {
  plan(this, { flags: 'BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off' });
});

When(literal('green runner が exit_code=0 で実装実行を終える'), { timeout: 60000 }, async function () {
  await launch(this);
  run.settle(this);
});

Then(literal('速報クロスチェック runner(RAPID_CROSSCHECK_RUNNER)は起動されない'), function () {
  assert.deepEqual(fs.readdirSync(path.dirname(this.notice)).filter((name) => name.includes('.call.')), []);
});

Then(literal('管理 DB への接続は行われず、green runner は終了コード 0 で終了する'), function () {
  assert.ok(!h.psqlCalled(this));
  h.assertExit(this, 0);
});

// green の通知が管理 DB の失敗で終わるところまで動かす。green は、登録を失敗させる用意ができるまで待たせる
async function failGreenNotice(world) {
  await launch(world, { green: ['echo out; echo err >&2', ...run.HOLD] });
  live.waitStarted(world, 'green');
  run.waitNotice(world, 'blue');
  run.breakUpdate(world, 'green');
}

Given(literal(`RAPID_CROSSCHECK_MODE=background RAPID_CROSSCHECK_RUNNER=${run.NOTICE} で rapid_runs の UPDATE が SQL エラーになる(例: green_status 列に対する権限が無い)`), { timeout: 60000 }, function () {
  return failGreenNotice(this);
});

Given(literal(`facade/${RUN}/green/exitcode.txt の中身が \`0\` である`), function () {
  live.letFinish(this, 'green');
  live.waitUntil(() => fs.existsSync(path.join(h.runDir(this), 'green/exitcode.txt')), 'green/exitcode.txt');
  this.published = run.files(this, 'green');
});

When(literal('green runner が完了通知を送る'), { timeout: 60000 }, function () {
  assertNotice(this, 'green');
  run.settle(this);
});

Then(literal(`速報クロスチェック runner は stderr に \`error: management db update failed run_id=${RUN} role=green\` を出し終了コード 6 で終了する`), function () {
  const sent = run.notice(this, 'green');
  assert.equal(sent.stderr, `error: management db update failed run_id=${this.runId} role=green\n`);
  assert.equal(sent.status, 6);
});

Then(literal(`green runner の実行ログに \`WARN completion notice failed run_id=${RUN} role=green runner=${run.NOTICE} exit_code=6\` が残る`), function () {
  run.assertLogged(this, 'standard-runner.sh', `WARN completion notice failed run_id=${this.runId} role=green runner=${run.NOTICE} exit_code=6`);
});

Then(literal(`facade/${RUN}/green/ の stdout.log / stderr.log / exitcode.txt は通知前と同一で(stderr.log への追記なし)、exitcode.txt は \`0\` のまま、green runner の終了コードは 0 である`), function () {
  assert.deepEqual(run.files(this, 'green'), this.published);
  assert.deepEqual(this.published, { 'stdout.log': 'out\n', 'stderr.log': 'err\n', 'exitcode.txt': '0\n' });
  assert.equal(run.slotRow(this, 'green').status, 'SUCCEEDED');
});

for (const suffix of [
  'green の完了通知が終了コード 6 で失敗し、rapid_runs.green_status が NULL、exitcode.txt が `0` である',
  `green(background)の完了通知が終了コード 6 で失敗し、rapid_runs.green_status が NULL、facade/${RUN}/green/exitcode.txt が \`0\` である`,
]) {
  Given(literal(`run_id=${RUN} の ${suffix}`), { timeout: 60000 }, async function () {
    await failGreenNotice(this);
    live.letFinish(this, 'green');
    assert.equal(run.waitNotice(this, 'green').status, 6);
    run.settle(this);
    assert.equal(rapidRun(this).green_status, null);
    this.published = run.files(this, 'green');
    assert.equal(this.published['exitcode.txt'], '0\n');
    // 見回り(patrol.steps.js の step)は、この実行と同じ成果物・設定・管理 DB を、通知の時間切れと送り直しを待つ時間
    // (COMPLETION_NOTICE_LIMIT_SEC + 300 秒)が過ぎた時刻で見る
    this.scene = Object.assign(patrolRun.liveScene(this), {
      db: this.db, now: new Date(Date.now() + 700 * 1000).toISOString().replace(/\.\d+Z$/, 'Z'),
      mode: 'background',
    });
  });
}

Given(literal('管理 DB が復旧している'), function () {
  run.repairUpdate(this);
});

When(literal(`運用者が \`${run.NOTICE} ${NOTICE_ARGS('green')}\` を再実行する`), function () {
  this.rerunArgs = NOTICE_ARGS('green').replace(RUN, this.runId).split(' ');
  this.rerun = run.command(this, 'rapid-crosscheck-runner.sh', this.rerunArgs);
});

Then(literal('終了コードは 0 で rapid_runs.green_status は `SUCCEEDED` になり、green の Runner Result と業務ジョブのジョブスケジューラ応答は変わらない'), function () {
  assert.equal(this.rerun.status, 0, this.rerun.stderr);
  assert.equal(rapidRun(this).green_status, 'SUCCEEDED');
  assert.deepEqual(run.files(this, 'green'), this.published);
});

Then(literal('同じコマンドをもう 1 回実行しても終了コードは 0 で rapid_runs の green_* 列は変わらない(先勝ち。完了結果は一度だけ登録される)'), function () {
  const before = rapidRun(this);
  const again = run.command(this, 'rapid-crosscheck-runner.sh', this.rerunArgs, { RELAY_GATE_NOW: '2030-01-01T00:00:00Z' });
  assert.equal(again.status, 0, again.stderr);
  assert.deepEqual(rapidRun(this), before);
});

Then(literal('green の監視対象は exitcode.txt=0 により正常終了と判定される'), function () {
  assert.match(p.log(this.scene), new RegExp(`monitor record run_id=${this.runId} role=green .* monitor_status=COMPLETED `));
});

Then(literal(`blue の exitcode.txt も \`0\` なので、stderr に "alert: level=warning kind=compare-missing run_id=${RUN}" で始まる行が 1 行出る(復旧は運用者の同一引数再実行)`), function () {
  const alerts = this.scene.patrol.alerts.filter((line) => line.startsWith(`alert: level=warning kind=compare-missing run_id=${this.runId}`));
  assert.equal(alerts.length, 1, p.dump(this.scene));
});
