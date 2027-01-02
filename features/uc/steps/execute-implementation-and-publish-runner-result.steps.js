// UC BDD(②)step definition。uc_id=5ebe8db7 / branch_slug=execute-implementation-and-publish-runner-result(S6 uc-bdd で実装)。
// source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/実装スクリプトを実行して Runner Result を出力する/spec.md#E2E完了条件(BDD)
// step 文言は feature から転写したリテラルを正規表現で完全一致させる(S2 skeleton の方式を踏襲)。
// ここに定義するのは、同じディレクトリの既存の step 定義に一致しない文言だけ(既存の step と同じ文言を再定義しない)。
// 再利用する既存の step: 「green runner を --execution-spec facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json 付きで起動する」
// (persist-execution-spec.steps.js。成果物の置き場を作業ディレクトリにして、文言の相対パスのまま runner を直接起動し、world.pesDirect に結果を残す)。
// World と Before / After は configure-feature-flags.steps.js のもの、後始末(After / AfterAll)は select-slot-mode-and-launch-runners.steps.js のものを使う。
//
// I/O 境界は実体で検証する(補助は support/facade-harness.js):
//   - relay-gate を Scenario の一時ディレクトリの /opt/relay-gate に配置し(複製)、その標準の slot runner を実プロセスとして起動する。
//     成果物ファイル・実行ログ・終了コード・管理 DB の行で判定する
//   - feature flag を Given に書く Scenario と、run_id を書かない Scenario は、facade/bin/facade.sh を実プロセスとして起動する
//     (facade → 標準の slot runner → 実装スクリプト)。Given が書いていない値は、仕様のほかの例示の値で補う(書かれた値は変えない):
//     blue=foreground / green=background / 速報クロスチェック off、両 slot の runner は標準の slot runner、
//     blue はローカル実行の行、green は host=host-green-01 user=batch の SSH 実行の行
//   - 固定の run_id を書く Scenario と、runner だけが主語の Scenario(green runner が実行を終える など)は、facade が渡すのと同じ
//     環境変数と runner IF の引数で runner を直接起動する。role ディレクトリは facade が作るものなので、起動の前に step が作る
//     (根拠: docs/impl/latest/7c41c7cd/issues/20261123_142047_cross-uc-scenarios.md の 5)
//   - SSH 実行は実ホストへ接続しない: PATH の先頭に ssh のスタブを置く(ローカルの sshd も使わない)。成功の回のスタブは接続先の
//     ホストの代わりで、接続先のシェルへ渡す文字列を sh に解釈させて実行する。仕様の例示のパス(/var/app/work、/opt/app/bin)は
//     一時ディレクトリの下の同じ相対位置へ読み替える。接続失敗の回は 255 を返す
//     (docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 5)
//   - ローカル実行の行は、テストから実在の /var /opt に書けないため、一時ディレクトリの下の同じ相対位置のパスをジョブマップに書く。
//     実行ログの照合では置き場の接頭辞を外して比べる(同 issue の 5)
//   - 「120 秒かかる」「5 秒後」「10 MB を出力し続けている」は、テストの合図(<script>.release)まで終わらない実装スクリプトへ読み替える
//     (同 issue の 5。時間を測る step、MB 級の入力を作る step は書かない)
//   - 管理 DB は一時 PostgreSQL。「slot 実行は SUCCEEDED / FAILED である」は、成果物ディレクトリのファイル正本から状態導出規則で導く
//     (自作の runner と同じく、配置した lib/runner-result.sh を別の bash プロセスで source して呼ぶ)
// 他の機能の責務を Given / Then に含む Scenario(完了通知・background-rerun.sh・abort-green.sh)の扱いは、それぞれの step のコメントと
// docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 2 を参照。
// リポジトリの中にはファイルを書かない。書くのは World の root(Scenario ごとの一時ディレクトリ)の中だけ。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const h = require('./support/facade-harness');
const live = require('./support/live-run');
const sshStub = require('../../../facade/features/steps/support/ssh-stub');

const { literal } = h;

const RUN_ID = '20260830T113000-JOB001-3f9a1c2e';
const RESTORE_RUN_ID = '20260830T150000-JOB001-9b8c7d6e';
const HEADER_7 = 'job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes';
const HEADER_LOCAL_5 = 'job_id,work_dir,script,fixed_params,hang_detect_limit_minutes';
// 仕様の例示のパス(green と、Given が書く blue の行)
const SPEC_WORK_DIR = '/var/app/work';
const SPEC_SCRIPT = '/opt/app/bin/job001.sh';
// Given が blue の行を書いていないときに補うローカル実行の行(UC「execution-spec.json を確定保存する」の blue の例示)
const SPEC_BLUE_WORK_DIR = '/var/legacy/work';
const SPEC_BLUE_SCRIPT = '/opt/legacy/bin/job001.sh';
// ssh のスタブ(接続先のホストの代わり)が一時ディレクトリの下へ読み替えるパス
const REMOTE_PATHS = [SPEC_WORK_DIR, path.dirname(SPEC_SCRIPT)];
const RESULT_FILES = ['stdout.log', 'stderr.log', 'exitcode.txt'];
const IMPL_VERSIONS = { blue: 'v1', green: 'v2' };
const SPEC_NOTICE_RUNNER = '/opt/relay-gate/rapid-crosscheck-runner.sh';

// ---- 実装スクリプト ----

// 実行された環境(作業ディレクトリ・OS ユーザー・ホスト名・標準入力)を stdout に出して終了コード 0 で終わる実装
const IMPL_REPORT_ENVIRONMENT = [
  'pwd',
  'id -un',
  'hostname',
  'if [ /dev/stdin -ef /dev/null ]; then echo "stdin=/dev/null"; else echo "stdin=other"; fi',
  'exit 0',
];

// テストの合図(<script>.release)まで終わらない実装。少し出力し、動き出した印(<script>.running)を書いてから待つ。
// 置き場ごと片付けられたら(Scenario の後始末)待つのをやめる(プロセスを残さない)
const IMPL_HOLD_UNTIL_RELEASED = ['echo "partial output"', ': >"$0.running"', 'while [ ! -e "$0.release" ] && [ -e "$0" ]; do sleep 0.1; done', 'exit 0'];

// 実装スクリプトを一時ディレクトリの下に置く。実行されたことの印(<script>.executed)を書いてから本文を実行する
function writeScript(world, specPath, body) {
  return h.writeExecutable(world.sandbox(specPath), ['#!/usr/bin/env bash', ': >"$0.executed"', ...body].map((line) => `${line}\n`).join(''));
}

function writeImpl(world, body) {
  fs.mkdirSync(world.sandbox(SPEC_WORK_DIR), { recursive: true });
  world.eirImpl = writeScript(world, SPEC_SCRIPT, body);
  return world.eirImpl;
}

// Given が実装の動きを書いていない Scenario の補い: 終了コード 0 の実装
function ensureImpl(world) {
  if (!world.eirImpl) {
    writeImpl(world, ['echo done', 'exit 0']);
  }
  return world.eirImpl;
}

function implExecuted(world) {
  return fs.existsSync(`${ensureImpl(world)}.executed`);
}

function releaseImpl(world) {
  fs.writeFileSync(`${world.eirImpl}.release`, '');
}

// ---- ジョブマップ ----

function mapFile(world, role) {
  return path.join(world.configDir, `${role}-job-map.csv`);
}

function writeMap(world, role, header, row) {
  fs.writeFileSync(mapFile(world, role), `${header}\n${row}\n`);
}

// fixed_params の JSON を CSV のセルにする(二重引用符を含むため囲んで二重化する)
function csvCell(text) {
  return /[",]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
}

// green の SSH 実行の行(パスは仕様の例示のまま。接続先のホストの代わりの ssh のスタブが一時ディレクトリの下へ読み替えて実行する)
function writeGreenSshMap(world, options = {}) {
  const { host = 'host-green-01', user = 'batch', fixedParams = '[]' } = options;
  writeMap(world, 'green', HEADER_7, `JOB001,${host},${user},${SPEC_WORK_DIR},${SPEC_SCRIPT},${csvCell(fixedParams)},60`);
  h.installSsh(world, 'remote', { paths: REMOTE_PATHS });
}

// Given が書いていないジョブマップと実装を補う(green は SSH 実行の行、blue はすぐ終わる実装のローカル実行の行)
function ensureTargets(world, roles) {
  ensureImpl(world);
  if (roles.includes('green') && !fs.existsSync(mapFile(world, 'green'))) {
    writeGreenSshMap(world, { fixedParams: world.eirFixedParams || '[]' });
  }
  if (roles.includes('blue') && !fs.existsSync(mapFile(world, 'blue'))) {
    fs.mkdirSync(world.sandbox(SPEC_BLUE_WORK_DIR), { recursive: true });
    const script = writeScript(world, SPEC_BLUE_SCRIPT, ['echo done', 'exit 0']);
    writeMap(world, 'blue', HEADER_LOCAL_5, `JOB001,${world.sandbox(SPEC_BLUE_WORK_DIR)},${script},[],0`);
  }
}

// ---- 置き場 ----

function artifactRoot(world) {
  return path.join(world.root, 'artifacts');
}

function runDir(world, runId) {
  return path.join(artifactRoot(world), 'facade', runId);
}

function roleDir(world, role) {
  assert.ok(world.eirRunId, 'the runner should be started first');
  return path.join(runDir(world, world.eirRunId), role);
}

function resultText(world, role, name) {
  const file = path.join(roleDir(world, role), name);
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null;
}

// ---- runner の直接起動 ----

// facade が runner へ渡すのと同じ環境変数(テストのプロセスの環境は引き継がない)。PATH の先頭は ssh のスタブ。
// 復元起動(--execution-spec)では、自 slot の実装版とジョブマップの場所は渡されない
function directEnv(world, role, restored) {
  const env = {
    PATH: h.runnerPath(world),
    RELAY_GATE_CONFIG_DIR: world.configDir,
    RELAY_GATE_ARTIFACT_ROOT: artifactRoot(world),
    RELAY_GATE_LOG_DIR: world.logDir,
    RAPID_CROSSCHECK_MODE: 'off',
  };
  if (!restored) {
    env[`${role.toUpperCase()}_IMPL`] = IMPL_VERSIONS[role];
    env[`${role.toUpperCase()}_JOB_MAP_CSV`] = mapFile(world, role);
  }
  if (process.env.TMPDIR) {
    env.TMPDIR = process.env.TMPDIR;
  }
  return { ...env, ...(world.eirEnv || {}) };
}

// 起動の準備: 配置、置き場、role ディレクトリ(facade が作るもの)、runner IF の引数
function prepareDirect(world, options) {
  const { runId, role = 'green', mode = 'background', spec = null, params = [] } = options;
  const runner = h.deployStandardRunner(world);
  world.artifactRoot = artifactRoot(world);
  world.logDir = path.join(world.root, 'logs');
  world.eirRunId = runId;
  fs.mkdirSync(path.join(runDir(world, runId), role), { recursive: true });
  fs.rmSync(`${runner}.${role}.status`, { force: true });
  const args = ['--run-id', runId, '--job-id', 'JOB001', '--role', role, '--mode', mode];
  if (spec !== null) {
    args.push('--execution-spec', spec);
  }
  args.push('--', ...params);
  return { runner, args, role, env: directEnv(world, role, spec !== null) };
}

// 標準の slot runner を直接起動して終了を待つ。runner はプロセスの stdout / stderr に出さない(runner IF)ことも確かめる
function launchDirect(world, options) {
  const { runner, args, role, env } = prepareDirect(world, options);
  const proc = spawnSync(runner, args, { cwd: world.root, encoding: 'utf8', env });
  assert.equal(proc.error, undefined, `spawn failed: ${proc.error}`);
  assert.equal(proc.stdout, '', `the runner should not write to stdout\n${proc.stdout}`);
  assert.equal(proc.stderr, '', `the runner should not write to stderr\n${proc.stderr}`);
  world.eirRun = { role, status: proc.status };
}

// 標準の slot runner を直接起動し、終了を待たずに、実装が動き出すまで待つ(実行中の様子を確かめる Scenario 用)
function startDirect(world, options) {
  const { runner, args, role, env } = prepareDirect(world, options);
  const child = spawn(runner, args, { cwd: world.root, env, stdio: 'ignore' });
  child.unref();
  h.waitForFile(`${world.eirImpl}.running`);
  world.eirRun = { role, status: null };
}

// 実行中の実装に合図して終わらせ、runner の終了コードを控える
function finishStarted(world) {
  releaseImpl(world);
  world.eirRun.status = Number(h.waitStandardRunner(world, world.eirRun.role));
}

// ---- facade を介した起動 ----

function launchedSlots(world) {
  return ['blue', 'green'].filter((slot) => world.flags[`${slot.toUpperCase()}_MODE`] !== 'off');
}

// Given が書いた feature flag に、書かれていない値を補って relay-gate.sh JOB001 を実行する(runner の終わりは待たない)
function runRelayGate(world, options = {}) {
  const runner = h.deployStandardRunner(world);
  world.flags = world.flags || {};
  const defaults = { BLUE_MODE: 'foreground', GREEN_MODE: 'background', RAPID_CROSSCHECK_MODE: 'off' };
  for (const [key, value] of Object.entries(defaults)) {
    if (world.flags[key] === undefined) {
      world.flags[key] = value;
    }
  }
  for (const slot of launchedSlots(world)) {
    const key = `${slot.toUpperCase()}_RUNNER`;
    if (world.flags[key] === undefined) {
      world.flags[key] = runner;
    }
    assert.equal(world.flags[key], runner, `${key} should be the standard slot runner`);
  }
  h.supplementFlags(world);
  ensureTargets(world, launchedSlots(world));
  if (world.flags.RAPID_CROSSCHECK_MODE !== 'off') {
    h.startManagementDb(world);
  }
  h.runRelayGate(world, ['JOB001'], options);
  h.runDir(world);
  world.eirRunId = world.runId;
}

// facade が起動した標準の slot runner の終わりを待ち、終了コードを控える(background は facade の終了後も動く)
function waitSlots(world) {
  world.eirStatuses = {};
  for (const slot of launchedSlots(world)) {
    world.eirStatuses[slot] = Number(h.waitStandardRunner(world, slot));
  }
  return world.eirStatuses;
}

function runRelayGateToEnd(world) {
  runRelayGate(world);
  waitSlots(world);
}

// 完了通知の送信先の代わり: 起動引数を <script>.invoked に記録して終了コード 0 で終わる
// (RAPID_CROSSCHECK_MODE が off 以外では、送信先が実行できる実体でないと runner は実装を起動しない。
//  docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 3 の末尾)
function writeNoticeRunner(world) {
  world.eirNoticeRunner = h.writeExecutable(world.sandbox(SPEC_NOTICE_RUNNER), '#!/usr/bin/env bash\nprintf "%s\\n" "$*" >>"$0.invoked"\nexit 0\n');
  return world.eirNoticeRunner;
}

function noticeInvocations(world) {
  return h.invocations(world.eirNoticeRunner);
}

// ---- 確かめる ----

function logEntries(world, runId) {
  return h.standardRunnerLogEntries(world, runId || world.eirRunId).map((entry) => world.unsandbox(entry));
}

function dump(world) {
  const lines = [`--- runner ${JSON.stringify(world.eirRun || world.eirStatuses || world.pesDirect || {})}`];
  if (world.eirRunId) {
    lines.push(`--- standard runner log (${world.eirRunId}) ---`, ...logEntries(world));
    for (const role of ['blue', 'green']) {
      const dir = path.join(runDir(world, world.eirRunId), role);
      if (fs.existsSync(dir)) {
        lines.push(`--- ${role}/ ${fs.readdirSync(dir).join(' ')}`, `--- ${role}/stderr.log ---`, resultText(world, role, 'stderr.log') || '');
      }
    }
  }
  lines.push(`--- ssh calls ${JSON.stringify(h.sshCalls(world))}`, world.result ? h.dump(world) : '');
  return lines.join('\n');
}

function assertLogged(world, expected) {
  assert.ok(logEntries(world).includes(expected), `execution log should include "${expected}"\n${dump(world)}`);
}

// Runner Result の 3 ファイルが確定名で揃い、書きかけの一時ファイルが残っていない
function assertResultFiles(world, role) {
  const dir = roleDir(world, role);
  for (const name of RESULT_FILES) {
    assert.ok(fs.existsSync(path.join(dir, name)) && fs.statSync(path.join(dir, name)).isFile(), `${role}/${name} should exist\n${dump(world)}`);
  }
  assert.deepEqual(fs.readdirSync(dir).filter((name) => name.endsWith('.tmp')), [], `no .tmp file should remain\n${dump(world)}`);
}

function stdoutLines(world, role) {
  return (resultText(world, role, 'stdout.log') || '').split('\n');
}

// 状態導出規則(条件「slot 実行の状態導出規則」): 成果物ディレクトリのファイル正本から導く。
// 自作の runner と同じく、配置した共通ライブラリ(lib/runner-result.sh)を別の bash プロセスで source して呼ぶ
function derivedStatus(world, role) {
  const home = path.dirname(path.dirname(h.deployStandardRunner(world)));
  // 断片はファイルにして渡す(`bash -c` は、標準入力がソケットのとき利用者の ~/.bashrc を読むことがあり、テストの環境に左右される)
  const scriptFile = path.join(world.root, 'state-call.sh');
  fs.writeFileSync(scriptFile, ['set -u', 'source "$1"', 'runner_result_repo_slot_status "$2"', 'printf \'%s\\n\' "$SLOT_EXECUTION_STATUS"', ''].join('\n'));
  const proc = spawnSync('bash', [scriptFile, path.join(home, 'lib', 'runner-result.sh'), roleDir(world, role)], {
    cwd: world.root,
    encoding: 'utf8',
    env: { PATH: h.runnerPath(world) },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  assert.equal(proc.status, 0, `the library call should succeed\n${proc.stderr}`);
  assert.equal(proc.stderr, '');
  return proc.stdout.trim();
}

function readSpec(world) {
  return JSON.parse(fs.readFileSync(path.join(runDir(world, world.eirRunId), 'execution-spec.json'), 'utf8'));
}

function slotRows(world, runId) {
  return h.dbRows(world, `SELECT status, exit_code, completed_at IS NOT NULL FROM slot_executions WHERE run_id = '${runId}' AND slot = 'green'`);
}

function hostname() {
  return spawnSync('hostname', [], { encoding: 'utf8' }).stdout.trim();
}

// ---- Given: 実行先 ----

Given(literal('green のジョブマップが host=host-green-01 user=batch script=/opt/app/bin/job001.sh work_dir=/var/app/work を解決する'), function () {
  writeGreenSshMap(this);
});

Given(literal('green のジョブマップの JOB001 行は host=host-green-01 user=batch work_dir=/var/app/work script=/opt/app/bin/job001.sh である'), function () {
  writeGreenSshMap(this);
});

// ssh のスタブは接続の失敗(255)を返す
Given(literal('green のジョブマップが host=host-unreachable user=batch を解決する'), function () {
  writeGreenSshMap(this, { host: 'host-unreachable', user: 'batch' });
  h.installSsh(this, 'refuse');
});

// ローカル実行の行(任意列なしの 5 列)。パスは一時ディレクトリの下の同じ相対位置。実装は実行された環境を stdout に出す
Given(literal('blue-job-map.csv に host と user の列が無く、JOB001 行が work_dir=/var/app/work script=/opt/app/bin/job001.sh である'), function () {
  const script = writeImpl(this, IMPL_REPORT_ENVIRONMENT);
  writeMap(this, 'blue', HEADER_LOCAL_5, `JOB001,${this.sandbox(SPEC_WORK_DIR)},${script},[],0`);
});

// ローカル実行の行(host と user の列はあり、値が両方空)
Given(literal('blue のジョブマップの JOB001 行は host と user が両方空で work_dir=/var/app/work script=/opt/app/bin/job001.sh である'), function () {
  writeMap(this, 'blue', HEADER_7, `JOB001,,,${this.sandbox(SPEC_WORK_DIR)},${this.sandbox(SPEC_SCRIPT)},[],0`);
});

// ---- Given: 実装スクリプトの動き ----

Given(literal('job001.sh は stdout に "done" を出し終了コード 0 で終了する'), function () {
  writeImpl(this, ['echo done', 'exit 0']);
});

Given(literal('job001.sh は終了コード 4 で終了する'), function () {
  writeImpl(this, ['exit 4']);
});

// blue(facade と同じホスト)と green(接続先のホストの代わり)は、一時ディレクトリの下の同じ実体を実行する
Given(literal('どちらの job001.sh も終了コード 0 で終了する'), function () {
  writeImpl(this, IMPL_REPORT_ENVIRONMENT);
});

Given(literal('job001.sh は受け取った引数の個数と各値を stdout に出す'), function () {
  writeImpl(this, ['echo "argc=$#"', 'for value in "$@"; do printf \'%s\\n\' "$value"; done']);
});

// 「120 秒かかる」「10 MB を出力し続けている」: テストの合図まで終わらない実装へ読み替える(時間も量も判定に関係しない)
for (const text of ['job001.sh は 120 秒かかる', 'job001.sh が stdout へ 10 MB を出力し続けている']) {
  Given(literal(text), function () {
    writeImpl(this, IMPL_HOLD_UNTIL_RELEASED);
  });
}

Given(literal('fixed_params=["p2 p3"] params=["a"] である'), function () {
  this.eirFixedParams = '["p2 p3"]';
  this.eirParams = ['a'];
});

// ---- Given: feature flag ----

for (const text of [
  'feature flag に GREEN_MODE=background がある',
  'feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=v1 GREEN_IMPL=v2 BLUE_RUNNER=/opt/relay-gate/runners/standard-runner.sh GREEN_RUNNER=/opt/relay-gate/runners/standard-runner.sh が定義されている',
]) {
  Given(literal(text), function () {
    h.deployStandardRunner(this);
    h.setFlags(this, text);
  });
}

Given(literal('feature flag に RAPID_CROSSCHECK_MODE=off があり、管理 DB の接続設定が存在しない'), function () {
  h.setFlags(this, 'RAPID_CROSSCHECK_MODE=off');
  assert.equal(fs.existsSync(path.join(this.configDir, 'rapid-crosscheck.env')), false, 'rapid-crosscheck.env should not exist');
  assert.equal(this.db, undefined, 'the management db should not be prepared');
  // 「起動されない」を観測するため、仕様の例示の場所に記録用の速報クロスチェック runner を置く(feature flag には書かない)
  writeNoticeRunner(this);
});

Given(literal('feature flag に RAPID_CROSSCHECK_MODE=foreground RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh がある'), function () {
  h.setFlags(this, 'RAPID_CROSSCHECK_MODE=foreground RAPID_CROSSCHECK_RUNNER=/opt/relay-gate/rapid-crosscheck-runner.sh');
  assert.equal(this.flags.RAPID_CROSSCHECK_RUNNER, writeNoticeRunner(this));
});

// ---- Given: 復元起動 ----

// execution-spec.json を置く(書かれていないキーは仕様の例示の値で補う)
function writeSpec(world, runId, document, greenSlot) {
  const spec = {
    schema_version: '1',
    run_id: runId,
    parent_run_id: null,
    job_id: 'JOB001',
    params: [],
    rapid_crosscheck_mode: 'off',
    ...document,
    slots: {
      green: {
        mode: 'background',
        host: 'host-green-01',
        user: 'batch',
        script: SPEC_SCRIPT,
        work_dir: SPEC_WORK_DIR,
        fixed_params: [],
        hang_detect_limit_minutes: 60,
        credential_ref: null,
        map_version: null,
        impl_version: IMPL_VERSIONS.green,
        finalized_at: '2026-08-30T11:30:00Z',
        ...greenSlot,
      },
    },
  };
  const file = path.join(runDir(world, runId), 'execution-spec.json');
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, `${JSON.stringify(spec, null, 2)}\n`);
  return file;
}

// 暫定注入・契約確定後に削除: 元の execution-spec.json を新しい run_id のディレクトリへ写して run_id / parent_run_id を書き換えるのは
// 「元の execution-spec.json から復元して新しい run_id で起動する」機能(background-rerun.sh。9aedf7cc)の担当で、まだ無い。
// When が渡す facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json を、元の run の slots.green(host=host-green-01)のまま step が置く
// (根拠: docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 1 の表と 2 の #11)
Given(literal('元の execution-spec.json の slots.green が host=host-green-01 script=/opt/app/bin/job001.sh を持つ'), function () {
  ensureImpl(this);
  h.installSsh(this, 'remote', { paths: REMOTE_PATHS });
  writeSpec(this, RESTORE_RUN_ID, { parent_run_id: RUN_ID }, { host: 'host-green-01', script: SPEC_SCRIPT });
  this.eirRunId = RESTORE_RUN_ID;
});

// ジョブマップを読み直せば host-green-02 へ接続することになる行(ssh のスタブは置き直さない)
Given(literal('現在の green-job-map.csv は JOB001 を host=host-green-02 に変更済みである'), function () {
  writeMap(this, 'green', HEADER_7, `JOB001,host-green-02,batch,${SPEC_WORK_DIR},${SPEC_SCRIPT},[],60`);
});

// ---- Given: リラン由来の run ----

// 暫定注入・契約確定後に削除: 新しい run_id の発行と parallel_runs / slot_executions の行の作成は background-rerun.sh(9aedf7cc)の担当で、
// まだ無い。行は step が作る。parent_run_id の参照先(元の run)は終端済みの行として補う
// (根拠: docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 2 の #11)
Given(
  literal(
    'background-rerun.sh --role green が run_id=20260830T150000-JOB001-9b8c7d6e の parallel_run を parent_run_id=20260830T113000-JOB001-3f9a1c2e で作成し RUNNING にした',
  ),
  function () {
    h.startManagementDb(this);
    const insertRun = (runId, parent, status, completedAt) =>
      h.dbRows(
        this,
        `INSERT INTO parallel_runs (run_id, parent_run_id, job_id, parameters, execution_spec_uri, status, requested_at, completed_at)
         VALUES ('${runId}', ${parent}, 'JOB001', '[]', '${path.join(runDir(this, runId), 'execution-spec.json')}', '${status}', '2026-08-30 11:30:00', ${completedAt})`,
      );
    insertRun(RUN_ID, 'NULL', 'ABORTED', "'2026-08-30 12:00:00'");
    insertRun(RESTORE_RUN_ID, `'${RUN_ID}'`, 'RUNNING', 'NULL');
    h.dbRows(
      this,
      `INSERT INTO slot_executions (run_id, slot, mode, pid, artifact_dir, status, exit_code, started_at, completed_at)
       VALUES ('${RESTORE_RUN_ID}', 'green', 'background', NULL, '${path.join(runDir(this, RESTORE_RUN_ID), 'green')}', 'RUNNING', NULL, '2026-08-30 15:00:00', NULL)`,
    );
  },
);

// 暫定注入・契約確定後に削除: 書き換え済みの execution-spec.json も background-rerun.sh(9aedf7cc)が置くもの(同 issue の 2 の #11)。
// background-rerun.sh が runner へ渡す環境変数(RAPID_CROSSCHECK_MODE=background、完了通知の送信先、管理 DB の参照名の結び付け)も step が渡す。
// 参照名の結び付け(PGSERVICEFILE)は support/facade-harness.js と同じ(前提 A-001、
// docs/impl/latest/09730858/stages/attempt-3/S4_tier-impl.tier-facade.assumptions.yaml)
Given(literal('その execution-spec.json の parent_run_id は非 null で slots.green.mode は background、RAPID_CROSSCHECK_MODE=background である'), function () {
  ensureImpl(this);
  h.installSsh(this, 'remote', { paths: REMOTE_PATHS });
  this.eirRestoredSpec = writeSpec(this, RESTORE_RUN_ID, { parent_run_id: RUN_ID, rapid_crosscheck_mode: 'background' }, { mode: 'background' });
  this.eirEnv = { RAPID_CROSSCHECK_MODE: 'background', RAPID_CROSSCHECK_RUNNER: writeNoticeRunner(this), PGSERVICEFILE: this.pgServiceFile };
});

// ---- Given: 中止 ----

// green(background)を実行中にする: facade.sh を実行し(速報クロスチェックは Then が書く background)、facade の終了後も
// green の実装がテストの合図まで動き続ける状態にする。slot_executions の RUNNING の行は facade が作る。
// 暫定注入・契約確定後に削除: aborted.txt の公開と slot_executions の ABORTED への更新は「実行を ABORTED へ遷移させる」機能
// (abort-green.sh。d0977c60)の担当で、まだ無い。どちらも step が行う
// (根拠: docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 2 の #14)
Given(literal('green(background)の実行中に abort-green.sh が facade/<run_id>/green/aborted.txt を書いた'), function () {
  writeImpl(this, IMPL_HOLD_UNTIL_RELEASED);
  h.setFlags(this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background');
  runRelayGate(this, { backgroundHeld: true });
  h.waitForFile(`${this.eirImpl}.running`);
  assert.deepEqual(slotRows(this, this.eirRunId), ['RUNNING||f'], `slot_executions should be RUNNING while the implementation runs\n${dump(this)}`);
  assert.equal(resultText(this, 'green', 'exitcode.txt'), null, 'exitcode.txt should not exist while the implementation runs');
  fs.writeFileSync(path.join(roleDir(this, 'green'), 'aborted.txt'), '2026-08-30T11:40:00Z\n');
  h.dbRows(this, `UPDATE slot_executions SET status = 'ABORTED', completed_at = '2026-08-30 11:40:00' WHERE run_id = '${this.eirRunId}' AND slot = 'green' AND status = 'RUNNING'`);
});

Given(literal('実装プロセスはその後も継続し終了コード 0 で終了した'), function () {
  releaseImpl(this);
});

// aborted.txt は step が置く(中止の機能はまだ無い。同 issue の 2 の補足 #15)
Given(literal('facade/<run_id>/green/ に aborted.txt があり exitcode.txt が無い'), function () {
  this.eirRunId = RUN_ID;
  const dir = roleDir(this, 'green');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'aborted.txt'), '2026-08-30T11:40:00Z\n');
  assert.equal(fs.existsSync(path.join(dir, 'exitcode.txt')), false);
});

// ---- When: runner の直接起動 ----

When(
  literal('facade が green runner を --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background で起動し実行が終了する'),
  function () {
    ensureTargets(this, ['green']);
    launchDirect(this, { runId: RUN_ID });
  },
);

for (const text of ['green runner が実行を終える', 'green runner が起動し SSH 接続に失敗する', '同じ run_id / role で green runner が再起動される']) {
  When(literal(text), function () {
    ensureTargets(this, ['green']);
    launchDirect(this, { runId: RUN_ID, params: this.eirParams || [] });
  });
}

// 「5 秒後に確認する」「実行中に … 確認する」: 実装が動き出してから、終わる前の成果物ディレクトリを控える
for (const text of ['green runner を --mode background で起動して 5 秒後に確認する', '実行中に成果物ディレクトリを確認する']) {
  When(literal(text), function () {
    ensureTargets(this, ['green']);
    startDirect(this, { runId: RUN_ID });
    this.eirFilesWhileRunning = fs.readdirSync(roleDir(this, 'green'));
  });
}

When(literal('green runner が --execution-spec 付きで実行を終え exitcode.txt を公開する'), function () {
  launchDirect(this, { runId: RESTORE_RUN_ID, spec: this.eirRestoredSpec });
  assert.notEqual(resultText(this, 'green', 'exitcode.txt'), null, `exitcode.txt should be published\n${dump(this)}`);
});

// ---- When: facade を介した起動 ----

for (const text of ['green の実行が終了する', 'green runner が --mode background で実行を終える', 'ジョブスケジューラが relay-gate.sh JOB001 を実行し、両 slot の実行が終了する']) {
  When(literal(text), function () {
    runRelayGateToEnd(this);
  });
}

When(literal('green runner が --mode background で終了コード 0 で実行を終える'), function () {
  runRelayGateToEnd(this);
  assert.equal(this.eirStatuses.green, 0, `green runner exit code\n${dump(this)}`);
  assert.equal(resultText(this, 'green', 'exitcode.txt'), '0\n');
});

// green を off にして blue だけを foreground で起動する(run_id は facade が発行する)
When(literal('facade が blue runner を --role blue --mode foreground で起動し実行が終了する'), function () {
  h.setFlags(this, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off');
  runRelayGateToEnd(this);
  h.assertExit(this, 0);
});

// facade は既に終わっている。合図を受けた実装が終わり、green の runner が Runner Result を公開して終わるのを待つ
When(literal('green runner が exitcode.txt を公開する'), function () {
  waitSlots(this);
  assert.notEqual(resultText(this, 'green', 'exitcode.txt'), null, `exitcode.txt should be published\n${dump(this)}`);
});

// ---- Then: 成果物 ----

for (const [text, role] of [
  ['facade/20260830T113000-JOB001-3f9a1c2e/green/ に stdout.log stderr.log exitcode.txt が揃う', 'green'],
  ['facade/<run_id>/green/ に stdout.log stderr.log exitcode.txt が残る', 'green'],
  ['facade/<run_id>/blue/ に stdout.log stderr.log exitcode.txt が揃う', 'blue'],
]) {
  Then(literal(text), function () {
    if (text.includes(RUN_ID)) {
      assert.equal(this.eirRunId, RUN_ID);
    }
    assertResultFiles(this, role);
  });
}

Then(literal('stdout.log の内容は "done"、exitcode.txt の内容は "0" の 1 行である'), function () {
  assert.equal(resultText(this, 'green', 'stdout.log'), 'done\n', dump(this));
  assert.equal(resultText(this, 'green', 'exitcode.txt'), '0\n');
  assert.equal(this.eirRun.status, 0, `exit code\n${dump(this)}`);
  // 実装は接続先のホストの代わり(ssh のスタブ)で 1 回だけ実行されている
  assert.equal(h.sshCalls(this).length, 1, dump(this));
  assert.ok(implExecuted(this), 'the implementation should be executed');
});

for (const status of ['SUCCEEDED', 'FAILED']) {
  Then(literal(`slot 実行は ${status} である`), function () {
    assert.equal(derivedStatus(this, 'green'), status, dump(this));
    assertLogged(this, `INFO runner result published run_id=${this.eirRunId} role=green exit_code=${resultText(this, 'green', 'exitcode.txt').trim()} status=${status}`);
  });
}

Then(literal('exitcode.txt の内容は "4" であり runner プロセスの終了コードも 4 である'), function () {
  assert.equal(resultText(this, 'green', 'exitcode.txt'), '4\n', dump(this));
  assert.equal(this.eirRun.status, 4, `exit code\n${dump(this)}`);
  assertResultFiles(this, 'green');
});

Then(literal('facade/<run_id>/green/started-at.txt が存在し UTC ISO 8601(例 2026-08-30T11:30:05Z)の 1 行である'), function () {
  assert.ok(this.eirFilesWhileRunning.includes('started-at.txt'), `started-at.txt should exist while the implementation runs: ${this.eirFilesWhileRunning}`);
  assert.match(resultText(this, 'green', 'started-at.txt'), /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\n$/);
});

Then(literal('exitcode.txt はまだ存在しない'), function () {
  try {
    assert.ok(!this.eirFilesWhileRunning.includes('exitcode.txt'), `exitcode.txt should not exist while the implementation runs: ${this.eirFilesWhileRunning}`);
    assert.equal(resultText(this, 'green', 'exitcode.txt'), null, 'exitcode.txt should not exist before the implementation ends');
  } finally {
    // 実装に合図して終わらせる(プロセスを残さない)
    finishStarted(this);
  }
  // 終わった後は、同じ場所に exitcode.txt が公開される(「まだ」の裏付け)
  assert.equal(resultText(this, 'green', 'exitcode.txt'), '0\n', dump(this));
});

Then(literal('stdout.log に "argc=2" と "p2 p3" と "a" が含まれる'), function () {
  assert.equal(this.eirRun.status, 0, `exit code\n${dump(this)}`);
  // 引数は 2 個(固定引数 "p2 p3" と PARAM a)で、空白を含む値が 1 引数のまま届く
  assert.deepEqual(stdoutLines(this, 'green'), ['argc=2', 'p2 p3', 'a', ''], dump(this));
  assert.equal(h.sshCalls(this).length, 1, 'the implementation should be executed through ssh');
});

Then(literal('facade/<run_id>/green/ に stdout.log(空) stderr.log exitcode.txt が揃う'), function () {
  assertResultFiles(this, 'green');
  assert.equal(resultText(this, 'green', 'stdout.log'), '', dump(this));
});

Then(literal('exitcode.txt の内容は "6" であり runner の終了コードも 6 である'), function () {
  assert.equal(resultText(this, 'green', 'exitcode.txt'), '6\n', dump(this));
  assert.equal(this.eirRun.status, 6, `exit code\n${dump(this)}`);
  // 記録の置き場を確かめる接続の失敗なので、実装の起動へは進まない
  assert.deepEqual([h.allSshCalls(this).length, h.sshCalls(this).length], [1, 0]);
});

Then(literal('stderr.log に "error: ssh failed host=host-unreachable user=batch exit_code=6" が含まれる'), function () {
  const lines = (resultText(this, 'green', 'stderr.log') || '').split('\n');
  assert.ok(lines.includes('error: ssh failed host=host-unreachable user=batch exit_code=6'), dump(this));
});

Then(literal('stdout.log.tmp は存在してもよいが stdout.log と exitcode.txt は存在しない'), function () {
  const files = this.eirFilesWhileRunning;
  assert.ok(!files.includes('stdout.log') && !files.includes('exitcode.txt'), `no finalized file should exist while the implementation runs: ${files}`);
  // 実行中であること(started-at.txt は公開済み)と、確定名のファイルが今も無いこと
  assert.ok(files.includes('started-at.txt'), `started-at.txt should exist: ${files}`);
  assert.equal(resultText(this, 'green', 'stdout.log'), null);
  assert.equal(resultText(this, 'green', 'exitcode.txt'), null);
});

Then(literal('実行終了後に .tmp サフィックスのファイルは残らない'), function () {
  finishStarted(this);
  assert.equal(this.eirRun.status, 0, `exit code\n${dump(this)}`);
  assertResultFiles(this, 'green');
  // 実行中に出した分が確定名の stdout.log に入っている
  assert.equal(resultText(this, 'green', 'stdout.log'), 'partial output\n');
});

// ---- Then: 復元起動 ----

Then(literal('SSH 接続先は host-green-01 であり、実行ログに "job map resolved" は出ない'), function () {
  // When は persist-execution-spec.steps.js の step(結果は world.pesDirect)
  assert.equal(this.pesDirect.status, 0, `exit code\n${dump(this)}`);
  const calls = h.sshCalls(this);
  assert.equal(calls.length, 1, `ssh should be invoked once\n${dump(this)}`);
  assert.equal(calls[0].at(-2), 'batch@host-green-01');
  assert.deepEqual(logEntries(this, RESTORE_RUN_ID).filter((entry) => entry.includes('job map')), [], dump(this));
  assert.ok(implExecuted(this), 'the implementation should be executed');
  assertResultFiles(this, 'green');
});

// ---- Then: ローカル実行と SSH 実行 ----

Then(
  literal('ssh コマンドは実行されず、job001.sh は runner と同じ OS ユーザーで /var/app/work を作業ディレクトリとして実行される(stdin は /dev/null)'),
  function () {
    assert.deepEqual(h.sshCalls(this), [], 'ssh should not be invoked');
    assert.equal(this.eirStatuses.blue, 0, `blue runner exit code\n${dump(this)}`);
    // 実装が出した順: 作業ディレクトリ(リンクを解いて比べる)、OS ユーザー、ホスト名、標準入力
    const lines = stdoutLines(this, 'blue');
    assert.equal(fs.realpathSync(lines[0]), fs.realpathSync(this.sandbox(SPEC_WORK_DIR)), dump(this));
    assert.equal(lines[1], os.userInfo().username);
    assert.equal(lines[3], 'stdin=/dev/null');
  },
);

Then(
  literal(
    '実行ログに "INFO local exec started run_id=<run_id> role=blue work_dir=/var/app/work script=/opt/app/bin/job001.sh" と "INFO local exec finished run_id=<run_id> role=blue exit_code=0" が出る',
  ),
  function () {
    // ジョブマップに書いたパスは一時ディレクトリの下。置き場の接頭辞を外して仕様の例示のパスと比べる
    assertLogged(this, `INFO local exec started run_id=${this.eirRunId} role=blue work_dir=${SPEC_WORK_DIR} script=${SPEC_SCRIPT}`);
    assertLogged(this, `INFO local exec finished run_id=${this.eirRunId} role=blue exit_code=0`);
  },
);

Then(
  literal('blue の job001.sh は ssh を使わず facade と同じホストで実行され、facade/<run_id>/blue/ に stdout.log stderr.log exitcode.txt が揃う'),
  function () {
    h.assertExit(this, 0);
    assert.deepEqual(this.eirStatuses, { blue: 0, green: 0 }, dump(this));
    assertResultFiles(this, 'blue');
    // ssh が呼ばれたのは green の 1 回だけ。blue はローカル実行(実行ログ)で、facade と同じホスト・作業ディレクトリで動いている
    const calls = h.sshCalls(this);
    assert.equal(calls.length, 1, `ssh should be invoked only for green\n${dump(this)}`);
    assert.equal(calls[0].at(-2), 'batch@host-green-01');
    assertLogged(this, `INFO local exec started run_id=${this.eirRunId} role=blue work_dir=${SPEC_WORK_DIR} script=${SPEC_SCRIPT}`);
    const lines = stdoutLines(this, 'blue');
    assert.equal(fs.realpathSync(lines[0]), fs.realpathSync(this.sandbox(SPEC_WORK_DIR)), dump(this));
    assert.equal(lines[2], hostname());
    assert.equal(resultText(this, 'blue', 'exitcode.txt'), '0\n');
  },
);

Then(literal('execution-spec.json の slots.blue.host と slots.blue.user は null である'), function () {
  const { blue } = readSpec(this).slots;
  assert.equal(blue.host, null);
  assert.equal(blue.user, null);
});

Then(
  literal('green の job001.sh は batch@host-green-01 へ契約の起動形(`-n` と `BatchMode=yes` を含む)で SSH 実行され、facade/<run_id>/green/ に stdout.log stderr.log exitcode.txt が揃う'),
  function () {
    const calls = h.sshCalls(this);
    assert.equal(calls.length, 1, dump(this));
    // 起動引数は `-n -o BatchMode=yes <user>@<host> '<接続先のシェルへ渡す文字列>'` の 5 個。
    // 契約の起動形の残り(ServerAliveInterval など、切断に気づくための指定)は、SSH の切断を見分ける段で足す
    assert.deepEqual(calls[0].slice(0, -1), [...sshStub.OPTIONS, 'batch@host-green-01']);
    assert.ok(calls[0].at(-1).includes(`cd ${SPEC_WORK_DIR} && `) && calls[0].at(-1).endsWith(` ${SPEC_SCRIPT}`), calls[0].at(-1));
    assertResultFiles(this, 'green');
    assert.equal(resultText(this, 'green', 'exitcode.txt'), '0\n');
    // 接続先のホストの代わりで、実装が作業ディレクトリへ移ってから動いている
    assert.equal(fs.realpathSync(stdoutLines(this, 'green')[0]), fs.realpathSync(this.sandbox(SPEC_WORK_DIR)), dump(this));
  },
);

Then(literal('execution-spec.json の slots.green.host は "host-green-01"、slots.green.user は "batch" である'), function () {
  const { green } = readSpec(this).slots;
  assert.equal(green.host, 'host-green-01');
  assert.equal(green.user, 'batch');
});

// ---- Then: 管理 DB と完了通知 ----

Then(literal('3 ファイルは揃い、管理 DB への接続は発生せず、速報クロスチェック runner は起動されない'), function () {
  h.assertExit(this, 0);
  assert.equal(this.eirStatuses.green, 0, `green runner exit code\n${dump(this)}`);
  assert.equal(readSpec(this).slots.green.mode, 'background');
  assertResultFiles(this, 'green');
  // RDB クライアント CLI(PATH の先頭の記録用ラッパー)は facade からも runner からも 1 回も呼ばれていない
  assert.equal(h.psqlCalled(this), false, 'the RDB client should not be invoked');
  assert.deepEqual(noticeInvocations(this), [], 'the rapid crosscheck runner should not be started');
  // 実行ログに、管理 DB の更新や完了通知の行が無い(解決・実行・公開の行だけ)
  const unexpected = logEntries(this).filter((entry) => !/^INFO (job map resolved|ssh exec (started|finished)|local exec (started|finished)|runner result published) /.test(entry));
  assert.deepEqual(unexpected, [], dump(this));
});

// Then の前半(slot_executions の終端の更新)はこの機能の担当で、ここで判定する。
// 後半(完了通知の送信)は「速報クロスチェック runner へ完了通知を送信する」機能(71e88789)の担当で、この機能では作らない
// (確定済みの判断: docs/impl/latest/5ebe8db7/review/review-notes.md の 1、
//  docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 2 の #10 と 6 の問い 1 の案 A)。
// 送信先に green-completed が届いていない間だけ cucumber の skipped を返す。71e88789 が送信を作ると、同じ step がそのまま判定する
// (保留の解除は 71e88789。届いた通知が green-completed でなければ失敗させる)
Then(
  literal('slot_executions の該当行は status=SUCCEEDED であり、/opt/relay-gate/rapid-crosscheck-runner.sh に green-completed が送られる'),
  function () {
    assert.deepEqual(slotRows(this, this.eirRunId), ['SUCCEEDED|0|t'], dump(this));
    assert.deepEqual(logEntries(this).filter((entry) => entry.includes('management db')), [], dump(this));
    assert.equal(this.unsandbox(this.eirNoticeRunner), SPEC_NOTICE_RUNNER);
    const notices = noticeInvocations(this).filter((line) => line !== '--help');
    if (notices.length === 0) {
      return 'skipped';
    }
    assert.ok(
      notices.some((line) => line.split(' ').includes('green-completed')),
      `green-completed should be sent: ${JSON.stringify(notices)}`,
    );
    return undefined;
  },
);

Then(literal('parallel_runs の run_id=20260830T150000-JOB001-9b8c7d6e の行は status=COMPLETED で completed_at が設定されている'), function () {
  assert.equal(this.eirRun.status, 0, `exit code\n${dump(this)}`);
  assert.deepEqual(h.dbRows(this, `SELECT status, completed_at IS NOT NULL FROM parallel_runs WHERE run_id = '${RESTORE_RUN_ID}'`), ['COMPLETED|t'], dump(this));
  // slot の終端の更新も行われている。元の run の行には触れていない
  assert.deepEqual(slotRows(this, RESTORE_RUN_ID), ['SUCCEEDED|0|t'], dump(this));
  assert.deepEqual(h.dbRows(this, `SELECT status FROM parallel_runs WHERE run_id = '${RUN_ID}'`), ['ABORTED']);
});

Then(literal('実行ログに "parallel_run status changed from=RUNNING to=COMPLETED run_id=20260830T150000-JOB001-9b8c7d6e" が出る'), function () {
  assertLogged(this, `INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=${RESTORE_RUN_ID}`);
});

// ---- Then: 中止 ----

Then(literal('成果物ディレクトリに aborted.txt と exitcode.txt の両方があり、状態導出規則は exitcode.txt を優先して SUCCEEDED と判定する'), function () {
  assert.notEqual(resultText(this, 'green', 'aborted.txt'), null, 'aborted.txt should remain');
  assert.equal(resultText(this, 'green', 'exitcode.txt'), '0\n', dump(this));
  assertResultFiles(this, 'green');
  assert.equal(derivedStatus(this, 'green'), 'SUCCEEDED');
  assertLogged(this, `INFO runner result published run_id=${this.eirRunId} role=green exit_code=0 status=SUCCEEDED`);
});

Then(
  literal(
    'RAPID_CROSSCHECK_MODE=background のとき slot_executions の条件付き UPDATE(status=\'RUNNING\')は 0 件となり、実行ログに "WARN management db not updated run_id=<run_id> role=green" を残して終了コードは 0 のままである',
  ),
  function () {
    assert.equal(this.flags.RAPID_CROSSCHECK_MODE, 'background');
    // 行は中止の時点のまま(ABORTED。runner の終端の更新は RUNNING の行だけが対象で、行を作り直しもしない)
    assert.deepEqual(h.dbRows(this, `SELECT status, exit_code FROM slot_executions WHERE run_id = '${this.eirRunId}' AND slot = 'green'`), ['ABORTED|'], dump(this));
    assertLogged(this, `WARN management db not updated run_id=${this.eirRunId} role=green`);
    assert.equal(this.eirStatuses.green, 0, `green runner exit code\n${dump(this)}`);
  },
);

Then(literal('実装は実行されず、exitcode.txt は書かれない'), function () {
  assert.equal(implExecuted(this), false, `the implementation should not be executed\n${dump(this)}`);
  assert.deepEqual(h.sshCalls(this), [], 'ssh should not be invoked');
  // 成果物には触れない(aborted.txt だけのまま)
  assert.deepEqual(fs.readdirSync(roleDir(this, 'green')), ['aborted.txt']);
});

Then(literal('実行ログに "WARN slot already aborted run_id=<run_id> role=green" を残して終了コード 6 で終了する'), function () {
  assertLogged(this, `WARN slot already aborted run_id=${RUN_ID} role=green`);
  assert.equal(this.eirRun.status, 6, `exit code\n${dump(this)}`);
});

// ---- 同じジョブが重なればどちらも動く(SPEC-017-01) ----
// 実行中の様子は support/live-run.js(標準の slot runner と、合図まで動き続ける実装)で作る。
// 「もう一度実行する」の step は select-slot-mode-and-launch-runners.steps.js にある

Given(literal('relay-gate.sh JOB001 20260830 の foreground の実装が実行中である'), function () {
  live.startOverlappingJob(h, this);
});

Then(literal('2 つ目の実装も起動され、それぞれの run_id の成果物が残り、それぞれの終了コードが返る'), { timeout: 60000 }, async function () {
  assert.equal(live.starts(this, 'blue').length, 2);
  assert.equal(this.secondResult.status, 5, this.secondResult.stderr);
  live.letFinish(this, 'blue');
  const first = await this.firstRun.done;
  assert.equal(first.status, 3, first.stderr);
  const codes = live.runIds(this).map((runId) => fs.readFileSync(path.join(this.artifactRoot, 'facade', runId, 'blue', 'exitcode.txt'), 'utf8').trim());
  assert.deepEqual(codes.sort(), ['3', '5']);
});

// ---- 置き場に書けないときは出力をそのまま流す(SPEC-003-01) ----

Given(literal('RELAY_GATE_ARTIFACT_ROOT に書き込めず、blue の実装は標準出力に "done" を書いて終了コード 4 で終わる'), function () {
  live.setStandardFlags(h, this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off');
  live.writeImpl(this, 'blue', ['echo done', 'exit 4']);
  live.writeImpl(this, 'green', ['exit 0']);
  live.lockArtifactRoot(this);
});

When(literal('relay-gate.sh JOB001 を実行する'), function () {
  h.runRelayGate(this, ['JOB001']);
});

Then(
  literal('標準出力は "done"、終了コードは 4 で、標準エラーに "warn: artifact root is not writable; foreground runs without records" で始まる行が 1 行出る'),
  function () {
    h.assertExit(this, 4);
    assert.equal(this.result.stdout, 'done\n');
    const lines = this.result.stderr.split('\n').filter((line) => line.startsWith('warn: artifact root is not writable; foreground runs without records'));
    assert.equal(lines.length, 1, h.dump(this));
  },
);

Then(literal('run ディレクトリは作られず、green は起動されない'), function () {
  assert.deepEqual(fs.readdirSync(this.artifactRoot), []);
  assert.deepEqual(live.starts(this, 'green'), []);
});

// ---- SSH の接続の記録と切断(接続先の代わりは ssh のスタブ。仕様の秒数は、合図のファイルによる待ちへ読み替える) ----

Given(literal('blue は foreground で、SSH 先の実装は 60 秒後に終了コード 0 で終わる'), function () {
  live.startRemoteBlue(h, this, [live.WAIT_FOR_GO, 'exit 0']);
});

When(literal('起動の 10 秒後に接続が切れる'), async function () {
  await live.cutRemote(h, this);
});

Then(
  literal(
    'runner はつなぎ直さずに終わり、exitcode.txt の内容は "6"、outcome.txt の内容は "result-unknown" で、stderr.log の末尾に "warn: output may be incomplete after ssh disconnect" がある',
  ),
  function () {
    live.assertResultUnknown(this);
    assert.ok(live.remoteBlueFile(this, 'stderr.log').endsWith('warn: output may be incomplete after ssh disconnect\n'));
    assert.deepEqual(h.allSshCalls(this).map(sshStub.purposeOf), ['prepare', 'launch']);
  },
);

Then(literal('SSH 先で実装は最後まで 1 回だけ動き、接続先の記録の exitcode は 0 である'), function () {
  assert.equal(fs.existsSync(live.remoteRecord(h, this, 'exitcode')), false);
  live.letFinish(this, 'blue');
  live.waitUntil(() => fs.existsSync(live.remoteRecord(h, this, 'exitcode')), 'the remote exitcode record');
  assert.equal(fs.readFileSync(live.remoteRecord(h, this, 'exitcode'), 'utf8'), '0\n');
  assert.equal(live.starts(this, 'blue').length, 1);
});

Given(literal('JOB001 と引数 20260830 の前の foreground の実行が結果不明で終わり、SSH 先の実装はまだ動いている'), async function () {
  // 1 つ目の実装は合図まで動き続け、2 つ目はすぐに終了コード 5 で終わる
  live.startRemoteBlue(h, this, ['mkdir "$0.first" 2>/dev/null || exit 5', live.WAIT_FOR_GO, 'exit 3']);
  await live.cutRemote(h, this);
  live.assertResultUnknown(this);
  sshStub.reconnect(h.sshRecordFile(this));
});

Then(literal('実装が起動され、終了コードは新しい実装の終了コードである'), function () {
  assert.equal(fs.existsSync(live.remoteRecord(h, this, 'exitcode')), false, 'the first implementation should still be running');
  assert.equal(live.starts(this, 'blue').length, 2);
  assert.equal(this.secondResult.status, 5, this.secondResult.stderr);
});

Given(literal('blue は foreground で、SSH 先の実装は 10 分後に終わる'), function () {
  live.startRemoteBlue(h, this, [live.WAIT_FOR_GO, 'exit 0']);
});

// 黙った途切れに気づくのは ssh 自身(ServerAliveInterval × ServerAliveCountMax)。スタブは、その時間が過ぎて 255 で終わった後を表す
When(literal('起動の 10 秒後に、切断の知らせが届かないまま通信が途切れる'), async function () {
  await live.cutRemote(h, this);
});

Then(literal('runner は約 60 秒で切断とみなし、outcome.txt の内容は "result-unknown"、終了コードは 6 である'), function () {
  const value = (name) => Number(h.sshCalls(this)[0].find((arg) => arg.startsWith(`${name}=`)).split('=')[1]);
  assert.equal(value('ServerAliveInterval') * value('ServerAliveCountMax'), 60);
  live.assertResultUnknown(this);
});

Given(literal('blue は foreground で、SSH 先で実装とその子プロセスが実行中である'), function () {
  live.startRemoteBlue(h, this, ['sleep 60 &', live.WAIT_FOR_GO]);
  this.remoteGroup = Number(fs.readFileSync(live.remoteRecord(h, this, 'pid'), 'utf8').split(' ')[0]);
  assert.ok(live.groupAlive(this.remoteGroup));
});

When(literal('relay-gate.sh に TERM を送る'), function () {
  this.firstRun.child.kill('SIGTERM');
});

Then(literal('SSH 先の実装のプロセスグループが消え、aborted.txt が公開され、終了コードは 6 である'), async function () {
  this.firstResult = await this.firstRun.done;
  assert.equal(this.firstResult.status, 6, this.firstResult.stderr);
  assert.equal(live.groupAlive(this.remoteGroup), false);
  assert.notEqual(live.remoteBlueFile(this, 'aborted.txt'), null);
  assert.equal(live.remoteBlueFile(this, 'exitcode.txt'), null);
});
