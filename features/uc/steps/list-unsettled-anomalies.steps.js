// UC BDD(②)step definition。UC「片付いていない異常を一覧で見る」。
// 「SSH が切れて結果不明で終わった」は、本物の relay-gate.sh を動かして切断を起こし、本物の hang-detector.sh で知らせる(support/cut-run.js)。ほかの印と接続先の状態は
// ops/features/steps/support/anomaly-scene.js で置く。World と Before / After は configure-feature-flags.steps.js のもの、
// 後始末(h.cleanup)は select-slot-mode-and-launch-runners.steps.js の After を使う。
'use strict';
const { Given, When, Then, After } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const h = require('./support/facade-harness');
const cutRun = require('./support/cut-run');
const s = require('../../../ops/features/steps/support/anomaly-scene');
const a = require('../../../ops/features/steps/support/abort-scene');
const r = require('../../../ops/features/steps/support/rerun-scene');
const { done } = require('../../../ops/features/steps/support/rerun-steps');

const { literal } = h;
const RUN = '20260830T113000-JOB001-3f9a1c2e';
const run = (n) => `20260830T11300${n}-JOB00${n}-0000000${n}`;

After(function () {
  s.cleanup(this.scene);
});

function sceneOf(world) {
  world.scene = world.scene || s.create(world.root);
  return world.scene;
}

// ---- 正常系 ----

Given(literal('見回りが、20260830T113000-JOB001-3f9a1c2e の結果不明と、別の実行の green のハング疑いを知らせている'), function () {
  const scene = sceneOf(this);
  s.installSsh(scene);
  s.addRemoteResultUnknown(scene, RUN, 'host-blue-01');
  s.addRun(scene, run(2), { role: 'green', mode: 'background', host: 'host-green-01' });
  s.addMark(scene, `${run(2)}.green`, 'HANG_SUSPECTED_NOTIFIED\n', s.hoursAgo(1));
});

When(literal('list-anomalies.sh を実行する'), function () {
  s.list(this.scene);
});

Then(literal('1 行目は last_patrol_at= で始まり、続く 2 行は結果不明(level=error)、ハング疑い(level=warning)の順である'), function () {
  assert.match(this.scene.result.lines[0], /^last_patrol_at=2/);
  assert.deepEqual(this.scene.result.rows.map((row) => [row.kind, row.level]), [['result-unknown', 'error'], ['hang-suspected', 'warning']]);
});

Given(literal('結果不明の実行が 2 件あり、片方の実装は SSH 先でまだ動いていて、もう片方は止まっている'), function () {
  const scene = sceneOf(this);
  s.installSsh(scene);
  for (const [runId, record] of [[run(1), s.startProcess(scene)], [run(2), s.goneProcess()]]) {
    s.addRemoteResultUnknown(scene, runId, 'host-blue-01');
    s.addRemoteRecord(scene, runId, { pid: record });
  }
});

Then(literal('動いている実行の行は process が running で rerun が wait、止まっている実行の行は process が stopped で rerun が check である'), function () {
  s.assertRow(this.scene, run(1), { process: 'running', rerun: 'wait' });
  s.assertRow(this.scene, run(2), { process: 'stopped', rerun: 'check' });
});

Given(literal('SSH が切れて結果不明(6)で終わった実行があり、SSH 先の実装は まだ動いている'), { timeout: 60000 }, function () {
  return cutRun.startCutRun(this, { finished: false });
});

Given(/^SSH が切れて結果不明\(6\)で終わった実行があり、SSH 先の実装は 終了コード (\d+) で終わっている$/, { timeout: 60000 }, function (code) {
  return cutRun.startCutRun(this, { exitCode: Number(code) });
});

Given(literal('SSH が切れて結果不明(6)で終わった実行があり、SSH 先の実装は 記録を残せない接続先で動いた'), { timeout: 60000 }, function () {
  return cutRun.startCutRun(this, { noRecord: true });
});

Then(/^その行の process は (\S+)、exit_code は (\S+) である$/, function (process, code) {
  s.assertRow(this.scene, this.remoteRunId, { process, exit_code: code });
});

Given(literal('見回りが結果不明の実行の終了コード 0 を確かめて続報を出し、そのあと同じ JOB_ID と引数の次の回の実行が終わっている'), function () {
  const scene = sceneOf(this);
  s.installSsh(scene);
  this.settle = (days) => s.addMark(scene, `${RUN}.foreground.result-unknown`, 'SETTLED exit_code=0\n', s.hoursAgo(days * 24));
  s.addRun(scene, RUN, { host: 'host-blue-01', files: s.RESULT_UNKNOWN });
  s.addRun(scene, '20260831T113000-JOB001-aaaaaaaa', { host: 'host-blue-01', files: { 'exitcode.txt': '0\n' } });
});

When(literal('続報の 3 日後と 8 日後に list-anomalies.sh を実行する'), function () {
  this.results = [[3, []], [8, []], [8, ['--all']]].map(([days, args]) => {
    this.settle(days);
    return s.list(this.scene, args);
  });
});

Then(literal('3 日後は exit_code が 0 の行があり、8 日後には無い(--all ではある)'), function () {
  assert.deepEqual(this.results.map((result) => result.rows.map((row) => [row.run_id, row.exit_code])), [[[RUN, '0']], [], [[RUN, '0']]]);
});

Given(literal('ハング検知ジョブが、ハング疑いだけを見つけて終了コード 3 で終わった'), function () {
  const scene = sceneOf(this);
  s.addRun(scene, RUN, { role: 'green', mode: 'background' });
  s.addMark(scene, `${RUN}.green`, 'HANG_SUSPECTED_NOTIFIED\n');
});

Then(literal('kind=hang-suspected の行がある'), function () {
  s.assertRow(this.scene, RUN, { kind: 'hang-suspected', level: 'warning', role: 'green' });
});

Given(literal('見回りが動いていて、片付いていない異常が無い'), function () {
  s.patrolled(sceneOf(this));
});

Then(literal('last_patrol_at= の行と列名の行だけが出て、終了コード 0 で終わる'), function () {
  assert.equal(this.scene.result.lines.length, 2, s.dump(this.scene));
  assert.match(this.scene.result.lines[0], /^last_patrol_at=2/);
  assert.equal(this.scene.result.status, 0);
});

// ---- 異常系 ----

Given(literal('RAPID_CROSSCHECK_MODE=background で管理 DB が止まっている'), function () {
  const scene = sceneOf(this);
  scene.env = { RAPID_CROSSCHECK_MODE: 'background', HANG_DB_CONN_REF: h.CONN_REF };
  s.addMark(scene, 'management-db', 'NOTIFIED\n');
  s.write(path.join(scene.binDir, 'psql'), `#!/bin/sh\n: >'${this.root}/psql-called'\nexit 2\n`);
  fs.chmodSync(path.join(scene.binDir, 'psql'), 0o755);
});

Then(literal('終了コード 0 で一覧が出て、管理 DB への接続は行われない'), function () {
  assert.equal(this.scene.result.status, 0, s.dump(this.scene));
  assert.equal(this.scene.result.rows.length, 1);
  assert.ok(!fs.existsSync(`${this.root}/psql-called`));
});

Given(literal('結果不明の実行が 3 件あり、どれも応答しない同じ SSH 先で動かした'), function () {
  s.installSsh(sceneOf(this), { silentHosts: ['host-blue-01'] });
  [1, 2, 3].forEach((n) => s.addRemoteResultUnknown(this.scene, run(n), 'host-blue-01'));
});

Then(literal('10 秒ほどで 3 件とも process と exit_code が unknown の行として出て、終了コード 0 で終わる'), function () {
  assert.ok(this.scene.result.elapsedMs < 13000, s.dump(this.scene));
  [1, 2, 3].forEach((n) => s.assertRow(this.scene, run(n), { process: 'unknown', exit_code: 'unknown' }));
  assert.equal(this.scene.result.status, 0);
});

Given(literal('見回りが一度も動いていない'), function () {
  sceneOf(this);
});

Then(literal('1 行目は "last_patrol_at=-" で、標準エラーに見回りが動いていないことを示す warn が 1 行出る'), function () {
  assert.equal(this.scene.result.lines[0], 'last_patrol_at=-');
  assert.equal(this.scene.result.stderr, 'warn: hang-detector has never run\n');
});

Given(literal('kind=compare-missing の印が 25 時間前に作られ、kind=result-unknown の印も 25 時間前に作られて、結果は分からず、中止もされていない'), function () {
  const scene = sceneOf(this);
  s.installSsh(scene);
  s.addMark(scene, `${run(1)}.run.compare-missing`, 'NOTIFIED\n', s.hoursAgo(25));
  s.addRemoteResultUnknown(scene, run(2), 'host-blue-01', s.hoursAgo(25));
});

Then(literal('compare-missing の行は無く、result-unknown の行はある(--all では両方ある)'), function () {
  assert.deepEqual(this.scene.result.rows.map((row) => row.kind), ['result-unknown']);
  assert.deepEqual(s.list(this.scene, ['--all']).rows.map((row) => row.kind), ['result-unknown', 'compare-missing']);
});

// 成否は <実装>.code の終了コードで決まる
Given(literal('green の実行エラーを知らせた実行があり、1 回目のリランは失敗し、リランした実行をもう一度リランして成功した'), { timeout: 60000 }, async function () {
  const scene = r.extend(a.create(this.root));
  this.scene = scene;
  scene.mode = 'off';
  r.executable(r.sandbox(scene, r.IMPL), ['#!/bin/sh', 'exit "$(cat "$0.code")"']);
  a.slot(scene, 'green', { files: done(1) });
  s.addMark(scene, `${a.RUN_ID}.green`, 'EXEC_ERROR_NOTIFIED\n', s.hoursAgo(1));
  let source = a.RUN_ID;
  this.shown = [];
  for (const code of [1, 0]) {
    fs.writeFileSync(`${r.sandbox(scene, r.IMPL)}.code`, `${code}\n`);
    await r.rerun(scene, source, 'green');
    source = r.newRunId(scene);
    r.finish(scene, source, 'green');
    assert.equal(r.file(scene, source, 'green', 'exitcode.txt'), `${code}\n`);
    this.shown.push(s.list(scene).rows);
  }
});

When(literal('それぞれのリランが終わったあとに list-anomalies.sh を実行する'), function () {
  assert.equal(this.shown.length, 2);
});

Then(literal('1 回目のあとは元の実行の行があり、2 回目のあとは無い(--all ではある)'), function () {
  const [failed, succeeded] = this.shown;
  assert.deepEqual(failed.map((row) => [row.kind, row.run_id, row.role]), [['background-exec-error', a.RUN_ID, 'green']]);
  assert.deepEqual(succeeded, []);
  assert.deepEqual(s.list(this.scene, ['--all']).rows.map((row) => row.run_id), [a.RUN_ID]);
});
