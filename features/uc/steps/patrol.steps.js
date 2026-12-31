// UC BDD(②)step definition。UC「background 実行の経過時間と終了状態を判定する」「ハング疑い・実行エラー・比較異常を通知する」
// 「監視記録を保存する」。
// 本番(foreground)が途中で消えた・受け取り手が消えた・結果不明は、本物の relay-gate.sh を動かして強制終了や切断を起こす(support/patrol-run.js、
// support/cut-run.js)。ほかの step の本体は ops/features/steps/support/patrol-steps.js(tier BDD と共有)。
// World と Before / After は configure-feature-flags.steps.js のもの、後始末(h.cleanup と一時 PostgreSQL の停止)は
// select-slot-mode-and-launch-runners.steps.js の After / AfterAll、scene の後始末は list-unsettled-anomalies.steps.js の After を使う。
'use strict';
const cucumber = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const order = require('./support/background-order-run');
const YAML = require('yaml');
const h = require('./support/facade-harness');
const live = require('./support/live-run');
const cutRun = require('./support/cut-run');
const abortLive = require('./support/abort-live');
const patrolRun = require('./support/patrol-run');
const p = require('../../../ops/features/steps/support/patrol-scene');
const steps = require('../../../ops/features/steps/support/patrol-steps');
const a = require('../../../ops/features/steps/support/abort-scene');
const s = require('../../../ops/features/steps/support/anomaly-scene');

const { Given, When, Then } = cucumber;
const { literal } = h;
const CONTRACT = path.join(__dirname, '../../../docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml');

cucumber.BeforeStep(function ({ pickleStep }) {
  this.stepText = pickleStep.text;
});

function sceneOf(world) {
  if (!world.scene) {
    world.scene = p.create(world.root);
  }
  return world.scene;
}

// configure-feature-flags.steps.js が受け持つ
const SHARED = ['終了コード 0 で終了する', '終了コード 6 で終了する'];
// このファイルの下で受け持つ
const OWN = [
  'blue が foreground で実行中', 'blue が foreground で started-at.txt だけ', 'blue(foreground)が結果不明で通知済み', '実行 A が結果不明',
  '基盤適用設計者が所有する', '設定項目を CLI 契約', '定義されたキーは', '管理 DB 接続は参照名', 'CLI 契約 config_files',
  'blue の実装は動き続けている', 'run_id が A の alert 行', 'exitcode.txt は 6 のままで',
];
steps.register(cucumber, [
  { file: path.join(__dirname, '../judge-background-execution-state.feature') },
  { file: path.join(__dirname, '../notify-detected-anomalies.feature'), defaults: true },
  { file: path.join(__dirname, '../save-monitor-records.feature') },
], { sceneOf, except: (text) => order.owns(text) || SHARED.includes(text) || OWN.some((start) => text.startsWith(start)) });

// ---- 本物の実行 ----

Given(literal('blue が foreground で実行中(running.lock は保持されている)で、起動スクリプトが強制終了され receiver.lock が外れ、received.txt が無い'), { timeout: 60000 }, async function () {
  patrolRun.startLiveBlue(this);
  await patrolRun.killLauncher(this);
});

Then(literal('blue の実装は動き続けている'), function () {
  assert.ok(live.groupAlive(live.implementationGroup(this, this.liveRunId, 'blue')));
});

Given(literal('blue が foreground で started-at.txt だけがあり、facade と runner が強制終了されて running.lock と receiver.lock が外れ、receiver-lost は通知済みである'), { timeout: 60000 }, async function () {
  patrolRun.startLiveBlue(this);
  await patrolRun.killLauncher(this);
  p.patrol(this.scene);
  steps.assertAlerts(this.scene, ['receiver-lost']);
  await patrolRun.killEverything(this);
  patrolRun.assertRoleHasOnlyStarted(this);
});

Given(literal('blue(foreground)が結果不明で通知済みであり、その後 SSH 先につながって記録の終了コードが 0 だと分かる'), { timeout: 60000 }, function () {
  return cutRun.startCutRun(this, { exitCode: 0 });
});

Then(literal('exitcode.txt は 6 のままで、印は "SETTLED exit_code=0" になる。一覧にはそのあと 7 日残り、exit_code は 0 と出る'), function () {
  assert.equal(live.remoteBlueFile(this, 'exitcode.txt'), '6\n');
  const mark = `${this.remoteRunId}.foreground.result-unknown`;
  assert.equal(p.readMark(this.scene, mark), 'SETTLED exit_code=0\n');
  for (const [days, count] of [[0, 1], [6, 1], [8, 0]]) {
    fs.utimesSync(p.markPath(this.scene, mark), s.hoursAgo(days * 24), s.hoursAgo(days * 24));
    const { rows } = s.list(this.scene);
    assert.deepEqual(rows.map((row) => row.exit_code), Array(count).fill('0'), `${days} days\n${s.dump(this.scene)}`);
  }
});

Given(literal('実行 A が結果不明で通知済みであり、運用者が abort-blue.sh で A の中止を記録した'), { timeout: 60000 }, async function () {
  await cutRun.startCutRun(this, { finished: false });
  const scene = abortLive.liveScene(this, this.remoteRunId);
  await abortLive.answerYes(scene, 'abort-blue.sh');
  assert.equal(scene.abort.status, 0, a.dump(scene));
  this.scene = patrolRun.liveScene(this);
  this.sshCallsBefore = s.sshCalls(this.scene).length;
});

Then(literal('run_id が A の alert 行は出ず、A の実行先への接続も行われない'), function () {
  steps.assertAlerts(this.scene, []);
  assert.equal(this.scene.patrol.status, 0, p.dump(this.scene));
  assert.equal(s.sshCalls(this.scene).length, this.sshCallsBefore);
});

// ---- 設定の項目 ----

Given(literal('基盤適用設計者が所有するハング検知定期ジョブ設定 /etc/relay-gate/hang-detector.env の内容が "HANG_DB_CONN_REF=relaygate-db" / "RAPID_HANG_DETECT_LIMIT_MINUTES=60" / "HANG_SCAN_WINDOW_HOURS=72" の 3 行である'), function () {
  this.settings = ['HANG_DB_CONN_REF=relaygate-db', 'RAPID_HANG_DETECT_LIMIT_MINUTES=60', 'HANG_SCAN_WINDOW_HOURS=72'];
  Object.assign(sceneOf(this), { mode: 'background', envLines: this.settings });
});

When(literal('設定項目を CLI 契約の config_files(hang-detector.env)と照らして確認する'), function () {
  this.contract = YAML.parse(fs.readFileSync(CONTRACT, 'utf8')).config_files.find((file) => file.file === 'hang-detector.env');
  // 見回りがこの設定を受け付け、契約に無いキーだけを知らないと言う
  this.scene.envExtra = ['NOTIFY_ADDRESS=ops'];
  p.patrol(this.scene);
});

Then(literal('定義されたキーは HANG_DB_CONN_REF / RAPID_HANG_DETECT_LIMIT_MINUTES / HANG_SCAN_WINDOW_HOURS と、任意の NOTIFY_COMMAND / BACKGROUND_ALERT_EXIT_CODE だけで、通知の宛先・件名に関するキーは無い'), function () {
  assert.deepEqual(this.contract.keys.map((key) => key.name), [
    'HANG_DB_CONN_REF', 'RAPID_HANG_DETECT_LIMIT_MINUTES', 'HANG_SCAN_WINDOW_HOURS', 'NOTIFY_COMMAND', 'BACKGROUND_ALERT_EXIT_CODE',
  ]);
  assert.deepEqual(this.scene.patrol.lines, ['warn: unknown key key=NOTIFY_ADDRESS path: /etc/relay-gate/hang-detector.env'], p.dump(this.scene));
});

Then(literal('管理 DB 接続は参照名 HANG_DB_CONN_REF だけで指定し、DB パスワード等の認証情報の値は含まれない'), function () {
  assert.deepEqual(this.settings.filter((line) => /DB|PASS|USER|HOST/.test(line)), ['HANG_DB_CONN_REF=relaygate-db']);
  assert.equal(this.scene.patrol.status, 0);
});

Then(literal('CLI 契約 config_files の hang-detector.env の owner は基盤適用設計者(設定所有区分: ハング検知定期ジョブ設定)である'), function () {
  assert.match(this.contract.owner, /^基盤適用設計者\(設定所有区分: ハング検知定期ジョブ設定/);
});
