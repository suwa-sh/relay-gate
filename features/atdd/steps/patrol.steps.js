// ATDD(①)step definition。UC「background 実行の経過時間と終了状態を判定する」「ハング疑い・実行エラー・比較異常を通知する」。
//   SPEC-008-01-1〜7 / SPEC-008-03-2 / SPEC-008-04-1 / SPEC-008-07-1〜9 / SPEC-012-01-2 / SPEC-012-01-7
// 本番(foreground)の異常は、本物の relay-gate.sh を動かして強制終了や切断で起こす(features/uc/steps/support/patrol-run.js、cut-run.js)。
// 検証側の異常は、決まった日時の成果物を置いて見る(ops/features/steps/support/patrol-scene.js)。
// World と Before / After、後始末は、ほかの ATDD の step と同じ(list-unsettled-anomalies.steps.js の冒頭)。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const YAML = require('yaml');
const h = require('../../uc/steps/support/facade-harness');
const live = require('../../uc/steps/support/live-run');
const cutRun = require('../../uc/steps/support/cut-run');
const abortLive = require('../../uc/steps/support/abort-live');
const patrolRun = require('../../uc/steps/support/patrol-run');
const p = require('../../../ops/features/steps/support/patrol-scene');
const { RUN, RUN2, files, exitCode, foreground, assertAlerts } = require('../../../ops/features/steps/support/patrol-steps');
const a = require('../../../ops/features/steps/support/abort-scene');
const s = require('../../../ops/features/steps/support/anomaly-scene');

const { literal } = h;
const CONTRACT = path.join(__dirname, '../../../docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml');

function sceneOf(world) {
  world.scene = world.scene || p.create(world.root);
  return world.scene;
}

function hang(world, runId = RUN, role = 'green') {
  files(sceneOf(world), runId, role, {});
}

// 前提の step をほかの UC と共有する Scenario(管理 DB が停止している、RAPID_CROSSCHECK_MODE=off)では、
// そのモードと管理 DB の状態のまま、ハング疑いと受け取り手が消えた実行を 1 件ずつ置いて見回る
function patrol() {
  if (!this.scene) {
    Object.assign(sceneOf(this), { mode: this.flags.RAPID_CROSSCHECK_MODE, dbStopped: this.dbStopped === true });
    hang(this);
    foreground(this.scene, RUN2, { received: false });
  }
  p.patrol(this.scene);
}

for (const text of ['見回りが実行される', '検知ジョブが実行される', 'ハング検知ジョブが実行される', 'ハング検知ジョブが既定の設定で実行される',
  '2 回目の見回りでハング検知ジョブが実行される', '次の見回りでハング検知ジョブが実行される', '検知ジョブが終了する',
  'ジョブスケジューラでハング検知ジョブの結果を確認する']) {
  When(literal(text), { timeout: 60000 }, patrol);
}

// ---- 本番に関わる異常(SPEC-008-01-1〜3、7) ----

Given(literal('foreground の実行中に起動スクリプトが強制終了された'), { timeout: 60000 }, async function () {
  patrolRun.startLiveBlue(this);
  await patrolRun.killLauncher(this);
});

Then(literal('受け取り手が消えた実行として知らされ、実行は止められない'), function () {
  assertAlerts(this.scene, ['receiver-lost']);
  assert.equal(this.scene.patrol.status, 6);
  assert.ok(live.groupAlive(live.implementationGroup(this, this.liveRunId, 'blue')));
});

Given(literal('foreground の runner が exitcode.txt を書く前に消えた'), { timeout: 60000 }, async function () {
  patrolRun.startLiveBlue(this);
  await patrolRun.killEverything(this);
  patrolRun.assertRoleHasOnlyStarted(this);
});

Then(literal('途中で消えた実行として知らされる'), function () {
  // 起動スクリプトも一緒に消えたため、受け取り手が消えたことも知らせる
  assertAlerts(this.scene, ['receiver-lost', 'run-vanished']);
  assert.equal(this.scene.patrol.status, 6);
});

Then(literal('ファイルで分かる異常は知らされる'), function () {
  assertAlerts(this.scene, ['management-db-unavailable', 'hang-suspected', 'receiver-lost']);
});

Given(literal('結果不明を知らせたあとに、運用者が中止を記録した'), { timeout: 60000 }, async function () {
  await cutRun.startCutRun(this, { finished: false });
  const scene = abortLive.liveScene(this, this.remoteRunId);
  await abortLive.answerYes(scene, 'abort-blue.sh');
  assert.equal(scene.abort.status, 0, a.dump(scene));
  this.scene = patrolRun.liveScene(this);
});

When(literal('見回りが繰り返し実行される'), function () {
  this.results = [1, 2].map(() => p.patrol(this.scene));
});

Then(literal('その結果不明は再び知らされず、異常の一覧からも外れる'), function () {
  assert.deepEqual(this.results.map((result) => [result.status, result.alerts]), [[0, []], [0, []]]);
  assert.deepEqual(s.list(this.scene).rows, []);
});

// ---- 検証側の異常(SPEC-008-01-4〜6、SPEC-008-03-2、SPEC-008-04-1) ----

Given(literal('background role の exitcode.txt がなく経過時間が hang_detect_limit_minutes を超過'), function () {
  hang(this);
});

Then(literal('ハング疑いとして通知される'), function () {
  assertAlerts(this.scene, ['hang-suspected']);
});

Given(literal('background role の exitcode.txt が非 0'), function () {
  exitCode(sceneOf(this), RUN, 'green', '1');
});

Then(literal('background 実行エラーとして通知される'), function () {
  assertAlerts(this.scene, ['background-exec-error']);
});

Given(literal('exitcode.txt が 0'), function () {
  exitCode(sceneOf(this), RUN, 'green', '0');
});

Then(literal('通知されない'), function () {
  assertAlerts(this.scene, []);
  assert.equal(this.scene.patrol.status, 0);
});

Then(literal('管理 DB なしで slot 成果物を走査して監視する'), function () {
  assertAlerts(this.scene, ['hang-suspected', 'receiver-lost']);
  assert.match(p.log(this.scene), /INFO scanning artifacts only mode=off/);
});

Given(literal('ハング疑いを検知した'), { timeout: 60000 }, function () {
  live.setStandardFlags(h, this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off');
  live.writeImpl(this, 'blue', ['exit 0']);
  live.writeImpl(this, 'green', [live.WAIT_FOR_GO]);
  this.firstRun = h.startRelayGate(this, ['JOB001', '20260830']);
  live.waitStarted(this, 'green');
  [this.liveRunId] = live.runIds(this);
  this.scene = patrolRun.liveScene(this);
  // 本物の実行の 61 分後に見回る
  this.scene.now = new Date(Date.now() + 61 * 60000).toISOString().replace(/\.\d+Z$/, 'Z');
});

Then(literal('対象の状態は RUNNING のままで、プロセスは停止されず、新しい依頼も作られていない'), function () {
  assertAlerts(this.scene, ['hang-suspected']);
  const names = fs.readdirSync(path.join(this.artifactRoot, 'facade', this.liveRunId, 'green'));
  assert.ok(!names.includes('exitcode.txt') && !names.includes('aborted.txt') && !names.includes('stop-requested.txt'), names.join(' '));
  assert.ok(live.groupAlive(live.implementationGroup(this, this.liveRunId, 'green')));
  assert.deepEqual(live.runIds(this), [this.liveRunId]);
});

// ---- 知らせ方(SPEC-008-07、SPEC-012-01-2) ----

Given(literal('新たな background 異常が無い'), function () {
  exitCode(sceneOf(this), RUN, 'green', '0');
});

Then(literal('終了コード 0 で終わり、標準エラーに異常の行は出ない'), function () {
  assert.equal(this.scene.patrol.status, 0);
  assertAlerts(this.scene, []);
});

Given(literal('新たに見つけた異常がハング疑いだけである'), function () {
  hang(this);
  hang(this, RUN2, 'blue');
});

function assertWarningsAreListed(world, kinds) {
  assertAlerts(world.scene, kinds);
  assert.equal(world.scene.patrol.status, 3);
  assert.ok(world.scene.patrol.alerts.every((line) => line.startsWith('alert: level=warning ')));
  assert.deepEqual(s.list(world.scene).rows.map((row) => row.kind).sort(), [...kinds].sort());
}

Then(literal('警告終了(終了コード 3)で終わり、異常の一覧に残り、標準エラーにハング疑いの対象ごとに warning の行が 1 行ずつ出る'), function () {
  assertWarningsAreListed(this, ['hang-suspected', 'hang-suspected']);
});

Given(literal('background 実行エラーまたは速報クロスチェック異常だけを新たに見つけた'), function () {
  exitCode(sceneOf(this), RUN, 'green', '1');
  exitCode(this.scene, RUN2, 'blue', '2');
});

Then(literal('警告終了(終了コード 3)で終わり、異常の一覧に残り、標準エラーに異常の対象ごとに warning の行が 1 行ずつ出る'), function () {
  assertWarningsAreListed(this, ['background-exec-error', 'background-exec-error']);
});

Given(literal('同じ見回りでハング疑いと、受け取り手が消えた foreground の実行を新たに見つけた'), function () {
  hang(this);
  foreground(this.scene, RUN2, { received: false });
});

Then(literal('失敗を表す終了コードで終わり、標準エラーにそれぞれ 1 件 1 行で出る'), function () {
  assertAlerts(this.scene, ['hang-suspected', 'receiver-lost']);
  assert.equal(this.scene.patrol.status, 6);
});

Given(literal('ハング検知ジョブが標準エラーに出した異常の行'), function () {
  hang(this);
  foreground(this.scene, RUN2, { received: false });
  p.patrol(this.scene);
});

When(literal('行の内容を確認する'), function () {
  this.lines = this.scene.patrol.alerts;
});

Then(literal('対象(run_id と role、または速報比較依頼)、段階(warning / error)、経過時間が含まれる'), function () {
  assert.deepEqual(this.lines, [
    `alert: level=warning kind=hang-suspected run_id=${RUN} role=green job_id=JOB001 elapsed_minutes=74`,
    `alert: level=error kind=receiver-lost run_id=${RUN2} role=blue job_id=JOB002 elapsed_minutes=64`,
  ]);
});

for (const [text, mode] of [
  ['管理 DB を使う設定(RAPID_CROSSCHECK_MODE が off 以外)で、前回の見回りで通知した異常の状態がその後変わっていない', 'background'],
  ['RAPID_CROSSCHECK_MODE=off で、前回の見回りで通知した異常の状態がその後変わっていない', 'off'],
]) {
  Given(literal(text), { timeout: 60000 }, function () {
    sceneOf(this).mode = mode;
    hang(this);
    p.patrol(this.scene);
    assertAlerts(this.scene, ['hang-suspected']);
  });
}

Then(literal('同じ異常の行は標準エラーに出ず、ほかに新たな異常が無ければ終了コード 0 で終わる'), function () {
  assertAlerts(this.scene, []);
  assert.equal(this.scene.patrol.status, 0);
});

Given(literal('RAPID_CROSSCHECK_MODE=off で異常を通知した'), function () {
  sceneOf(this).mode = 'off';
  hang(this);
  p.writeRuns(this.scene);
  const facadeOnly = () => Object.entries(s.snapshot(this.scene)).filter(([file]) => file.includes('/facade/')).map(([file, [, text]]) => [file, text]);
  this.facadeOnly = facadeOnly;
  this.before = facadeOnly();
  p.patrol(this.scene);
});

When(literal('成果物ルート配下を確認する'), function () {
  this.after = this.facadeOnly();
});

Then(literal('通知済みの印が残っており、Runner Result の契約ファイル(stdout.log / stderr.log / exitcode.txt / execution-spec.json / started-at.txt / aborted.txt)の内容は変わっていない'), function () {
  assert.deepEqual(p.markNames(this.scene), [`${RUN}.green`]);
  assert.deepEqual(this.after, this.before);
});

Given(literal('異常を通知したが、その回の通知済みの印の保存に失敗した'), function () {
  hang(this);
  p.lock(this.scene, path.dirname(p.markPath(this.scene, 'x')), 0o555);
  p.patrol(this.scene);
  assertAlerts(this.scene, ['hang-suspected']);
  assert.equal(this.scene.patrol.status, 6);
  p.unlock(this.scene);
});

Then(literal('同じ異常の行が再び標準エラーに出て、その段階に応じた終了コードで終わる'), function () {
  assertAlerts(this.scene, ['hang-suspected']);
  assert.equal(this.scene.patrol.status, 3);
});

Given(literal('background 異常を検知'), function () {
  hang(this);
});

Then(literal('標準エラーの行と異常の一覧で異常を判定でき、ジョブステータスが失敗になるのは本番に関わる異常と見回り自体の不具合のときだけである'), function () {
  assertWarningsAreListed(this, ['hang-suspected']);
  // 本番に関わる異常
  foreground(this.scene, RUN2, { received: false });
  assert.equal(p.patrol(this.scene).status, 6);
  // 見回り自体の不具合
  p.lock(this.scene, path.join(this.scene.artifactRoot, 'facade'), 0o000);
  assert.equal(p.patrol(this.scene).status, 6);
  p.unlock(this.scene);
  assert.equal(p.patrol(this.scene).status, 0);
});

// ---- 設定の項目(SPEC-012-01-7) ----

Given(literal('relay-gate の設定ファイル一式'), function () {
  this.configFiles = YAML.parse(fs.readFileSync(CONTRACT, 'utf8')).config_files;
});

When(literal('通知に関する設定項目を探す'), function () {
  this.found = this.configFiles.flatMap((file) => (file.keys || []).map((key) => key.name))
    .filter((name) => /NOTIFY|ALERT|MAIL|SMTP|SUBJECT|RECIPIENT|WEBHOOK/.test(name));
});

Then(literal('任意の通知コマンドの項目だけがあり、宛先・件名の項目は無い'), function () {
  // BACKGROUND_ALERT_EXIT_CODE は終了コードの設定で、通知の送り方や宛先ではない
  assert.deepEqual(this.found, ['NOTIFY_COMMAND', 'BACKGROUND_ALERT_EXIT_CODE']);
});
