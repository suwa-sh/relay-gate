// UC BDD(②)step definition。uc_id=f0147a84 / branch_slug=relay-foreground-slot-result(S6 uc-bdd で実装)。
// source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/spec.md#E2E完了条件(BDD)
// step 文言は feature から転写したリテラルを正規表現で完全一致させる(先行機能の step ファイルと同じ方式)。
// このファイルが定義するのは、他の機能の step ファイルに定義の無い step だけ(同じ文言を再定義すると ambiguous になる)。
// 既存 step の再利用: 「feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background がある」
// (persist-execution-spec.steps.js)、「ジョブスケジューラが facade.sh JOB001 を実行する」(select-slot-mode-and-launch-runners.steps.js)。
// World と Before / After は configure-feature-flags.steps.js のもの、後始末(After / AfterAll。長く動くテスト用 runner の停止と
// 一時 PostgreSQL の停止)は select-slot-mode-and-launch-runners.steps.js のものを使う。このファイルには Before / After を置かない。
//
// I/O 境界は実体で検証する(補助は support/facade-harness.js):
//   - facade/bin/facade.sh を実プロセスとして起動し、ジョブスケジューラが受け取るもの(標準出力・標準エラーの生のバイト列、終了コード)で判定する
//   - 「blue / green の実装は … で終了する」と書く Scenario は、一時ディレクトリに置いた実装スクリプトを、配置した標準の slot runner
//     (facade → 標準の slot runner → 実装スクリプト)が実行する。ジョブマップはローカル実行の行で、パスは一時ディレクトリの下
//   - 管理 DB は initdb + pg_ctl の一時 PostgreSQL(参照名は一時の pg_service.conf で結び付ける。認証情報の値は読まない)
// 読み替えと補い(根拠: docs/impl/latest/f0147a84/issues/20261219_154000_cross-uc-scenarios.md の 2. と 5.):
//   - 「blue は 5 秒、green は 600 秒で終了する」「10 秒以内に応答」: 経過時間は測らない。blue はすぐ終わる実装、green は Scenario の
//     後始末まで終わらないテスト用 runner にし、facade が応答した時点で green のプロセスが生きていることを見る
//   - 「管理 DB への接続は発生しない」: 接続設定を置かず、PATH の先頭の psql の記録用ラッパーが 1 回も呼ばれないことを見る
//   - 「blue runner が exitcode.txt を書く前に異常終了した」: 標準の slot runner では作れないため、started-at.txt だけを書いて終わる
//     テスト用 runner を BLUE_RUNNER に置く(前提を作るための差し替え)
//   - `<run_id>` は、成果物ディレクトリの名前から得た run_id に置き換えて比べる
//   - Given が書いていない値(mode・実装版・runner・ジョブマップ・速報の runner / worker・rapid-crosscheck.env)は、検証を通る値で補う
// 「速報クロスチェックが失敗しても応答は変わらない」は、Given の文言どおり green を終了コード 1 にする(速報比較の失敗そのものは作らない。同 issue の 2. の #3)。
// リポジトリの中にはファイルを書かない。書くのは World の root(Scenario ごとの一時ディレクトリ)の中だけ。
'use strict';
const { Given, Then, When } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const h = require('./support/facade-harness');

const { literal } = h;

const HEADER_LOCAL_5 = 'job_id,work_dir,script,fixed_params,hang_detect_limit_minutes';
const RESULT_FILES = ['stdout.log', 'stderr.log', 'exitcode.txt'];
const INCOMPLETE_ERROR = 'error: foreground runner result incomplete run_id=<run_id> role=blue';

// ---- 前提の組み立て ----

// 配置した標準の slot runner(同じ Scenario で既存の step が配置済みならそれを使う。二重に配置しない)
function standardRunner(world) {
  return world.pesRunner || h.deployStandardRunner(world);
}

// slot の実装スクリプトを一時ディレクトリに置き、ローカル実行の行のジョブマップと標準の slot runner を割り当てる。
// 実装は、隣に置いたファイルの中身をそのまま標準出力・標準エラーへ出し、指定の終了コードで終わる
function useImpl(world, slot, { stdout = '', stderr = '', code = 0 }) {
  const workDir = world.sandbox(`/var/app/work-${slot}`);
  const script = world.sandbox(`/opt/app/bin/${slot}-job001.sh`);
  fs.mkdirSync(workDir, { recursive: true });
  h.writeExecutable(script, ['#!/usr/bin/env bash', 'cat "$0.stdout"', 'cat "$0.stderr" >&2', `exit ${code}`, ''].join('\n'));
  fs.writeFileSync(`${script}.stdout`, stdout);
  fs.writeFileSync(`${script}.stderr`, stderr);
  fs.writeFileSync(path.join(world.configDir, `${slot}-job-map.csv`), `${HEADER_LOCAL_5}\nJOB001,${workDir},${script},[],0\n`);
  world.flags = world.flags || {};
  world.flags[`${slot.toUpperCase()}_RUNNER`] = standardRunner(world);
  world.rfrImpl = { ...(world.rfrImpl || {}), [slot]: { stdout: Buffer.from(stdout), stderr: Buffer.from(stderr), code } };
}

// feature flag の値を載せ、実装・テスト用 runner を割り当ててから、検証を通る値を補う。速報クロスチェックが off 以外なら管理 DB を用意する
function defineFlags(world, text, assign) {
  h.setFlags(world, text);
  assign();
  h.supplementFlags(world);
  if (world.flags.RAPID_CROSSCHECK_MODE !== 'off') {
    h.startManagementDb(world);
  }
}

// started-at.txt だけを書いて終了コード 1 で終わるテスト用 runner(Runner Result の 3 ファイルを公開しない)
function writeIncompleteRunner(world) {
  const file = h.slotRunnerPath(world, 'blue');
  h.writeExecutable(
    file,
    [
      '#!/usr/bin/env bash',
      'if [ "${1:-}" = "--help" ]; then echo "usage: test-runner.sh"; echo "runner-if-version=1"; exit 0; fi',
      'run_id=""; role=""',
      'while [ "$#" -gt 0 ]; do case "$1" in --run-id) run_id="$2"; shift 2 ;; --role) role="$2"; shift 2 ;; --) break ;; *) shift ;; esac; done',
      'date "+%Y-%m-%dT%H:%M:%S" >"$RELAY_GATE_ARTIFACT_ROOT/facade/$run_id/$role/started-at.txt"',
      'exit 1',
      '',
    ].join('\n'),
  );
  return file;
}

// ---- 判定の補助 ----

function roleFile(world, slot, name) {
  return path.join(h.runDir(world), slot, name);
}

// facade が待たない background の標準の slot runner の終わりを待ち、runner の終了コード(文字列)を返す
function waitBackground(world, slot) {
  const status = `${standardRunner(world)}.${slot}.status`;
  h.waitForFile(status);
  return fs.readFileSync(status, 'utf8').trim();
}

// ジョブスケジューラが受け取った標準出力・標準エラーが、foreground(blue)の stdout.log / stderr.log とバイト単位で同じ
function assertRelayedFromBlueFiles(world) {
  assert.deepEqual(world.resultRaw.stdout, fs.readFileSync(roleFile(world, 'blue', 'stdout.log')), `stdout differs from blue/stdout.log\n${h.dump(world)}`);
  assert.deepEqual(world.resultRaw.stderr, fs.readFileSync(roleFile(world, 'blue', 'stderr.log')), `stderr differs from blue/stderr.log\n${h.dump(world)}`);
}

function assertBytes(world, channel, expected) {
  assert.deepEqual(world.resultRaw[channel], Buffer.from(expected), `${channel} should be byte-identical\n${h.dump(world)}`);
}

function withRunId(world, text) {
  return text.split('<run_id>').join(h.runDir(world) && world.runId);
}

function parallelRunRow(world) {
  return h.dbRows(world, `SELECT status, completed_at IS NOT NULL FROM parallel_runs WHERE run_id = '${withRunId(world, '<run_id>')}'`);
}

// 長く動く green のテスト用 runner が、facade の応答の後も生きている(facade は background を待っていない)
function assertGreenStillRunning(world) {
  const pid = h.runnerPid(h.runnerOf(world, 'green'));
  assert.ok(h.processAlive(pid), `green runner (pid ${pid}) should still be running\n${h.dump(world)}`);
  assert.ok(!(world.filesAtFacadeExit.green || []).includes('exitcode.txt'), 'green/exitcode.txt must not exist when facade exits');
}

// ---- foreground の 3 ファイルをそのまま中継する(SPEC-002-02) ----

Given(literal('blue の実装は stdout に "processed 120 rows" を、stderr に "warn: skipped 2 rows" を出し終了コード 0 で終了する'), function () {
  // feature flag は直前の Given(既存の step)が載せている。blue のジョブマップを、この実装を指すローカル実行の行に置き換える
  useImpl(this, 'blue', { stdout: 'processed 120 rows\n', stderr: 'warn: skipped 2 rows\n', code: 0 });
});

Then(literal('ジョブスケジューラが受け取る標準出力は "processed 120 rows" とバイト単位で同一である'), function () {
  // 実装が出したバイト列(行末の改行まで)と同じで、blue/stdout.log とも同じ
  assertBytes(this, 'stdout', this.rfrImpl.blue.stdout);
  assertRelayedFromBlueFiles(this);
});

Then(literal('標準エラーは "warn: skipped 2 rows" とバイト単位で同一である'), function () {
  assertBytes(this, 'stderr', this.rfrImpl.blue.stderr);
});

Then(literal('終了コードは 0 である'), function () {
  h.assertExit(this, 0);
  assert.equal(fs.readFileSync(roleFile(this, 'blue', 'exitcode.txt'), 'utf8').trim(), '0');
});

Then(literal('標準出力・標準エラーに run_id や relay-gate の文字列は含まれない'), function () {
  for (const channel of ['stdout', 'stderr']) {
    const text = this.resultRaw[channel].toString('latin1');
    for (const word of [h.runDir(this) && this.runId, 'run_id', 'relay-gate']) {
      assert.ok(!text.includes(word), `${channel} must not include "${word}"\n${h.dump(this)}`);
    }
  }
  // background の green(標準の slot runner)の終わりを待ってから Scenario を終える
  waitBackground(this, 'green');
});

// ---- 非 0 の exitcode.txt をそのまま終了コードにする ----

Given(literal('blue の実装は終了コード 4 で終了する'), function () {
  // feature flag は Given に無い。blue だけ foreground・速報クロスチェック off を補う
  defineFlags(this, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off', () => {
    useImpl(this, 'blue', { stdout: 'failed at row 7\n', stderr: 'error: bad row\n', code: 4 });
  });
});

Then(literal('ジョブスケジューラが受け取る終了コードは 4 である'), function () {
  assert.equal(fs.readFileSync(roleFile(this, 'blue', 'exitcode.txt'), 'utf8').trim(), '4', h.dump(this));
  h.assertExit(this, 4);
  // 終了コードが非 0 でも、標準出力・標準エラーは同じように中継される
  assertRelayedFromBlueFiles(this);
});

// ---- 速報クロスチェックが失敗しても応答は変わらない(SPEC-005-05) ----

Given(literal('BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background で blue は終了コード 0、green は終了コード 1 で終了する'), function () {
  defineFlags(this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background', () => {
    useImpl(this, 'blue', { stdout: 'blue result\n', stderr: 'blue warn\n', code: 0 });
    useImpl(this, 'green', { stdout: 'green result\n', stderr: 'green failed\n', code: 1 });
  });
});

Then(literal('ジョブスケジューラが受け取る終了コードは 0 であり、標準出力・標準エラーは blue の stdout.log / stderr.log と同一である'), function () {
  h.assertExit(this, 0);
  assertBytes(this, 'stdout', this.rfrImpl.blue.stdout);
  assertBytes(this, 'stderr', this.rfrImpl.blue.stderr);
  assertRelayedFromBlueFiles(this);
  // 前提が成り立っている: green は終了コード 1 で終わった(応答には現れない)
  waitBackground(this, 'green');
  assert.equal(fs.readFileSync(roleFile(this, 'green', 'exitcode.txt'), 'utf8').trim(), '1');
});

// ---- background の完了を待たずに応答する ----

Given(literal('BLUE_MODE=foreground GREEN_MODE=background で blue は 5 秒、green は 600 秒で終了する'), function () {
  // 読み替え(冒頭コメント): blue はすぐ終わる実装、green は Scenario の後始末(After)が止めるまで終わらないテスト用 runner。
  // 速報クロスチェックは Given に無いため off を補う
  defineFlags(this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off', () => {
    useImpl(this, 'blue', { stdout: 'blue done\n', code: 0 });
    this.flags.GREEN_RUNNER = h.writeRunnerAt(this, h.slotRunnerPath(this, 'green'), h.HOLD);
  });
});

Then(literal('facade は blue 終了後 10 秒以内に応答し、その時点で green は実行中である'), function () {
  // 経過時間は測らない。facade が応答していること(終了コードと中継の内容)と、その時点で green が生きていることを見る
  h.assertExit(this, 0);
  assertBytes(this, 'stdout', this.rfrImpl.blue.stdout);
  assertGreenStillRunning(this);
});

// ---- 中継完了で parallel_run を COMPLETED にする(SPEC-011-01) ----

Given(literal('RAPID_CROSSCHECK_MODE=background で parallel_runs の run_id が RUNNING である'), function () {
  // RUNNING の行は、facade が起動の段(前の機能)で作る。ここでは mode と、続く Then が見る「green がまだ実行中」を作る
  defineFlags(this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background', () => {
    useImpl(this, 'blue', { stdout: 'blue done\n', stderr: 'blue warn\n', code: 0 });
    this.flags.GREEN_RUNNER = h.writeRunnerAt(this, h.slotRunnerPath(this, 'green'), h.HOLD);
  });
});

When(literal('facade が foreground の 3 ファイルを中継し終える'), function () {
  h.runFacade(this, ['JOB001']);
  // 中継し終えている: 3 ファイルが揃い、標準出力・標準エラーがそのまま流れ、exitcode.txt の値で終わった
  for (const name of RESULT_FILES) {
    assert.ok(fs.existsSync(roleFile(this, 'blue', name)), `blue/${name} should exist\n${h.dump(this)}`);
  }
  assertRelayedFromBlueFiles(this);
  h.assertExit(this, this.rfrImpl.blue.code);
});

Then(literal('parallel_runs の該当行は status=COMPLETED で completed_at が設定されている'), function () {
  assert.deepEqual(parallelRunRow(this), ['COMPLETED|t'], h.dump(this));
  // 前提の「RUNNING である」: 管理 DB の側の履歴で、RUNNING を経て COMPLETED になっている
  const history = h.dbRows(this, 'SELECT op, run_id, status FROM test_parallel_run_status_history ORDER BY seq');
  assert.deepEqual(history, [`INSERT|${this.runId}|STARTED`, `UPDATE|${this.runId}|RUNNING`, `UPDATE|${this.runId}|COMPLETED`]);
});

Then(literal('green(background)がまだ実行中でも COMPLETED である'), function () {
  assertGreenStillRunning(this);
  assert.deepEqual(parallelRunRow(this), ['COMPLETED|t']);
});

// ---- RAPID_CROSSCHECK_MODE=off では中継後に管理 DB へ触れない ----

Given(literal('RAPID_CROSSCHECK_MODE=off である'), function () {
  // slot の mode は Given に無い。並行稼働の形(blue foreground・green background)を補う。管理 DB の接続設定は置かない
  defineFlags(this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off', () => {
    useImpl(this, 'blue', { stdout: 'blue done\n', code: 0 });
    useImpl(this, 'green', { stdout: 'green done\n', code: 0 });
  });
  assert.equal(this.db, undefined, 'management db must not be prepared');
  assert.ok(!fs.existsSync(path.join(this.configDir, 'rapid-crosscheck.env')), 'rapid-crosscheck.env should not exist');
});

Then(literal('管理 DB への接続は発生しない'), function () {
  // background の runner も終わってから、RDB クライアント CLI(PATH の先頭の記録用ラッパー)が 1 回も呼ばれていないことを見る
  waitBackground(this, 'green');
  assert.ok(!h.psqlCalled(this), `RDB client must not be called\n${fs.existsSync(this.psqlLog) ? fs.readFileSync(this.psqlLog, 'utf8') : ''}`);
  // 中継は終わっている(実行ログの中継の行)が、状態遷移の行は無い
  const log = h.executionLog(this);
  assert.ok(log.includes(` relay finished run_id=${this.runId} `), log);
  assert.ok(!log.includes('parallel_run status changed'), log);
});

// ---- foreground の 3 ファイルが揃わない場合は終了コード 6 ----

Given(literal('blue runner が exitcode.txt を書く前に異常終了した(started-at.txt のみ存在)'), function () {
  // 最後の Then が管理 DB の行を見るため、速報クロスチェックは background を補う。green はすぐ終わるテスト用 runner
  defineFlags(this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background', () => {
    this.flags.BLUE_RUNNER = writeIncompleteRunner(this);
  });
});

When(literal('facade の wait が戻る'), function () {
  h.runFacade(this, ['JOB001']);
  // 前提が成り立っている: blue の role ディレクトリには started-at.txt だけがある
  assert.deepEqual(fs.readdirSync(path.join(h.runDir(this), 'blue')), ['started-at.txt'], h.dump(this));
});

Then(literal('facade は終了コード 6 で終了する'), function () {
  h.assertExit(this, 6);
  // 何も中継していない
  assert.equal(this.resultRaw.stdout.length, 0, h.dump(this));
});

Then(literal(`標準エラーに "${INCOMPLETE_ERROR}" が出る`), function () {
  h.assertStderrIncludes(this, withRunId(this, INCOMPLETE_ERROR));
});

Then(literal('RAPID_CROSSCHECK_MODE=background の parallel_runs は RUNNING のままである'), function () {
  assert.deepEqual(parallelRunRow(this), ['RUNNING|f'], h.dump(this));
});
