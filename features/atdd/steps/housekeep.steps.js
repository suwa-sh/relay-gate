// ATDD(①)step definition。UC「保持日数を過ぎた終了済みの実行と確報比較依頼を判定する」「成果物と管理 DB の履歴を削除する」。
//   SPEC-014-01〜08。次は別のファイル: SPEC-014-05-4(rerun.steps.js)、SPEC-014-07-1・2(business-job.steps.js)
// 実行と依頼は ops/features/steps/support/housekeep-scene.js で置く。
// World と Before / After、後始末は、ほかの ATDD の step と同じ(list-unsettled-anomalies.steps.js の冒頭)。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const YAML = require('yaml');
const facade = require('../../uc/steps/support/facade-harness');
const live = require('../../uc/steps/support/live-run');
const verification = require('../../../facade/features/steps/support/verification');
const anomaly = require('../../../ops/features/steps/support/anomaly-scene');
const h = require('../../../ops/features/steps/support/housekeep-scene');
const { RUN, FINAL, OLD } = require('../../../ops/features/steps/support/housekeep-steps');

const { literal } = facade;
const VALIDATE = path.join(facade.FACADE_HOME, 'bin/validate-config.sh');
const CONTRACT = path.join(facade.REPO_ROOT, 'docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml');
const RECENT = '20260830T130000-JOB002-9a8b7c6d';
const RECENT_AT = '2026-08-30T13:10:00';
const RERUN = '20260830T113000-JOB001-77665544';
const FINAL_RECENT = '20260830T210000-final-8c3d0f2a';
const CONN = `HOUSEKEEP_DB_CONN_REF=${h.CONN_REF}`;
const FINAL_ENV = ['FINAL_DB_CONN_REF=relay_gate_final'];

// 管理 DB を使う設定(mode=background)の scene
function sceneOf(world, options = {}) {
  if (!world.scene) {
    world.scene = Object.assign(h.create(world.root, { artifactRoot: path.join(world.root, 'artifacts'), configDir: world.configDir }), {
      mode: 'background', connRef: CONN, ...options,
    });
  }
  return world.scene;
}

// 管理 DB に接続しない設定の scene
const offScene = (world, options) => sceneOf(world, { mode: 'off', connRef: null, ...options });

function artifactOnly(scene, runId, at, mode = 'off') {
  h.finished(scene, runId, at, { rows: false, mode });
  return scene.runs[runId].dir;
}

function assertGone(scene, runId) {
  assert.ok(!fs.existsSync(anomaly.runDir(scene, runId)), h.dump(scene));
  assert.deepEqual(marksOf(scene, runId), [], h.dump(scene));
  if (scene.db) {
    assert.ok(h.rowCounts(scene, runId).every((line) => line.endsWith('|0')), h.dump(scene));
  }
}

function marksOf(scene, runId) {
  return fs.existsSync(h.markPath(scene, '')) ? fs.readdirSync(h.markPath(scene, '')).filter((name) => name.startsWith(runId)) : [];
}

function assertKept(scene, runId) {
  const { dir, rows, counts } = scene.runs[runId];
  if (dir) {
    assert.ok(fs.existsSync(anomaly.runDir(scene, runId)), h.dump(scene));
  }
  if (rows) {
    assert.deepEqual(h.rowCounts(scene, runId), counts, h.dump(scene));
  }
}

const each = (scene, check) => Object.keys(scene.runs).forEach((runId) => check(scene, runId));

function assertExit(scene, code) {
  assert.equal(scene.result.status, code, h.dump(scene));
}

function assertLine(scene, pattern) {
  assert.ok(scene.result.lines.some((line) => pattern.test(line)), `${pattern}\n${h.dump(scene)}`);
}

When(literal('ハウスキープを実行する'), function () { h.housekeep(this.scene); });

// ---- SPEC-014-01 ----

Given(literal('ハウスキープ設定で保持日数を指定していない'), function () {
  const scene = sceneOf(this);
  h.finished(scene, RUN, OLD);
  h.finished(scene, RECENT, RECENT_AT);
});
Then(literal('最も遅い終了日時から 90 日を過ぎた終了済みの実行は削除され、90 日以内の終了済みの実行は残る'), function () {
  assertExit(this.scene, 0);
  assertGone(this.scene, RUN);
  assertKept(this.scene, RECENT);
});

Given(literal('ハウスキープ設定の保持日数が 0・負の数・整数でない値のいずれかである'), function () {
  this.values = ['0', '-1', '1.5', '30days', ''];
});
When(literal('設定検証を実行する'), function () {
  const file = path.join(this.configDir, 'housekeep.env');
  this.checked = this.values.map((value) => {
    fs.writeFileSync(file, `HOUSEKEEP_RETENTION_DAYS=${value}\n`);
    return [value, spawnSync(VALIDATE, ['--housekeep', file], { encoding: 'utf8' })];
  });
});
Then(literal('非 0 の終了コードで終わり、標準エラーに保持日数の値が不正である旨の行が出る'), function () {
  for (const [value, proc] of this.checked) {
    assert.equal(proc.status, 2, proc.stderr);
    assert.ok(proc.stderr.startsWith(`error: invalid value key=HOUSEKEEP_RETENTION_DAYS value=${value} path: `), proc.stderr);
  }
});

Given(literal('保持日数を過ぎた終了済みの実行がある'), function () { h.finished(sceneOf(this), RUN, OLD); });
When(literal('業務ジョブ(facade)を起動する'), { timeout: 60000 }, function () {
  facade.startManagementDb(this);
  h.database(this.scene, this.db);
  h.prepare(this.scene);
  facade.setFlags(this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background');
  facade.supplementFlags(this);
  facade.runRelayGate(this, ['JOB001', '20261128'], { backgroundHeld: true });
  facade.assertExit(this, 0);
  const started = this.runIds.filter((runId) => runId !== RUN);
  assert.equal(started.length, 1, `one new run is expected: ${this.runIds}`);
  live.waitUntil(() => verification.statusHistory(this.db, started[0]).includes('COMPLETED'), 'the new run to be registered');
});
Then(literal('その実行の成果物と管理 DB の行は削除されずに残る'), function () { assertKept(this.scene, RUN); });

// ---- SPEC-014-02 ----

Given(literal('すべての構成要素が終端し、最も遅い終了日時から保持日数を過ぎた実行'), function () {
  const scene = sceneOf(this);
  h.finished(scene, RUN, OLD);
  scene.runs[RUN].rows.monitor = true;
  h.mark(scene, `${RUN}.green`);
});
Then(literal('その実行の成果物ディレクトリ、管理 DB の行(並行稼働実行・slot 実行・速報実行・速報比較依頼・監視記録)、通知済みの印がすべて無くなる'), function () {
  assertGone(this.scene, RUN);
});

Given(literal('すべての構成要素が終端し、最も遅い終了日時から保持日数以内の実行'), function () { h.finished(sceneOf(this), RECENT, RECENT_AT); });
Then(/^その実行の成果物と管理 DB の行は残る$/, function () {
  assertExit(this.scene, 0);
  each(this.scene, assertKept);
});

Given(literal('リラン元の実行は保持日数を過ぎたが、parent_run_id でつながるリラン先の実行が保持日数以内である'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  h.finished(this.scene, RECENT, RECENT_AT, { parent: RUN });
});
Then(literal('リラン元とリラン先の成果物と管理 DB の行はどちらも残る'), function () { each(this.scene, assertKept); });

Given(literal('parent_run_id でつながるリランの親子すべてが終端し、保持日数を過ぎた'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  h.finished(this.scene, RERUN, OLD, { parent: RUN });
});
Then(literal('親子すべての成果物と管理 DB の行が無くなる'), function () { each(this.scene, assertGone); });

// ---- SPEC-014-03 ----

Given(literal('並行稼働実行は COMPLETED(foreground の中継は終わった)だが background slot が RUNNING のまま、ほかの構成要素の終了日時から保持日数を過ぎた実行'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  const { dir, rows } = this.scene.runs[RUN];
  delete dir.files['green/exitcode.txt'];
  dir.emptyRoles = ['green'];
  rows.slots.green = ['background', 'RUNNING', null];
  rows.request = null;
});
Given(literal('並行稼働実行は COMPLETED だが速報比較依頼が REQUESTED・CLAIMED・RUNNING のいずれかのまま、ほかの構成要素の終了日時から保持日数を過ぎた実行'), function () {
  ['REQUESTED', 'CLAIMED', 'RUNNING'].forEach((status, i) => {
    const runId = `20260830T11000${i}-JOB001-0000000${i}`;
    h.finished(sceneOf(this), runId, OLD);
    this.scene.runs[runId].rows.request = [status, null];
  });
});

const FINISHED_OFF = 'RAPID_CROSSCHECK_MODE=off で管理 DB の行が無く、execution-spec.json に記録された速報クロスチェックのモードが off で、execution-spec.json で起動対象のすべての slot の成果物ディレクトリに exitcode.txt または aborted.txt があり、その更新時刻の最も遅いものから保持日数を過ぎた実行';
Given(literal(FINISHED_OFF), function () {
  const dir = artifactOnly(offScene(this), RUN, OLD);
  delete dir.files['green/exitcode.txt'];
  dir.files['green/aborted.txt'] = OLD;
  h.mark(this.scene, `${RUN}.green`);
});
Then(literal('その実行の成果物ディレクトリと通知済みの印が無くなる'), function () {
  assertExit(this.scene, 0);
  assertGone(this.scene, RUN);
});

Given(literal('RAPID_CROSSCHECK_MODE=off で管理 DB の行が無く、起動対象のすべての slot が終了しているが、その最も遅い更新時刻から保持日数以内の実行'), function () {
  artifactOnly(offScene(this), RUN, OLD).files['green/exitcode.txt'] = RECENT_AT;
});
Then(/^(?:経過日数にかかわらず)?その実行の成果物ディレクトリは残る$/, function () { assertKept(this.scene, RUN); });

Given(literal('RAPID_CROSSCHECK_MODE=off で管理 DB の行が無く、起動対象の slot のいずれかの成果物ディレクトリに exitcode.txt も aborted.txt も無い実行(途中で消えた foreground を除く)'), function () {
  const dir = artifactOnly(offScene(this), RUN, OLD);
  delete dir.files['green/exitcode.txt'];
  dir.emptyRoles = ['green'];
});

Given(literal('管理 DB の行が無く、execution-spec.json に記録された速報クロスチェックのモードが off で、execution-spec.json で mode が off の slot があり、その slot の成果物ディレクトリが無く、起動対象のほかの slot はすべて終了して保持日数を過ぎた実行'), function () {
  const dir = artifactOnly(offScene(this), RUN, OLD);
  delete dir.files['green/exitcode.txt'];
  delete dir.spec.roles.green;
});
Then(/^その実行の成果物(?:ディレクトリ)?は無くなる$/, function () {
  assertExit(this.scene, 0);
  each(this.scene, assertGone);
});

Given(literal('管理 DB の行が無く、execution-spec.json が無いか、起動対象の slot の成果物ディレクトリが無い成果物ディレクトリ'), function () {
  artifactOnly(offScene(this), RUN, OLD).spec = null;
  delete artifactOnly(this.scene, RERUN, OLD).files['green/exitcode.txt'];
});
Then(literal('その成果物ディレクトリは残り、標準エラーに warn の行が出る'), function () {
  each(this.scene, assertKept);
  assertLine(this.scene, new RegExp(`^warn: run kept execution-spec missing run_id=${RUN} `));
  assertLine(this.scene, new RegExp(`^warn: run kept slot artifact missing run_id=${RERUN} role=green `));
});

// 成果物を持たない、速報比較依頼だけのリラン
function rapidRerun(world, status, at) {
  h.finished(sceneOf(world), RUN, OLD);
  Object.assign(h.rowsOf(world.scene, RERUN), { parent: RUN, parallel: [at ? 'COMPLETED' : 'RUNNING', at], request: [status, at], rapidRun: false });
}
Given(literal('速報比較依頼だけのリランで作られた run を含むリランの親子で、すべての管理 DB の行が終端し、最も遅い終了日時から保持日数を過ぎた'), function () {
  rapidRerun(this, 'FAILED', '2026-08-30T11:45:00');
});
Then(literal('その run を含む親子すべての管理 DB の行と成果物が無くなる'), function () { each(this.scene, assertGone); });
Given(literal('速報比較依頼だけのリランで作られた run の速報比較依頼が RUNNING である'), function () { rapidRerun(this, 'RUNNING', null); });
Then(literal('その run とリランの親子の管理 DB の行と成果物は、経過日数にかかわらず残る'), function () { each(this.scene, assertKept); });

Given(literal('foreground が結果不明で終わり、exitcode.txt の更新時刻から保持日数を過ぎた実行'), function () {
  const dir = artifactOnly(offScene(this), RUN, OLD);
  dir.files['blue/outcome.txt'] = OLD;
  Object.assign(dir.text, { 'blue/exitcode.txt': '6\n', 'blue/outcome.txt': 'result-unknown\n' });
});
Given(literal('foreground が exitcode.txt も aborted.txt も残さずに消え、running.lock の更新時刻から保持日数を過ぎた実行'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  const { dir, rows } = this.scene.runs[RUN];
  delete dir.files['blue/exitcode.txt'];
  dir.emptyRoles = ['blue'];
  dir.lock = { at: OLD, held: false };
  Object.assign(rows, { parallel: ['RUNNING', null], request: null });
  rows.slots.blue = ['foreground', 'RUNNING', null];
});

// ---- SPEC-014-04 ----

Given(literal('開始日時とほかの構成要素の終了日時は保持日数より古いが、最も遅い構成要素の終了日時が保持日数以内の実行'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  this.scene.runs[RUN].rows.slots.green[2] = '2026-08-30T12:30:00';
});
function finalRequests(world) {
  h.addFinal(world.scene, FINAL, 'SUCCEEDED', '2026-08-29T22:00:00');
  h.addFinal(world.scene, FINAL_RECENT, 'FAILED', '2026-08-30T22:00:00');
}
Given(literal('管理 DB に接続する設定で、終端状態の確報比較依頼のうち、completed_at から保持日数を過ぎた依頼と過ぎていない依頼がある'), function () {
  sceneOf(this);
  finalRequests(this);
});
Then(literal('過ぎた依頼だけが無くなり、過ぎていない依頼は残る'), function () {
  assert.deepEqual([FINAL, FINAL_RECENT].map((id) => h.finalExists(this.scene, id)), [false, true], h.dump(this.scene));
});
Given(literal('REQUESTED・CLAIMED・RUNNING のいずれかの確報比較依頼が、登録から保持日数より長く経っている'), function () {
  ['REQUESTED', 'CLAIMED', 'RUNNING'].forEach((status, i) => h.addFinal(sceneOf(this), `20260501T210000-final-0000000${i}`, status, null));
});
Then(literal('その依頼は残る'), function () {
  this.scene.finals.forEach(({ id }) => assert.ok(h.finalExists(this.scene, id), h.dump(this.scene)));
});
Given(literal('RAPID_CROSSCHECK_MODE=off で、確報クロスチェックを使う設置(確報クロスチェック worker の設定がある設置)で、ハウスキープ設定に管理 DB 接続参照名があり、終端状態で completed_at から保持日数を過ぎた確報比較依頼がある'), function () {
  h.addFinal(sceneOf(this, { mode: 'off', finalEnv: FINAL_ENV }), FINAL, 'SUCCEEDED', '2026-08-29T22:00:00');
});
Then(literal('その確報比較依頼は無くなる'), function () { assert.ok(!h.finalExists(this.scene, FINAL), h.dump(this.scene)); });

// ---- SPEC-014-05 ----

Given(literal('前回のハウスキープが削除対象の成果物を削除待ちの置き場へ移したあとに失敗した'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  this.scene.runs[RUN].dir = null;
  anomaly.write(h.pendingPath(this.scene, `${RUN}/blue/exitcode.txt`), '0\n');
});
Given(literal('前回のハウスキープが成果物を消したあと、その単位の管理 DB の行の削除に失敗した'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  this.scene.runs[RUN].dir = null;
});
When(literal('次のハウスキープを実行する'), function () { h.housekeep(this.scene); });
Then(literal('置き場に残っていた成果物と、その単位の管理 DB の行が無くなる'), function () {
  assert.deepEqual(fs.readdirSync(h.pendingPath(this.scene)), []);
  assertGone(this.scene, RUN);
});
Then(literal('その単位の管理 DB の行が無くなり、ほかに失敗が無ければ終了コード 0 で終わる'), function () {
  assertExit(this.scene, 0);
  assertGone(this.scene, RUN);
});
Given(literal('削除対象を削除し終えたハウスキープの直後'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  h.finished(this.scene, RECENT, RECENT_AT);
  h.housekeep(this.scene);
  assert.ok(this.scene.result.stdoutLines.includes('deleted_run_units=1'), h.dump(this.scene));
  this.after = [h.snapshot(this.scene), h.dumpDatabase(this.scene)];
});
When(literal('同じ状態のままハウスキープをもう一度実行する'), function () { h.housekeep(this.scene); });
Then(literal('削除件数 0 を標準出力に出して終了コード 0 で終わり、成果物と管理 DB の行は 1 回目の後と同じである'), function () {
  assertExit(this.scene, 0);
  const counts = this.scene.result.stdoutLines.filter((line) => /^(?:purged|deleted)_/.test(line));
  assert.equal(counts.length, 5);
  assert.ok(counts.every((line) => line.endsWith('=0')), h.dump(this.scene));
  assert.deepEqual([h.snapshot(this.scene), h.dumpDatabase(this.scene)], this.after);
});

// ---- SPEC-014-06 ----

Given(literal('保持日数を過ぎた実行の単位と確報比較依頼がある'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  h.addFinal(this.scene, FINAL, 'SUCCEEDED', '2026-08-29T22:00:00');
});
When(/^ハウスキープが(?:成功する|終わる)$/, function () { h.housekeep(this.scene); });
Then(literal('標準出力に削除した件数が出て、終了コード 0 で終わる'), function () {
  assertExit(this.scene, 0);
  for (const line of ['deleted_run_units=1', 'deleted_runs=1', 'deleted_final_crosscheck_requests=1']) {
    assert.ok(this.scene.result.stdoutLines.includes(line), h.dump(this.scene));
  }
});
Given(literal('成果物を削除待ちの置き場へ移したあとに処理が失敗する'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  const blue = path.join(anomaly.runDir(this.scene, RUN), 'blue');
  anomaly.write(path.join(blue, 'exitcode.txt'), '0\n');
  h.lock(this.scene, blue, 0o555);
  this.failure = new RegExp(`^error: artifact delete failed path: .*/housekeep-pending/${RUN}$`);
});
Given(literal('管理 DB の行の削除が失敗する'), function () {
  h.finished(sceneOf(this), RUN, OLD);
  h.failDelete(this.scene, RUN);
  this.failure = new RegExp(`^error: management db delete failed run_ids=${RUN}$`);
});
Then(literal('標準エラーに失敗の内容が出て、非 0 の終了コードで終わる'), function () {
  assertExit(this.scene, 6);
  assertLine(this.scene, this.failure);
});

// ---- SPEC-014-07 ----

// 続きの When / Then は select-slot-mode-and-launch-runners.steps.js(SPEC-005-06-4 と同じ文)
Given(literal('ハウスキープ設定'), function () {
  this.contractKeys = YAML.parse(fs.readFileSync(CONTRACT, 'utf8')).config_files.find((file) => file.file === 'housekeep.env').keys;
});

// 接続参照名が無い・空の、2 つの設定。どちらでも何も消えないことを見る
function withoutConnRef(world, options) {
  const scene = sceneOf(world, options);
  world.connRefs = [null, 'HOUSEKEEP_DB_CONN_REF='];
  h.addFinal(scene, FINAL, 'SUCCEEDED', '2026-08-29T22:00:00');
  return scene;
}
Given(literal('RAPID_CROSSCHECK_MODE=off で、確報クロスチェックを使う設置(確報クロスチェック worker の設定がある設置)で、ハウスキープ設定の管理 DB 接続参照名が無い・空で、保持日数を過ぎた成果物だけの実行と終端した確報比較依頼がある'), function () {
  artifactOnly(withoutConnRef(this, { mode: 'off', finalEnv: FINAL_ENV, connRef: null }), RUN, OLD);
});
Given(literal('RAPID_CROSSCHECK_MODE が off 以外で、ハウスキープ設定の管理 DB 接続参照名が無い・空'), function () {
  h.finished(withoutConnRef(this, { connRef: null }), RUN, OLD);
});
Then(literal('非 0 の終了コードで終わり、標準エラーに設定エラーの行が出て、成果物・管理 DB の行・確報比較依頼のいずれも削除されずに残る'), function () {
  const { scene } = this;
  const check = () => {
    assertExit(scene, 2);
    assert.deepEqual(scene.result.lines, ['error: option required option=HOUSEKEEP_DB_CONN_REF path: /etc/relay-gate/housekeep.env']);
    assertKept(scene, RUN);
    assert.ok(h.finalExists(scene, FINAL));
  };
  check();
  fs.writeFileSync(path.join(this.configDir, 'housekeep.env'), `${this.connRefs[1]}\n`);
  h.housekeep(scene);
  check();
});

// ---- SPEC-014-08 ----

const NOT_CONNECTED = '管理 DB に接続しない設定(RAPID_CROSSCHECK_MODE=off で、確報クロスチェック worker の設定が無い設置で、ハウスキープ設定の管理 DB 接続参照名が無い・空)で、';
const ALL_FINISHED = '起動対象のすべての slot の成果物ディレクトリに exitcode.txt または aborted.txt があり、その最も遅い更新時刻から保持日数を過ぎた実行';
Given(literal(`${NOT_CONNECTED}終端状態で completed_at から保持日数を過ぎた確報比較依頼がある`), function () {
  h.addFinal(offScene(this), FINAL, 'SUCCEEDED', '2026-08-29T22:00:00');
  h.finished(this.scene, RUN, OLD);
});
Then(literal('その確報比較依頼と管理 DB の行は残り、標準エラーに管理 DB の行を削除しない旨の warn の行が 1 行出る'), function () {
  assert.ok(h.finalExists(this.scene, FINAL));
  assertKept(this.scene, RUN);
  assert.equal(this.scene.result.lines.filter((line) => line.startsWith('warn: management db is not configured')).length, 1, h.dump(this.scene));
});
Given(literal(`${NOT_CONNECTED}execution-spec.json に記録された速報クロスチェックのモードが off でなく、${ALL_FINISHED}`), function () {
  artifactOnly(offScene(this), RUN, OLD, 'background');
});
Then(literal('その実行の単位の成果物ディレクトリは残り、標準エラーにその実行を残した旨の warn の行が出る'), function () {
  assertKept(this.scene, RUN);
  assertLine(this.scene, new RegExp(`^warn: run kept rapid crosscheck mode run_id=${RUN} mode=background$`));
});
Given(literal(`${NOT_CONNECTED}execution-spec.json に記録された速報クロスチェックのモードが off で、${ALL_FINISHED}`), function () {
  artifactOnly(offScene(this), RUN, OLD);
  h.mark(this.scene, `${RUN}.green`);
});
Given(literal(`${NOT_CONNECTED}削除の失敗が無い`), function () {
  artifactOnly(offScene(this), RUN, OLD);
  artifactOnly(this.scene, RERUN, OLD, 'foreground');
});
Then(literal('標準エラーに warn の行が出ても終了コード 0 で終わる'), function () {
  assertExit(this.scene, 0);
  assertLine(this.scene, /^warn: /);
});
