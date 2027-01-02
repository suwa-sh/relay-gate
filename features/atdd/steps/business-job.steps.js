// ATDD(①)step definition。運用モードの切り替え・標準の slot runner・応答の中継・適用側との分担・管理 DB の権限。
//   SPEC-001-03-1〜3 / SPEC-001-04-4〜7 / SPEC-002-01-3 / SPEC-002-02-1〜3 / SPEC-004-01-2 / SPEC-011-05-1・2 / SPEC-013-01-1〜4 / SPEC-014-07-1・2
// 業務ジョブは本物の relay-gate.sh・標準の slot runner・速報クロスチェック・見回りで通しで動かす(features/uc/steps/support/business-job.js)。
// SSH の接続先は ssh のスタブ。管理 DB の権限は、利用者向けの手順(docs/guide/rapid-crosscheck.md)にある SQL をそのまま流して確かめる。
// World と Before / After は configure-feature-flags.steps.js のもの、後始末(h.cleanup)は select-slot-mode-and-launch-runners.steps.js のものを使う。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const YAML = require('yaml');
const h = require('../../uc/steps/support/facade-harness');
const live = require('../../uc/steps/support/live-run');
const crosscheck = require('../../uc/steps/support/crosscheck-run');
const job = require('../../uc/steps/support/business-job');
const pg = require('../../../facade/features/steps/support/temp-postgres');
const verification = require('../../../facade/features/steps/support/verification');
const p = require('../../../ops/features/steps/support/patrol-scene');
const housekeep = require('../../../ops/features/steps/support/housekeep-scene');
const c = require('../../../rapid-crosscheck/features/steps/support/crosscheck-scene');

const { literal } = h;
const LONG = { timeout: 60000 };
const CONTRACT = path.join(h.REPO_ROOT, 'docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml');
const RDRA = path.join(h.REPO_ROOT, 'docs/rdra/latest');
const DB_GUIDE = path.join(h.REPO_ROOT, 'docs/guide/rapid-crosscheck.md');

const BLUE_RESULT = { status: 3, stdout: 'blue out\n', stderr: 'blue err\n' };
const BLUE = ['echo "blue out"', 'echo "blue err" >&2', 'exit 3'];
const GREEN_RESULT = { status: 4, stdout: 'green out\n', stderr: 'green err\n' };
const GREEN = ['echo "green out"', 'echo "green err" >&2', 'exit 4'];
const BLUE_ONLY = 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off';

function runJob() {
  job.run(this);
}

function assertRelayedBytes(world, role) {
  const dir = job.roleDir(world, role);
  for (const [channel, file] of [['stdout', 'stdout.log'], ['stderr', 'stderr.log']]) {
    assert.deepEqual(world.resultRaw[channel], fs.readFileSync(path.join(dir, file)));
  }
  assert.equal(fs.readFileSync(path.join(dir, 'exitcode.txt'), 'utf8'), `${world.result.status}\n`);
}

const psqlLogSize = (world) => fs.existsSync(world.psqlLog) ? fs.statSync(world.psqlLog).size : 0;

// ---- 運用モード(SPEC-001-03) ----

Given(literal('並行稼働モードの設定'), function () {
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: BLUE, green: GREEN });
});

Given(literal('新実装の単独本番モードの設定'), function () {
  crosscheck.prepare(this, { flags: job.GREEN_ONLY, blue: BLUE, green: GREEN });
  // off のときは速報の runner も worker も起動しないことを確認する。
  this.rapidWorker = this.sandbox(`${h.SPEC_HOME}/rapid-crosscheck-worker.sh`);
  this.flags.RAPID_CROSSCHECK_WORKER = this.rapidWorker;
  h.writeExecutable(this.rapidWorker, '#!/usr/bin/env bash\ntouch "$0.invoked"\n');
});

When(literal('ジョブを実行する'), LONG, runJob);

Then(literal('blue の結果がジョブスケジューラへ返る'), function () {
  assert.deepEqual(this.result, BLUE_RESULT);
  assert.equal(live.starts(this, 'green').length, 1);
  assertRelayedBytes(this, 'blue');
  assert.notDeepEqual(this.resultRaw.stdout, fs.readFileSync(path.join(job.roleDir(this, 'green'), 'stdout.log')));
});

Then(literal('green の結果がジョブスケジューラへ返り、速報クロスチェックは動作しない'), function () {
  assert.deepEqual(this.result, GREEN_RESULT);
  assertRelayedBytes(this, 'green');
  assert.deepEqual(live.starts(this, 'blue'), []);
  assert.ok(!fs.existsSync(job.roleDir(this, 'blue')));
  assert.equal(crosscheck.notice(this, 'green'), null);
  assert.ok(!fs.readdirSync(path.dirname(this.notice)).some((name) => name.startsWith(`${path.basename(this.notice)}.call.`)));
  assert.ok(!fs.existsSync(`${this.rapidWorker}.invoked`));
  assert.equal(this.db, undefined);
  assert.ok(!h.psqlCalled(this));
});

function runInMode(world) {
  const args = [...world.jobDefinition];
  const response = job.run(world, args);
  const foreground = world.flags.BLUE_MODE === 'foreground' ? 'blue' : 'green';
  assertRelayedBytes(world, foreground);
  return { args, response, runId: world.runId };
}

Given(literal('ジョブスケジューラのジョブ定義を変更しない'), LONG, function () {
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: BLUE, green: GREEN });
  this.jobDefinition = ['JOB001', '20260830'];
  this.modeRuns = [runInMode(this)];
  this.modeFlagsBefore = { ...this.flags };
  this.filesBefore = { ...job.shippedScripts(), ...job.configFiles(this) };
});

When(literal('feature flag だけを変更する'), LONG, function () {
  job.switchMode(this, job.GREEN_ONLY);
  this.changedFlags = Object.keys(this.flags).filter((key) => this.flags[key] !== this.modeFlagsBefore[key]).sort();
  const logSize = psqlLogSize(this);
  this.modeRuns.push(runInMode(this));
  assert.equal(psqlLogSize(this), logSize, 'RDB client must not be called in the single mode');
  assert.ok(!fs.existsSync(job.roleDir(this, 'blue')));
  job.switchMode(this, job.PARALLEL);
  this.modeRuns.push(runInMode(this));
});

Then(literal('並行稼働と単独本番を切り替えられる'), function () {
  const [first, , last] = this.modeRuns;
  assert.deepEqual(this.modeRuns.map(({ response }) => response), [BLUE_RESULT, GREEN_RESULT, BLUE_RESULT]);
  assert.deepEqual(this.modeRuns.map(({ args }) => args), [first.args, first.args, first.args]);
  assert.deepEqual(this.changedFlags, ['BLUE_MODE', 'GREEN_MODE', 'RAPID_CROSSCHECK_MODE']);
  assert.ok(fs.existsSync(path.join(this.artifactRoot, 'facade', first.runId, 'green', 'exitcode.txt')));
  assert.deepEqual(h.dbRows(this, 'SELECT run_id, status FROM parallel_runs ORDER BY run_id'),
    [first.runId, last.runId].sort().map((id) => `${id}|COMPLETED`));
  assert.deepEqual([live.starts(this, 'blue').length, live.starts(this, 'green').length], [2, 3]);
  const after = { ...job.shippedScripts(), ...job.configFiles(this) };
  assert.deepEqual(Object.keys(after).filter((file) => after[file] !== this.filesBefore[file] && path.basename(file) !== 'feature-flag.env'), []);
});

// ---- 標準の slot runner(SPEC-001-04-4〜6) ----

const REMOTE = { host: 'host-green-01', user: 'batch' };

function standardGreen(world, remote) {
  crosscheck.prepare(world, { flags: job.GREEN_ONLY });
  live.writeImpl(world, 'green', ['echo "args=$*"', 'echo note >&2', 'exit 4'], remote);
  if (remote) {
    h.installSsh(world, 'remote');
  }
}

Given(literal('標準の slot runner を割り当てた slot で、slot ジョブマップの JOB_ID の行の host と user が両方空である'), function () {
  standardGreen(this, null);
  const map = path.join(this.configDir, 'green-job-map.csv');
  const [header, row] = fs.readFileSync(map, 'utf8').split('\n');
  fs.writeFileSync(map, `host,user,${header}\n,,${row}\n`);
});

Given(literal('標準の slot runner を割り当てた slot で、slot ジョブマップの JOB_ID の行に host と user がある'), function () {
  standardGreen(this, REMOTE);
});

When(literal('facade がその slot を起動する'), LONG, function () {
  job.run(this, ['JOB001', '20260830']);
});

function assertGreenFiles(world) {
  assert.deepEqual(job.files(world, 'green'), { 'stdout.log': 'args=20260830\n', 'stderr.log': 'note\n', 'exitcode.txt': '4\n' });
  assert.equal(live.starts(world, 'green').length, 1);
}

const savedSlot = (world, role) => JSON.parse(fs.readFileSync(path.join(world.artifactRoot, 'facade', world.runId, 'execution-spec.json'), 'utf8')).slots[role];

Then(literal('ジョブマップの script が facade と同じホストでローカル実行され、その slot の成果物ディレクトリに stdout.log / stderr.log / exitcode.txt が揃い、execution-spec.json に解決した実行先が記録される'), function () {
  assertGreenFiles(this);
  assert.deepEqual(h.allSshCalls(this), []);
  const saved = savedSlot(this, 'green');
  const script = live.implOf(this, 'green');
  assert.deepEqual([saved.host, saved.user, saved.script, saved.work_dir], [null, null, script, path.dirname(script)]);
});

function assertRemote(world) {
  const calls = h.sshCalls(world);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].at(-2), `${REMOTE.user}@${REMOTE.host}`);
}

Then(literal('ジョブマップの script がその host でその user として SSH で実行され、その slot の成果物ディレクトリに stdout.log / stderr.log / exitcode.txt が揃う'), function () {
  assertRemote(this);
  assertGreenFiles(this);
});

Given(literal('ローカル実行と SSH 実行だけで足りる適用'), function () {
  crosscheck.prepare(this, { flags: job.PARALLEL_WITHOUT_DB, blue: BLUE });
  live.writeImpl(this, 'green', GREEN, REMOTE);
  h.installSsh(this, 'remote');
});

When(literal('BLUE_RUNNER と GREEN_RUNNER に標準の slot runner を割り当てて並行稼働を構成する'), LONG, runJob);

Then(literal('利用者が用意するものは feature flag と slot ジョブマップ(と実行先の実装)だけで、runner のスクリプトを書かずに blue と green の実装が起動される'), function () {
  assert.deepEqual(fs.readdirSync(this.configDir).sort(), ['blue-job-map.csv', 'feature-flag.env', 'green-job-map.csv']);
  const standard = path.join(h.FACADE_HOME, 'runners/standard-runner.sh');
  assert.deepEqual([this.flags.BLUE_RUNNER, this.flags.GREEN_RUNNER], [standard, standard]);
  assert.deepEqual(this.result, BLUE_RESULT);
  assert.equal(job.files(this, 'green')['stdout.log'], GREEN_RESULT.stdout);
  assertRemote(this);
});

// ---- 自作の runner(SPEC-001-04-7) ----

Given(literal('標準の slot runner が扱わない起動方式・プロトコルで動く実装'), function () {
  crosscheck.prepare(this, { flags: job.PARALLEL_WITHOUT_DB, blue: BLUE, green: GREEN });
  this.scriptsBefore = job.shippedScripts();
});

When(literal('利用者が共通ライブラリを使って runner の外部 IF を満たす runner を自作し、BLUE_RUNNER または GREEN_RUNNER に割り当てる'), LONG, function () {
  this.custom = job.writeCustomRunner(this, 'site-runner.sh');
  this.flags.GREEN_RUNNER = this.custom;
  job.run(this);
});

Then(literal('facade を変更せずにその runner が起動され、その slot の成果物ディレクトリに stdout.log / stderr.log / exitcode.txt が揃う'), function () {
  assert.deepEqual(job.shippedScripts(), this.scriptsBefore);
  assert.deepEqual(h.invocations(this.custom), ['green']);
  assert.deepEqual(job.files(this, 'green'), { 'stdout.log': GREEN_RESULT.stdout, 'stderr.log': GREEN_RESULT.stderr, 'exitcode.txt': '4\n' });
  assert.equal(savedSlot(this, 'green').script, live.implOf(this, 'green'));
  assert.deepEqual(this.result, BLUE_RESULT);
});

// ---- 検証側の不備と、応答の中継(SPEC-002-01-3、SPEC-002-02) ----

// 起動は「並行稼働モードで facade を起動する」(select-slot-mode-and-launch-runners.steps.js)
Given(literal('green の runner の実体が無い'), function () {
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: BLUE });
  this.flags.GREEN_RUNNER = this.sandbox('/opt/site/missing-runner.sh');
});

Then(literal('blue の結果がそのまま返り、green を起動できなかったことが異常の一覧に残る'), LONG, function () {
  assert.deepEqual(this.result, BLUE_RESULT);
  assert.deepEqual(live.starts(this, 'green'), []);
  job.patrol(this);
  assert.deepEqual(job.anomalies(this).map((row) => [row.run_id, row.role, row.kind]), [[this.runId, 'green', 'verification-not-started']], p.dump(this.scene));
});

Given(literal('foreground slot が終了し 3 ファイルが揃った'), function () {
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: ["printf 'line1\\nline2'", 'printf "warn" >&2', 'exit 3'] });
});

When(literal('facade が応答する'), LONG, function () {
  job.run(this);
  assert.deepEqual(this.result, { status: 3, stdout: 'line1\nline2', stderr: 'warn' });
  assertRelayedBytes(this, 'blue');
  job.switchMode(this, BLUE_ONLY);
  live.writeImpl(this, 'blue', ["printf 'line1\\nline2'", 'echo "warn: skipped 2 rows" >&2', 'exit 7']);
  job.run(this);
});

Then(literal('stdout.log が標準出力、stderr.log が標準エラー、exitcode.txt の値が終了コードとしてジョブスケジューラへ返る'), function () {
  assert.deepEqual(this.result, { status: 7, stdout: 'line1\nline2', stderr: 'warn: skipped 2 rows\n' });
  assertRelayedBytes(this, 'blue');
});

// green の異常終了、比較の差分、完了通知の送信失敗を実際に起こす。
Given(literal('速報クロスチェックが失敗した'), LONG, async function () {
  const blue = ['echo "blue out"', 'echo "blue err" >&2', 'exit 0'];
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: [live.WAIT_FOR_GO, ...blue], green: ['exit 1'] });

  // green の完了通知で失敗が DB に確定するまで、blue の実装を待たせる。
  const pending = h.startRelayGate(this, ['JOB001']);
  const stdout = [];
  const stderr = [];
  pending.child.stdout.on('data', (chunk) => stdout.push(chunk));
  pending.child.stderr.on('data', (chunk) => stderr.push(chunk));
  live.waitStarted(this, 'blue');
  [this.runId] = live.runIds(this);
  live.waitUntil(() => crosscheck.row(this, 'rapid_runs')?.completion_status === 'ANY_FAILED', 'rapid failure before the foreground response');
  assert.ok(!fs.existsSync(path.join(job.roleDir(this, 'blue'), 'exitcode.txt')));
  assert.equal(job.files(this, 'green')['exitcode.txt'], '1\n');
  live.letFinish(this, 'blue');

  this.result = await pending.done;
  this.resultRaw = { stdout: Buffer.concat(stdout), stderr: Buffer.concat(stderr) };
  this.responses = [this.result];
  assertRelayedBytes(this, 'blue');
  crosscheck.settle(this);

  live.writeImpl(this, 'blue', blue);
  live.writeImpl(this, 'green', ['exit 0']);
  this.responses.push(job.run(this));
  assertRelayedBytes(this, 'blue');
  const request = job.compare(this, { exit: 3, stdout: 'diff found\n' });
  assert.deepEqual([request.status, request.exit_code], ['FAILED', 3]);
  h.writeExecutable(this.notice, '#!/usr/bin/env bash\necho broken\necho broken >&2\nexit 6\n');
  this.responses.push(job.run(this));
});

When(literal('foreground の結果を確認する'), function () {
  assertRelayedBytes(this, 'blue');
});

Then(literal('ジョブスケジューラへの応答は変わらない'), function () {
  const expected = { status: 0, stdout: 'blue out\n', stderr: 'blue err\n' };
  assert.deepEqual(this.responses, [expected, expected, expected]);
});

Given(literal('facade が応答した'), LONG, function () {
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: BLUE });
  this.responses = [];
  for (const mode of [job.PARALLEL, BLUE_ONLY]) {
    job.switchMode(this, mode);
    this.responses.push(job.run(this));
    assertRelayedBytes(this, 'blue');
    const startedAt = fs.readFileSync(path.join(job.roleDir(this, 'blue'), 'started-at.txt'), 'utf8').trim();
    for (const text of [this.result.stdout, this.result.stderr]) {
      for (const stamp of [startedAt, this.runId, this.runId.split('-')[0]]) {
        assert.ok(stamp.length > 0 && !text.includes(stamp), `response must not carry a timestamp (${stamp})`);
      }
    }
  }
});

When(literal('ジョブスケジューラ応答の内容を確認する'), function () {
  this.response = this.responses;
});

// 応答は実装の出力と終了コードだけで、relay-gate が足した文字(時刻を含む)は無い
Then(literal('標準出力・標準エラー・終了コードだけで応答時刻を持たず、実行日時の履歴はジョブスケジューラが保持する'), function () {
  assert.deepEqual(this.response, [BLUE_RESULT, BLUE_RESULT]);
});

// ---- 設定の持ち方(SPEC-004-01-2) ----

// 「relay-gate の設定ファイル一式」は define-slot-job-maps などの step ファイルにあるものを使う
When(literal('比較対象(テーブル・ファイル)の一覧やジョブ ID ごとの比較定義を探す'), function () {
  this.configKeys = YAML.parse(fs.readFileSync(CONTRACT, 'utf8')).config_files
    .flatMap((file) => (Array.isArray(file.keys) ? file.keys : []).map((key) => [file.file, typeof key === 'string' ? key : key.name || key.key]));
  assert.ok(this.configKeys.length > 20 && this.configKeys.every(([, name]) => typeof name === 'string'), JSON.stringify(this.configKeys));
});

Then(literal('存在せず、クロスチェックに関する設定は速報・確報の比較ツール起動コマンド各 1 行だけである'), function () {
  assert.deepEqual(this.configKeys.filter(([, name]) => /COMPARE/.test(name)), [['final-crosscheck.env', 'FINAL_COMPARE_COMMAND'], ['rapid-crosscheck.env', 'RAPID_COMPARE_COMMAND']]);
  assert.deepEqual(this.configKeys.filter(([, name]) => /TABLE|TARGET|CATALOG|DEFINITION|CROSSCHECK_JOB_MAP/i.test(name)), []);
});

// ---- 外部システムの扱い(SPEC-011-05) ----

Given(literal('RDRA の外部システム一覧'), function () {
  const [header, ...rows] = fs.readFileSync(path.join(RDRA, '外部システム.tsv'), 'utf8').trim().split('\n').map((line) => line.split('\t'));
  this.externalSystems = rows.map((row) => row[header.indexOf('外部システム')]);
});

When(literal('管理 DB(RDB)を探す'), function () {
  this.found = this.externalSystems.filter((name) => /管理 ?DB|RDB|PostgreSQL|ジョブキュー/.test(name));
});

Then(literal('外部システムには含まれず、システム概要に relay-gate 内部のジョブキュー兼管理 DB として記載されている'), function () {
  assert.deepEqual(this.found, []);
  const { system_overview: overview } = JSON.parse(fs.readFileSync(path.join(RDRA, 'システム概要.json'), 'utf8'));
  assert.match(overview, /relay-gate 内部のデータストアである RDB\(ジョブキュー兼管理 DB。外部システムではなく/);
});

When(literal('リモート実行ホスト(SSH)を探す'), function () {
  this.found = this.externalSystems.filter((name) => name === 'リモート実行ホスト(SSH)');
});

Then(literal('外部システムとして残っている'), function () {
  assert.equal(this.found.length, 1);
});

// ---- 新しい案件への適用(SPEC-013-01) ----

function newCase() {
  crosscheck.prepare(this, { flags: job.PARALLEL });
  this.scriptsBefore = job.shippedScripts();
}

for (const text of ['新しい案件に適用する', 'ローカル実行と SSH 実行だけで足りる新しい案件に適用する', '標準の slot runner が扱わない起動方式・プロトコルを持つ新しい案件に適用する']) {
  Given(literal(text), newCase);
}

// 案件の実装・ジョブマップ・比較ツールで 1 回動かし、比較まで終える
function apply(world, { remote = null, runner = null } = {}) {
  live.writeImpl(world, 'blue', ['echo old', 'exit 0']);
  live.writeImpl(world, 'green', ['echo new', 'exit 0'], remote);
  if (remote) {
    h.installSsh(world, 'remote');
  }
  if (runner) {
    world.custom = job.writeCustomRunner(world, runner);
    world.flags.GREEN_RUNNER = world.custom;
  }
  job.run(world);
  assert.deepEqual(world.result, { status: 0, stdout: 'old\n', stderr: '' });
  assert.equal(job.files(world, 'green')['stdout.log'], 'new\n');
  assert.equal(job.compare(world).status, 'SUCCEEDED');
  job.patrol(world);
  assert.deepEqual(world.scene.patrol.alerts, []);
}

function assertScriptsUnchanged() {
  const names = Object.keys(this.scriptsBefore).map((file) => path.basename(file));
  for (const name of ['facade.sh', 'standard-runner.sh', 'rapid-crosscheck-runner.sh', 'rapid-crosscheck-worker.sh', 'final-crosscheck-runner.sh', 'final-crosscheck-worker.sh',
    'hang-detector.sh', 'background-rerun.sh', 'abort-blue.sh', 'abort-green.sh', 'abort-rapid-crosscheck.sh', 'abort-final-crosscheck.sh']) {
    assert.ok(names.includes(name), name);
  }
  assert.deepEqual(job.shippedScripts(), this.scriptsBefore);
}

When(literal('runner・ジョブマップ・比較ツール起動コマンドだけを差し替える'), LONG, function () {
  apply(this, { runner: 'new-case-runner.sh' });
});

When(literal('標準の slot runner を割り当て、feature flag・slot ジョブマップ・比較ツール起動コマンドだけを用意する'), LONG, function () {
  apply(this, { remote: REMOTE });
  assertRemote(this);
  assert.deepEqual(fs.readdirSync(this.configDir).sort(), ['blue-job-map.csv', 'feature-flag.env', 'green-job-map.csv', 'hang-detector.env', 'rapid-crosscheck.env']);
});

When(literal('適用側が自作した runner を割り当てる'), LONG, function () {
  apply(this, { runner: 'site-runner.sh' });
  assert.deepEqual(h.invocations(this.custom), ['green']);
});

Then(literal('facade・クロスチェック runner / worker・ハング検知・リラン・中止のスクリプトは変更不要である'), assertScriptsUnchanged);
Then(literal('runner を含む relay-gate のスクリプトは、変更も自作も不要である'), assertScriptsUnchanged);
Then(literal('facade・クロスチェック runner / worker・ハング検知・リラン・中止のスクリプトと標準の slot runner は変更不要である'), assertScriptsUnchanged);

// 比較ツールは、自分の定義ファイルに並ぶ対象を比べる(relay-gate は、その中身も場所も知らない)
Given(literal('比較対象のテーブル・ファイルを追加した'), LONG, function () {
  crosscheck.prepare(this, { flags: job.PARALLEL });
  const definition = this.sandbox('/opt/compare/targets.txt');
  this.compareTool = c.writeTool(c.create(this.root), 'compare.sh', { before: [`while read -r target; do echo "compared $target"; done <'${definition}'`] });
  fs.writeFileSync(definition, 'orders\n');
  job.setCompareTool(this, this.compareTool);
  job.run(this);
  assert.equal(job.work(this).stdout, 'compared orders\n');
  this.configBefore = job.configFiles(this);
  fs.appendFileSync(definition, 'daily_report.csv\n');
});

When(literal('relay-gate 側の作業を確認する'), LONG, function () {
  job.run(this);
  this.request = job.work(this);
  this.configAfter = job.configFiles(this);
});

Then(literal('relay-gate の設定変更は不要で、比較ツール側の定義変更だけで済む'), function () {
  assert.deepEqual([this.request.status, this.request.stdout], ['SUCCEEDED', 'compared orders\ncompared daily_report.csv\n']);
  assert.deepEqual(this.configAfter, this.configBefore);
});

// ---- 管理 DB の権限(SPEC-014-07-1・2) ----

const TABLES = ['final_crosscheck_requests', 'monitor_records', 'parallel_runs', 'rapid_crosscheck_requests', 'rapid_runs', 'slot_executions'];

// 利用者向けの手順にある SQL を、そのまま流す。ロールは DB をまたいで残るため、もうあるものは作らない
function applyRoles(db) {
  const [, sql] = fs.readFileSync(DB_GUIDE, 'utf8').match(/```sql\n([\s\S]*?)```/);
  const existing = pg.query(db, 'SELECT rolname FROM pg_roles');
  const lines = sql.split('\n').filter((line) => !existing.some((role) => line === `CREATE ROLE ${role} LOGIN;`));
  pg.query(db, lines.join('\n'));
}

function privileges(db, role) {
  return pg.query(db, `SELECT table_name, string_agg(privilege_type, ',' ORDER BY privilege_type) FROM information_schema.role_table_grants
    WHERE grantee = '${role}' GROUP BY table_name ORDER BY table_name`);
}

Given(literal('構築済みの管理 DB'), function () {
  crosscheck.prepare(this, { flags: job.PARALLEL });
  applyRoles(this.db);
});

When(literal('ハウスキープ専用の DB ロールの権限を確認する'), function () {
  this.granted = privileges(this.db, 'housekeep_del');
});

Then(literal(`対象 6 テーブル(parallel_runs / slot_executions / rapid_runs / rapid_crosscheck_requests / final_crosscheck_requests / monitor_records)の SELECT と DELETE だけを持つ`), LONG, function () {
  assert.deepEqual(this.granted, TABLES.map((table) => `${table}|DELETE,SELECT`));
  // この権限だけで、古い記録を消せること
  const runId = '20260801T113000-JOB001-3f9a1c2e';
  this.scene = Object.assign(housekeep.create(path.join(this.root, 'housekeep')), { mode: 'background', connRef: `HOUSEKEEP_DB_CONN_REF=${housekeep.CONN_REF}` });
  housekeep.database(this.scene, this.db);
  housekeep.finished(this.scene, runId, '2026-08-01T12:00:00');
  housekeep.housekeep(this.scene);
  assert.equal(this.scene.result.status, 0, housekeep.dump(this.scene));
  assert.ok(housekeep.rowCounts(this.scene, runId).every((line) => line.endsWith('|0')), housekeep.dump(this.scene));
});

When(literal('業務用接続ロールの権限を確認する'), function () {
  this.granted = privileges(this.db, 'app_rw');
});

Then(literal('どのテーブルにも DELETE 権限を持たない'), LONG, function () {
  assert.deepEqual(this.granted, TABLES.map((table) => `${table}|INSERT,SELECT,UPDATE`));
  // この権限だけで、業務ジョブの登録・比較・見回りが動くこと(状態の履歴の表は、テストの観測用)
  pg.query(this.db, 'GRANT ALL ON test_parallel_run_status_history, test_parallel_run_status_history_seq_seq TO app_rw');
  this.db = { ...this.db, user: 'app_rw' };
  pg.writeServiceFile(this.pgServiceFile, h.CONN_REF, this.db);
  job.run(this);
  assert.equal(job.compare(this).status, 'SUCCEEDED');
  assert.deepEqual(verification.statusHistory(this.db, this.runId), ['STARTED', 'RUNNING', 'COMPLETED']);
  job.patrol(this);
  assert.deepEqual([this.scene.patrol.status, this.scene.patrol.lines], [0, []], p.dump(this.scene));
  assert.ok(p.monitorRecord(this.scene, this.runId, 'green'));
  assert.ok(pg.connections(this.db, 'app_rw').length > 0);
});
