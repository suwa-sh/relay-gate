// UC BDD(②)step definition。UC「業務ジョブの実行結果を確認する」(uc_id=052abe8b)と「切り替えた運用モードで業務ジョブを実行する」(uc_id=15a5e2db)。
// 業務ジョブは本物の relay-gate.sh から動かし、運用者は返った応答・実行ログ・成果物・異常の一覧だけを見る。
// 仕様の例示の run_id は、実際に発行された run_id に読み替える。World と Before / After は configure-feature-flags.steps.js のもの、
// 後始末(h.cleanup)は select-slot-mode-and-launch-runners.steps.js のものを使う。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const h = require('./support/facade-harness');
const live = require('./support/live-run');
const crosscheck = require('./support/crosscheck-run');
const container = require('./support/container-run');
const patrolRun = require('./support/patrol-run');
const job = require('./support/business-job');
const p = require('../../../ops/features/steps/support/patrol-scene');

const { literal } = h;
const LONG = { timeout: 60000 };
const RUN = '20260830T113000-JOB001-3f9a1c2e';

function run() {
  job.run(this);
}

// ---- 運用者が見る実行結果 ----

Given(literal('blue の実装は stdout "blue ok" 終了コード 0、green の実装は stdout "green ok" 終了コード 0 で終了する'), function () {
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: job.BLUE_OK, green: job.GREEN_OK });
});

Given(literal('feature flag に BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off がある'), function () {
  this.modeText = job.GREEN_ONLY;
});

Given(literal('green の実装は stdout "green ok" 終了コード 0 で終了する'), function () {
  crosscheck.prepare(this, { flags: this.modeText, green: job.GREEN_OK });
});

When(literal('ジョブスケジューラが relay-gate.sh JOB001 を実行し、運用者が実行履歴を確認する'), LONG, run);

Then(literal('標準出力は "blue ok" であり "green ok" を含まない'), function () {
  assert.equal(this.result.stdout, 'blue ok');
  assert.equal(job.files(this, 'green')['stdout.log'], 'green ok');
});

Then(literal('標準出力は "green ok" で終了コードは 0 であり、並行稼働時と同じ 3 チャネルだけで判定できる'), function () {
  assert.deepEqual(this.result, { status: 0, stdout: 'green ok', stderr: '' });
});

Given(literal('blue(foreground)の実装は終了コード 4、stderr "error: input file missing" で終了する'), function () {
  crosscheck.prepare(this, { flags: job.PARALLEL_WITHOUT_DB, blue: ['printf "error: input file missing" >&2', 'exit 4'] });
});

// 結果が前提の step で決まっている Scenario では、そのときの応答を見る
When(literal('運用者が実行履歴を確認する'), LONG, function () {
  if (!this.result) {
    job.run(this);
  }
});

Then(literal('終了コードは 4、標準エラーは "error: input file missing" である'), function () {
  assert.deepEqual([this.result.status, this.result.stderr], [4, 'error: input file missing']);
});

Given(literal(`relay-gate.sh JOB001 が run_id=${RUN} で実行された`), LONG, function () {
  crosscheck.prepare(this, { flags: job.PARALLEL_WITHOUT_DB, blue: job.BLUE_OK, green: job.GREEN_OK });
  job.run(this);
});

When(literal('運用者が RELAY_GATE_LOG_DIR/facade.sh.log を run_id で grep する'), function () {
  this.lines = job.loggedLines(this);
});

Then(literal('"slot started slot=green mode=background" と "slot started slot=blue mode=foreground" と "relay finished" の行が得られる'), function () {
  for (const text of ['slot started slot=green mode=background', 'slot started slot=blue mode=foreground', 'relay finished']) {
    assert.equal(this.lines.filter((line) => line.includes(text)).length, 1, `${text}\n${this.lines.join('\n')}`);
  }
});

Then(literal(`facade/${RUN}/green/ に background の 3 ファイルがある`), function () {
  assert.deepEqual(job.files(this, 'green'), { 'stdout.log': 'green ok', 'stderr.log': '', 'exitcode.txt': '0\n' });
});

Given(literal('並行稼働モードで blue は終了コード 0、速報比較依頼は FAILED(exit_code=3)になった'), LONG, function () {
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: job.BLUE_OK, green: job.GREEN_OK });
  job.run(this);
  const request = job.compare(this, { exit: 3, stdout: 'diff found\n', stderr: 'compare warning\n' });
  assert.deepEqual([request.status, request.exit_code], ['FAILED', 3]);
});

Then(literal('終了コードは 0 であり、標準出力・標準エラーに速報の結果は含まれない'), function () {
  assert.deepEqual(this.result, { status: 0, stdout: 'blue ok', stderr: '' });
  job.assertRelayed(this, 'blue');
});

Then(literal('速報の結果は rapid-crosscheck-result.sh --run-id <run_id> で別途参照する'), function () {
  const shown = crosscheck.command(this, 'rapid-crosscheck-result.sh', ['--run-id', this.runId, '--show-output']);
  assert.ok(shown.stdout.includes('FAILED') && shown.stdout.includes('diff found'), shown.stdout + shown.stderr);
});

Given(literal('並行稼働モードで blue は終了コード 0、green(background)は終了コード 1 で終了した'), LONG, function () {
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: job.BLUE_OK, green: ['exit 1'] });
  job.run(this);
});

Then(literal('次のハング検知ジョブ(hang-detector.sh)は、標準エラーに "alert: level=warning kind=background-exec-error" で始まる行を出し、既定では終了コード 3 で終わる'), LONG, function () {
  job.patrol(this);
  assert.equal(this.scene.patrol.alerts.length, 1, p.dump(this.scene));
  assert.ok(this.scene.patrol.alerts[0].startsWith('alert: level=warning kind=background-exec-error '));
  assert.equal(this.scene.patrol.status, 3);
});

function assertListed() {
  assert.deepEqual(job.anomalies(this).map((row) => [row.run_id, row.kind]), [[this.runId, 'background-exec-error']]);
}

Then(literal('list-anomalies.sh の一覧に、その run_id の kind=background-exec-error の行が残る'), assertListed);
Then(literal('list-anomalies.sh の一覧に、その run_id の行が残る'), assertListed);

Given(literal('blue(foreground)の実行が結果不明で終わった'), LONG, async function () {
  live.startRemoteBlue(h, this, crosscheck.HOLD);
  await live.cutRemote(h, this);
  this.result = this.firstResult;
});

When(literal('運用者が実行履歴の標準エラーの最後の行を読む'), function () {
  this.lastLine = this.result.stderr.trimEnd().split('\n').at(-1);
});

Then(literal('その行は "relay-gate: status=result-unknown rerun=check run_id=<run_id>" で始まり、next に次の操作がある'), function () {
  assert.ok(this.lastLine.startsWith(`relay-gate: status=result-unknown rerun=check run_id=${this.remoteRunId} `), this.lastLine);
  assert.match(this.lastLine, / next: \S/);
});

// ---- 運用モードごとの実行 ----

Given(literal('feature flag が BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background である'), function () {
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: job.BLUE_OK, green: job.GREEN_OK });
});

Given(literal('blue は終了コード 0、green は終了コード 0 で終了し速報比較は OK である'), function () {
  this.compareTool = { exit: 0 };
});

Then(literal('ジョブスケジューラは blue の結果(終了コード 0)を受け取る'), function () {
  assert.deepEqual(this.result, { status: 0, stdout: 'blue ok', stderr: '' });
});

Then(literal('その後のハング検知ジョブは終了コード 0 で終わり、標準エラーに alert 行を出さない'), LONG, function () {
  assert.equal(job.compare(this, this.compareTool).status, 'SUCCEEDED');
  job.patrol(this);
  assert.deepEqual([this.scene.patrol.status, this.scene.patrol.alerts], [0, []], p.dump(this.scene));
});

for (const mode of ['parallel', 'green_only', 'next_gen_parallel']) {
  Then(literal(`実行ログに "operation_mode=${mode}" が出る`), function () {
    job.assertOperationMode(this, mode);
  });
}

Given(literal('feature flag が BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off である'), function () {
  crosscheck.prepare(this, { flags: job.GREEN_ONLY, blue: job.BLUE_OK, green: job.GREEN_OK });
});

Given(literal('管理 DB の接続設定が無い'), function () {
  assert.ok(!fs.existsSync(path.join(this.configDir, 'rapid-crosscheck.env')) && !this.pgServiceFile);
});

Then(literal('ジョブスケジューラは green の結果を受け取る'), function () {
  assert.deepEqual(this.result, { status: 0, stdout: 'green ok', stderr: '' });
});

Then(literal('速報クロスチェックは動作せず、管理 DB への接続は発生しない'), function () {
  assert.equal(crosscheck.notice(this, 'green'), null);
  assert.ok(!h.psqlCalled(this));
});

Given(literal('feature flag が BLUE_MODE=background GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=background である'), function () {
  crosscheck.prepare(this, { flags: job.NEXT_GEN, blue: job.says('old green'), green: job.says('next gen') });
});

Given(literal('BLUE_RUNNER は旧 green の実装用 runner、GREEN_RUNNER は次世代実装用 runner である'), function () {
  this.flags.GREEN_RUNNER = job.writeCustomRunner(this, 'next-gen-runner.sh');
});

Then(literal('ジョブスケジューラは green(次世代)の結果を受け取る'), function () {
  assert.deepEqual(this.result, { status: 0, stdout: 'next gen', stderr: '' });
});

Then(literal('blue は background で実行され、速報比較依頼が作成される'), function () {
  assert.ok(job.loggedLines(this).some((line) => line.includes('slot started slot=blue mode=background')));
  assert.equal(job.files(this, 'blue')['stdout.log'], 'old green');
  assert.equal(crosscheck.row(this, 'rapid_crosscheck_requests').status, 'REQUESTED');
});

// ---- 運用モードの切り替え ----

Given(literal('ジョブスケジューラのジョブ定義が relay-gate.sh JOB001 で、並行稼働モードで 1 回実行済みである'), LONG, function () {
  crosscheck.prepare(this, { flags: job.PARALLEL, blue: job.BLUE_OK, green: job.GREEN_OK });
  this.scriptsBefore = job.shippedScripts();
  job.run(this);
  assert.equal(this.result.stdout, 'blue ok');
  assert.equal(live.starts(this, 'blue').length, 1);
});

When(literal('基盤適用設計者が feature flag を BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off に変更し、ジョブスケジューラが同じジョブ定義で relay-gate.sh JOB001 を再度実行する'), LONG, function () {
  job.switchMode(this, job.GREEN_ONLY);
  job.run(this);
});

Then(literal('2 回目の応答は green の結果であり、blue は起動されない'), function () {
  assert.deepEqual(this.result, { status: 0, stdout: 'green ok', stderr: '' });
  assert.equal(live.starts(this, 'blue').length, 1);
  assert.ok(!fs.existsSync(job.roleDir(this, 'blue')));
});

Then(literal('ジョブスケジューラのジョブ定義・facade.sh・rapid-crosscheck-*.sh は変更されていない'), function () {
  // ジョブ定義は、2 回とも同じ引数(JOB001)で起動した job.run
  assert.deepEqual(job.shippedScripts(), this.scriptsBefore);
});

Given(literal('並行稼働モードで run_id=R1 の green(background)が実行中である'), LONG, function () {
  crosscheck.prepare(this, { flags: job.PARALLEL_WITHOUT_DB, blue: job.BLUE_OK, green: ['[ "$(wc -l <"$0.started")" -eq 1 ] || exit 0', live.WAIT_FOR_GO, 'printf finished'] });
  job.run(this, ['JOB001'], { backgroundHeld: true });
  live.waitStarted(this, 'green');
  this.r1 = this.runId;
  this.specOfR1 = path.join(this.artifactRoot, 'facade', this.r1, 'execution-spec.json');
  this.specBefore = fs.readFileSync(this.specOfR1, 'utf8');
});

When(literal('基盤適用設計者が feature flag を単独本番モードに変更する'), function () {
  job.switchMode(this, job.GREEN_ONLY);
});

Then(literal('R1 の green はそのまま実行を継続し、R1 の execution-spec.json は変わらない'), function () {
  assert.ok(live.groupAlive(live.implementationGroup(this, this.r1, 'green')));
  assert.equal(fs.readFileSync(this.specOfR1, 'utf8'), this.specBefore);
});

Then(literal('次の relay-gate.sh JOB001 の起動から単独本番モードで動く'), LONG, function () {
  job.run(this);
  job.assertOperationMode(this, 'green_only');
  assert.equal(this.result.status, 0);
  assert.equal(live.starts(this, 'blue').length, 1);
  live.letFinish(this, 'green');
  const output = path.join(path.dirname(this.specOfR1), 'green');
  live.waitUntil(() => fs.existsSync(path.join(output, 'exitcode.txt')), 'R1 to finish');
  assert.equal(fs.readFileSync(path.join(output, 'stdout.log'), 'utf8'), 'finished');
  assert.equal(fs.readFileSync(this.specOfR1, 'utf8'), this.specBefore);
});

When(literal('hang-detector.sh の定期ジョブが実行される'), LONG, function () {
  job.patrol(this);
});

Then(literal('ジョブスケジューラの応答は終了コード 0 のままである'), function () {
  h.assertExit(this, 0);
});

Then(literal('hang-detector.sh は標準エラーに "alert: level=warning kind=background-exec-error run_id=<run_id> role=green job_id=JOB001 elapsed_minutes=<n>" を 1 行出し、既定では終了コード 3 で終わる'), function () {
  assert.equal(this.scene.patrol.alerts.length, 1, p.dump(this.scene));
  assert.match(this.scene.patrol.alerts[0], new RegExp(`^alert: level=warning kind=background-exec-error run_id=${this.runId} role=green job_id=JOB001 elapsed_minutes=\\d+( |$)`));
  assert.equal(this.scene.patrol.status, 3);
});

// ---- 起動の異常と設定の誤り ----

Given(literal('コンテナを使わず、起動スクリプトから起動した本番の実装が実行中である'), LONG, function () {
  patrolRun.startLiveBlue(this, [live.WAIT_FOR_GO, 'echo done', 'exit 0']);
  live.waitUntil(() => container.roleFile(this, 'impl-process.txt') !== null, 'impl-process.txt');
});

When(literal('facade だけが強制終了され、その後に本番の実装が 0 で終わる'), LONG, async function () {
  container.killFacade(this);
  await new Promise((resolve) => setTimeout(resolve, 1000));
  assert.equal(this.firstRun.child.exitCode, null, 'relay-gate.sh should keep waiting');
  live.letFinish(this, 'blue');
  this.result = await this.firstRun.done;
});

Then(literal('起動スクリプトは本番の終わりを待ち、終了コード 0 を呼び出し元へ返す'), function () {
  this.containerRunId = this.liveRunId;
  container.assertInterrupted(this, 0);
});

Then(literal('本番の出力は成果物の置き場に残り、標準エラーの 1 行でその場所が分かる'), function () {
  const place = this.result.stderr.match(/^error: relay interrupted; output is kept .* path: (.*)$/m)[1];
  assert.equal(fs.readFileSync(path.join(place, 'stdout.log'), 'utf8'), 'done\n');
});

Given(literal('ジョブ定義は relay-gate.sh JOB001 で、コンテナなしで 1 回実行済みである'), LONG, function () {
  container.defineJob(this, container.BLUE_ONLY, ['echo out', 'echo err >&2', 'exit 3']);
  job.run(this);
  this.onHost = { result: this.result, files: fs.readdirSync(job.roleDir(this, 'blue')).sort() };
  this.hostRunId = this.runId;
});

When(literal('relay-gate.env の LAUNCH_WITH を podman に変え、イメージのキーを書き、同じジョブ定義で起動する'), LONG, async function () {
  container.useContainers(this);
  container.startRelayGate(this);
  this.result = await this.containerRun.done;
  [this.runId] = live.runIds(this).filter((runId) => runId !== this.hostRunId);
});

Then(literal('本番はコンテナの中で動き、標準出力・標準エラー・終了コードの返り方と成果物の形はコンテナなしのときと同じである'), function () {
  assert.ok(fs.existsSync(path.join(container.binDir(this), 'containers', `relay-gate-${this.runId}`)));
  assert.deepEqual(this.result, { status: 3, stdout: 'out\n', stderr: 'err\n' });
  assert.deepEqual(this.result, this.onHost.result);
  assert.deepEqual(fs.readdirSync(job.roleDir(this, 'blue')).sort(), this.onHost.files);
});

Given(literal('並行稼働モードの有効な feature flag(BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background と、実行可能な runner / worker を指すキー)のうち、基盤適用設計者が GREEN_MODE だけを誤って foreground に書き換えた(ほかのキーは有効なまま)'), function () {
  crosscheck.prepare(this, { flags: job.PARALLEL });
  job.switchMode(this, 'GREEN_MODE=foreground');
});

Then(literal('ジョブスケジューラは終了コード 2 と標準エラー "error: foreground slot must be exactly one blue_mode=foreground green_mode=foreground" を受け取る'), function () {
  h.assertExit(this, 2);
  h.assertStderrIncludes(this, 'error: foreground slot must be exactly one blue_mode=foreground green_mode=foreground');
});

Then(literal('blue も green も起動されない'), function () {
  assert.deepEqual([live.starts(this, 'blue'), live.starts(this, 'green'), live.runIds(this)], [[], [], []]);
});
