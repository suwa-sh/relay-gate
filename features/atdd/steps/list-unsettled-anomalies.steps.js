// ATDD(①)step definition。UC「片付いていない異常を一覧で見る」。
//   SPEC-003-02-3 / SPEC-012-01-3 / SPEC-012-01-4 / SPEC-012-01-5 / SPEC-012-01-6
// 切断は本物の relay-gate.sh を動かして起こす(features/uc/steps/support/cut-run.js)。知らせた印は、そこでは
// 本物の hang-detector.sh が作り、ほかの Scenario では step が置く。World と Before / After は configure-feature-flags.steps.js のもの、後始末(h.cleanup)は
// select-slot-mode-and-launch-runners.steps.js の After を使う。
'use strict';
const { Given, When, Then, After } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const { literal } = require('../../uc/steps/support/facade-harness');
const cutRun = require('../../uc/steps/support/cut-run');
const s = require('../../../ops/features/steps/support/anomaly-scene');

const RUN = '20260830T113000-JOB001-3f9a1c2e';

After(function () {
  s.cleanup(this.scene);
});

When(literal('異常の一覧を見る'), function () {
  s.list(this.scene);
});

Given(literal('接続が切れたあと、SSH 先の実装が終了コード 0 で終わった'), { timeout: 60000 }, function () {
  return cutRun.startCutRun(this, { exitCode: 0 });
});

Then(literal('その行の終了コードに 0 が出る'), function () {
  s.assertRow(this.scene, this.remoteRunId, { exit_code: '0' });
});

Given(literal('結果不明の実行の業務処理が、接続先でまだ動いている'), { timeout: 60000 }, function () {
  return cutRun.startCutRun(this, { finished: false });
});

Then(literal('その行に、動いていることと、終わるまで再実行を待つことが出る'), function () {
  s.assertRow(this.scene, this.remoteRunId, { process: 'running', exit_code: '-', rerun: 'wait' });
});

Given(literal('結果不明の実行の接続先につながらない'), function () {
  this.scene = s.create(this.root);
  s.installSsh(this.scene, { silentHosts: ['host-blue-01'] });
  s.addRemoteResultUnknown(this.scene, RUN, 'host-blue-01');
});

Then(literal('長く待たされずに一覧が出て、その行の業務処理の状態は不明になる'), function () {
  assert.ok(this.scene.result.elapsedMs < 13000, s.dump(this.scene));
  s.assertRow(this.scene, RUN, { process: 'unknown', exit_code: 'unknown' });
});

Given(literal('結果不明の実行の業務処理が、接続先で終了コード 0 で終わっている'), { timeout: 60000 }, function () {
  return cutRun.startCutRun(this, { exitCode: 0 });
});

Then(literal('その行に、止まっていることと終了コード 0 が出る'), function () {
  s.assertRow(this.scene, this.remoteRunId, { process: 'stopped', exit_code: '0', rerun: 'check' });
});

Given(literal('見回りが結果不明の終了コードを確かめた翌日で、同じジョブの次の回の実行も終わっている'), function () {
  this.scene = s.create(this.root);
  s.addRun(this.scene, RUN, { host: 'host-blue-01', files: s.RESULT_UNKNOWN });
  s.addMark(this.scene, `${RUN}.foreground.result-unknown`, 'SETTLED exit_code=0\n', s.hoursAgo(24));
  s.addRun(this.scene, '20260831T113000-JOB001-aaaaaaaa', { host: 'host-blue-01', files: { 'exitcode.txt': '0\n' } });
});

Then(literal('前の結果不明の行が、終了コードとともに残っている'), function () {
  s.assertRow(this.scene, RUN, { kind: 'result-unknown', exit_code: '0' });
});
