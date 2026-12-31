// tier BDD(③)step definition。UC「片付いていない異常を一覧で見る」。
// list-anomalies.sh を実プロセスとして起動し、終了コード・標準出力・標準エラーと、接続先の代わり(ssh のスタブ)の呼び出しを見る。
'use strict';
const { Given, When, Then, Before, After } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const s = require('./support/anomaly-scene');

const RUN = '20260830T113000-JOB001-3f9a1c2e';
const run = (n) => `20260830T11300${n}-JOB00${n}-0000000${n}`;
const at = (time) => new Date(`2026-08-30T${time}:00`);

Before(function () {
  this.root = fs.mkdtempSync(path.join(os.tmpdir(), 'list-anomalies-'));
  this.scene = s.create(this.root);
  s.installSsh(this.scene);
});

After(function () {
  s.cleanup(this.scene);
  fs.rmSync(this.root, { recursive: true, force: true });
});

function assertStderrLine(scene, start) {
  assert.ok(scene.result.stderr.split('\n').some((line) => line.startsWith(start)), s.dump(scene));
}

Given(/^warning の印\((\d+:\d+)\)、error の印\((\d+:\d+)\)、error の印\((\d+:\d+)\)がある$/, function (first, second, third) {
  const [warning, late, early] = [first, second, third].map(at);
  s.addMark(this.scene, `${run(1)}.green`, 'HANG_SUSPECTED_NOTIFIED\n', warning);
  s.addMark(this.scene, `${run(2)}.foreground.result-unknown`, 'NOTIFIED\n', late);
  s.addMark(this.scene, `${run(3)}.foreground.result-unknown`, 'NOTIFIED\n', early);
});

When('`list-anomalies.sh` を実行する', function () {
  this.before = s.snapshot(this.scene);
  s.list(this.scene);
});

Then('{int} 行目から 10:05 の error、10:10 の error、10:00 の warning の順に出て、終了コード {int} で終わる', function (line, status) {
  const rows = this.scene.result.lines.slice(line - 1).map((text) => text.split('\t'));
  assert.deepEqual(rows.map((row) => [row[1], row[5].slice(11, 16)]), [['error', '10:05'], ['error', '10:10'], ['warning', '10:00']]);
  assert.equal(this.scene.result.status, status);
});

Given('result-unknown の印が {int} 日前に "SETTLED exit_code=0" へ書き換わっている', function (days) {
  s.addRun(this.scene, RUN, { host: 'host-blue-01', files: s.RESULT_UNKNOWN });
  s.addMark(this.scene, `${RUN}.foreground.result-unknown`, 'SETTLED exit_code=0\n', s.hoursAgo(days * 24));
});

When('`list-anomalies.sh` を実行し、続けて `list-anomalies.sh --all` を実行する', function () {
  this.results = [[], ['--all']].map((args) => s.list(this.scene, args));
});

Then('{int} 回目にその行は無く、{int} 回目にはある', function (first, second) {
  assert.deepEqual([first, second].map((n) => this.results[n - 1].rows.map((row) => row.run_id)), [[], [RUN]]);
});

const RECORDS = {
  'pid のプロセスグループにプロセスが残っている': (scene) => ({ pid: s.startProcess(scene) }),
  'pid のプロセスグループにプロセスが無く、exitcode も無い': () => ({ pid: s.goneProcess() }),
  'exitcode が 0 である': () => ({ pid: s.goneProcess(), exitcode: '0\n' }),
  'exitcode が 255 である': () => ({ pid: s.goneProcess(), exitcode: '255\n' }),
  'pid が無い': () => ({}),
};

// 記録の言い方は RECORDS の 5 つ
Given(/^SSH 先で動かした run に result-unknown の印があり、接続先の記録は (.+) である$/, function (record) {
  // 「exitcode が 0 である」は、表の値の後に「 である」が続く
  s.addRemoteResultUnknown(this.scene, RUN, 'host-blue-01');
  s.addRemoteRecord(this.scene, RUN, RECORDS[record](this.scene));
});

Then(/^その行の process は (\S+)、exit_code は (\S+)、rerun は (\S+) で、接続先の記録、成果物、印は変わらない$/, function (process, code, rerun) {
  s.assertRow(this.scene, RUN, { process, exit_code: code, rerun });
  assert.deepEqual(s.snapshot(this.scene), this.before);
});

Given('応答しない接続先 A の run が {int} 件、つながる接続先 B の動いている run が {int} 件あり、どれも result-unknown の印がある', function (silent, alive) {
  assert.equal(alive, 1);
  s.installSsh(this.scene, { silentHosts: ['A'] });
  for (let i = 1; i <= silent; i += 1) {
    s.addRemoteResultUnknown(this.scene, run(i), 'A');
  }
  s.addRemoteResultUnknown(this.scene, RUN, 'B');
  s.addRemoteRecord(this.scene, RUN, { pid: s.startProcess(this.scene) });
});

Then('ssh の起動は A と B に {int} 回ずつで、{int} 秒ほどで終わり、A の {int} 行の process と exit_code は unknown、B の行は running である', function (calls, seconds, rows) {
  const hosts = s.sshCalls(this.scene).map((args) => args.at(-2)).sort();
  assert.deepEqual(hosts, ['A', 'B'].flatMap((host) => Array(calls).fill(`batch@${host}`)));
  assert.ok(this.scene.result.elapsedMs < (seconds + 3) * 1000, s.dump(this.scene));
  for (let i = 1; i <= rows; i += 1) {
    s.assertRow(this.scene, run(i), { process: 'unknown', exit_code: 'unknown' });
  }
  s.assertRow(this.scene, RUN, { process: 'running', exit_code: '-' });
});

Then('stderr に "warn: process not confirmed host=A" で始まる行が {int} 行出て、終了コードは {int} である', function (count, status) {
  const lines = this.scene.result.stderr.split('\n').filter((line) => line.startsWith('warn: process not confirmed host=A'));
  assert.deepEqual(lines, Array(count).fill('warn: process not confirmed host=A reason=limit'));
  assert.equal(this.scene.result.status, status);
});

Given('green の background-exec-error の印があり、その role に outcome.txt は無く、exitcode.txt が {int} である', function (code) {
  s.addRun(this.scene, RUN, { role: 'green', mode: 'background', host: 'host-green-01', files: { 'exitcode.txt': `${code}\n` } });
  s.addMark(this.scene, `${RUN}.green`, 'EXEC_ERROR_NOTIFIED\n');
});

Then('その行の process は stopped、exit_code は {int} で、ssh は起動されない', function (code) {
  s.assertRow(this.scene, RUN, { kind: 'background-exec-error', process: 'stopped', exit_code: String(code) });
  assert.deepEqual(s.sshCalls(this.scene), []);
});

Given('compare-missing の印がある', function () {
  s.addMark(this.scene, `${RUN}.run.compare-missing`, 'NOTIFIED\n');
});

Then('その行の process と exit_code は "-" である', function () {
  s.assertRow(this.scene, RUN, { kind: 'compare-missing', process: '-', exit_code: '-' });
});

Given('RAPID_CROSSCHECK_MODE=background で、HANG_DB_CONN_REF の接続先が止まっている', function () {
  this.scene.env = { RAPID_CROSSCHECK_MODE: 'background', HANG_DB_CONN_REF: 'stopped-db' };
  s.addMark(this.scene, 'management-db', 'NOTIFIED\n');
  s.write(path.join(this.scene.binDir, 'psql'), `#!/bin/sh\n: >'${this.root}/psql-called'\nexit 2\n`);
  fs.chmodSync(path.join(this.scene.binDir, 'psql'), 0o755);
});

Then('終了コード {int} で終わり、psql は起動されない', function (status) {
  assert.equal(this.scene.result.status, status, s.dump(this.scene));
  assert.deepEqual(this.scene.result.rows.map((row) => row.kind), ['management-db-unavailable']);
  assert.ok(!fs.existsSync(path.join(this.root, 'psql-called')));
});

When('`list-anomalies.sh --limit {int}` を実行する', function (limit) {
  s.list(this.scene, ['--limit', String(limit)]);
});

Then(/^終了コード (\d) で stderr に "(error: invalid value option=--limit [^"]*)" が出る$/, function (status, text) {
  assert.equal(this.scene.result.status, Number(status));
  assertStderrLine(this.scene, text);
});

Given('RELAY_GATE_ARTIFACT_ROOT が存在しない', function () {
  this.scene.env = { RELAY_GATE_ARTIFACT_ROOT: path.join(this.root, 'missing') };
});

Then('終了コード {int} で stderr に {string} で始まる行が出る', function (status, text) {
  assert.equal(this.scene.result.status, status);
  assertStderrLine(this.scene, text);
});
