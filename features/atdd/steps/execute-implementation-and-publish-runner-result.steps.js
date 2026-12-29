// ATDD(①)step definition。uc_id=5ebe8db7 / branch_slug=execute-implementation-and-publish-runner-result(S7 atdd で実装)。
// 対象は uc-map の atdd_scenarios の 12 件だけ(@atdd_SPEC-... タグの完全一致で選んで実行する)。このうち step をここに置くのは 8 件:
//   SPEC-003-01-1 / -2 / -3、SPEC-003-03-1、SPEC-003-04-1、SPEC-005-02-9、SPEC-005-04-1、SPEC-011-06-3
// 残りの 4 件(SPEC-003-02-1 / SPEC-004-02-1 / SPEC-004-04-3 は resolve-execution-target-from-job-map.steps.js、SPEC-005-06-4 は
// select-slot-mode-and-launch-runners.steps.js)は前の機能が step を実装済みで、ここでは再定義しない。
// feature 本文(features/atdd/SPEC-*.feature)は bootstrap P7 の生成物で、変更しない。
// World と Before / After は configure-feature-flags.steps.js のもの、後始末(After / AfterAll)は select-slot-mode-and-launch-runners.steps.js のものを使う。
//
// I/O 境界は実体で検証する(UC BDD features/uc/steps/execute-implementation-and-publish-runner-result.steps.js と同じ方式。step ファイルは
// 別の glob で読まれ、UC BDD の step を require すると step が登録されてしまうため、必要な補助だけをここに置く。
// facade の起動・配置・ssh のスタブ・管理 DB は features/uc/steps/support/facade-harness.js を require で使う):
//   - relay-gate を Scenario の一時ディレクトリの /opt/relay-gate に配置し(複製)、その標準の slot runner を実プロセスとして起動する。
//     成果物ファイル・実行ログ・終了コード・管理 DB の行で判定する
//   - 受け入れ基準の Given は要点だけを書いているため、書かれていない値は仕様のほかの例示の値で補う(書かれた値は変えない):
//     blue=foreground / green=background / 速報クロスチェック off、両 slot の runner は標準の slot runner、
//     blue はローカル実行の行、green は host=host-green-01 user=batch の SSH 実行の行
//   - SSH 実行は実ホストへ接続しない: runner を起動するすべての環境の PATH の先頭に ssh のスタブを置く(h.runnerPath。ローカルの sshd も
//     使わない)。成功の回のスタブは接続先のホストの代わりで、接続先のシェルへ渡す文字列を sh に解釈させて実行する。仕様の例示のパス
//     (/var/app/work、/opt/app/bin)は一時ディレクトリの下の同じ相対位置へ読み替える
//     (docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 5)
//   - 「起動時」「書き込み中」は、テストの合図(<script>.release)まで終わらない実装スクリプトへ読み替える
//     (同 issue の 5。時間を測る step、大きい入力を作る step は書かない)
//   - 管理 DB は initdb + pg_ctl の一時 PostgreSQL(常設のサービスには接続しない)
// 他の機能の責務を Given / Then に含む Scenario(SPEC-011-06-3、SPEC-005-02-9)の扱いは、それぞれの step のコメントと同 issue の 4 を参照。
// リポジトリの中にはファイルを書かない。書くのは World の root(Scenario ごとの一時ディレクトリ)の中だけ。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const h = require('../../uc/steps/support/facade-harness');
const live = require('../../uc/steps/support/live-run');
const sshStub = require('../../../facade/features/steps/support/ssh-stub');

const { literal } = h;

// 仕様の例示の run_id(元の run と、リランで発行された新しい run)
const RUN_ID = '20260830T113000-JOB001-3f9a1c2e';
const RERUN_RUN_ID = '20260830T150000-JOB001-9b8c7d6e';
const HEADER_7 = 'job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes';
const HEADER_LOCAL_5 = 'job_id,work_dir,script,fixed_params,hang_detect_limit_minutes';
// 仕様の例示のパス(green は SSH 実行、blue はローカル実行)
const SPEC_WORK_DIR = '/var/app/work';
const SPEC_SCRIPT = '/opt/app/bin/job001.sh';
const SPEC_BLUE_WORK_DIR = '/var/legacy/work';
const SPEC_BLUE_SCRIPT = '/opt/legacy/bin/job001.sh';
// ssh のスタブ(接続先のホストの代わり)が一時ディレクトリの下へ読み替えるパス
const REMOTE_PATHS = [SPEC_WORK_DIR, path.dirname(SPEC_SCRIPT)];
const RESULT_FILES = ['stdout.log', 'stderr.log', 'exitcode.txt'];
const IMPL_VERSIONS = { blue: 'v1', green: 'v2' };
const SLOT_MODES = { blue: 'foreground', green: 'background' };
const SPEC_NOTICE_RUNNER = '/opt/relay-gate/rapid-crosscheck-runner.sh';

// ---- 実装スクリプト ----

// テストの合図(<script>.release)まで終わらない実装。少し出力し、動き出した印(<script>.running)を書いてから待つ。
// 置き場ごと片付けられたら(Scenario の後始末)待つのをやめる(プロセスを残さない)
const IMPL_HOLD_UNTIL_RELEASED = ['echo "partial output"', ': >"$0.running"', 'while [ ! -e "$0.release" ] && [ -e "$0" ]; do sleep 0.1; done', 'exit 0'];

// 実装スクリプトを一時ディレクトリの下に置く。実行されたことの印(<script>.executed)を書いてから本文を実行する
function writeScript(world, specPath, body) {
  return h.writeExecutable(world.sandbox(specPath), ['#!/usr/bin/env bash', ': >"$0.executed"', ...body].map((line) => `${line}\n`).join(''));
}

// green の実装(接続先のホストの代わりが実行する)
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

// blue の実装(ローカル実行。すぐ終わる)
function ensureBlueImpl(world) {
  fs.mkdirSync(world.sandbox(SPEC_BLUE_WORK_DIR), { recursive: true });
  if (!world.eirBlueImpl) {
    world.eirBlueImpl = writeScript(world, SPEC_BLUE_SCRIPT, ['echo done', 'exit 0']);
  }
  return world.eirBlueImpl;
}

// ---- ジョブマップ ----

function mapFile(world, role) {
  return path.join(world.configDir, `${role}-job-map.csv`);
}

// Given が書いていないジョブマップと実装を補う(green は SSH 実行の行、blue はローカル実行の行)。
// green の行のパスは仕様の例示のまま(ssh のスタブが一時ディレクトリの下へ読み替えて実行する)。
// blue の行は、テストから実在の /var /opt に書けないため、一時ディレクトリの下の同じ相対位置のパスを書く
function ensureTargets(world, roles) {
  ensureImpl(world);
  if (roles.includes('green') && !fs.existsSync(mapFile(world, 'green'))) {
    fs.writeFileSync(mapFile(world, 'green'), `${HEADER_7}\nJOB001,host-green-01,batch,${SPEC_WORK_DIR},${SPEC_SCRIPT},[],60\n`);
    h.installSsh(world, 'remote', { paths: REMOTE_PATHS });
  }
  if (roles.includes('blue') && !fs.existsSync(mapFile(world, 'blue'))) {
    const script = ensureBlueImpl(world);
    fs.writeFileSync(mapFile(world, 'blue'), `${HEADER_LOCAL_5}\nJOB001,${world.sandbox(SPEC_BLUE_WORK_DIR)},${script},[],0\n`);
  }
}

// ---- 置き場 ----

function artifactRoot(world) {
  return path.join(world.root, 'artifacts');
}

function runDir(world, runId) {
  return path.join(artifactRoot(world), 'facade', runId);
}

function roleDir(world, role, runId) {
  assert.ok(runId || world.eirRunId, 'the runner should be started first');
  return path.join(runDir(world, runId || world.eirRunId), role);
}

function resultText(world, role, name, runId) {
  const file = path.join(roleDir(world, role, runId), name);
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null;
}

// ---- runner の直接起動 ----

// facade が runner へ渡すのと同じ環境変数(テストのプロセスの環境は引き継がない)。PATH の先頭は ssh のスタブ(実ホストへ接続しない)。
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

// 起動の準備: 配置、置き場、role ディレクトリ(facade が作るもの。runner を直接起動するときは step が作る。
// 根拠: docs/impl/latest/7c41c7cd/issues/20261123_142047_cross-uc-scenarios.md の 5)、runner IF の引数
function prepareDirect(world, options) {
  const { runId, role = 'green', spec = null } = options;
  const runner = h.deployStandardRunner(world);
  world.artifactRoot = artifactRoot(world);
  world.logDir = path.join(world.root, 'logs');
  world.eirRunId = runId;
  fs.mkdirSync(path.join(runDir(world, runId), role), { recursive: true });
  fs.rmSync(`${runner}.${role}.status`, { force: true });
  const args = ['--run-id', runId, '--job-id', 'JOB001', '--role', role, '--mode', SLOT_MODES[role]];
  if (spec !== null) {
    args.push('--execution-spec', spec);
  }
  args.push('--');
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
  return proc.status;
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
  fs.writeFileSync(`${world.eirImpl}.release`, '');
  world.eirRun.status = Number(h.waitStandardRunner(world, world.eirRun.role));
}

// 実装が合図まで終わらない green の runner を起動し、実行中の状態にする
function startHeldGreen(world) {
  writeImpl(world, IMPL_HOLD_UNTIL_RELEASED);
  ensureTargets(world, ['green']);
  startDirect(world, { runId: RUN_ID });
}

// ---- facade を介した起動 ----

function launchedSlots(world) {
  return ['blue', 'green'].filter((slot) => world.flags[`${slot.toUpperCase()}_MODE`] !== 'off');
}

// Given が書いた feature flag に、書かれていない値を補って relay-gate.sh JOB001 を実行し、起動された標準の slot runner の終わりを待つ
// (background は facade の終了後も動く)
function runRelayGateToEnd(world) {
  const runner = h.deployStandardRunner(world);
  world.flags = world.flags || {};
  const defaults = { BLUE_MODE: 'foreground', GREEN_MODE: 'background', RAPID_CROSSCHECK_MODE: 'off' };
  for (const [key, value] of Object.entries(defaults)) {
    if (world.flags[key] === undefined) {
      world.flags[key] = value;
    }
  }
  for (const slot of launchedSlots(world)) {
    world.flags[`${slot.toUpperCase()}_RUNNER`] = runner;
  }
  h.supplementFlags(world);
  ensureTargets(world, launchedSlots(world));
  h.runRelayGate(world, ['JOB001']);
  h.runDir(world);
  world.eirRunId = world.runId;
  world.eirStatuses = {};
  for (const slot of launchedSlots(world)) {
    world.eirStatuses[slot] = Number(h.waitStandardRunner(world, slot));
  }
}

// 完了通知の送信先の代わり: 起動引数を <script>.invoked に記録して終了コード 0 で終わる
// (RAPID_CROSSCHECK_MODE が off 以外では、送信先が実行できる実体でないと runner は実装を起動しない。
//  docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 3 の末尾)
function writeNoticeRunner(world) {
  world.eirNoticeRunner = h.writeExecutable(world.sandbox(SPEC_NOTICE_RUNNER), '#!/usr/bin/env bash\nprintf "%s\\n" "$*" >>"$0.invoked"\nexit 0\n');
  return world.eirNoticeRunner;
}

// ---- リラン由来の run(テストが代行する他機能の動き) ----

// 新しい run_id のディレクトリに、run_id / parent_run_id を書き換え済みの execution-spec.json を置く(roles に挙げた slot の節だけ)。
// green は SSH 実行(仕様の例示の値)、blue はローカル実行(host / user は null。パスは一時ディレクトリの下)
function writeRerunSpec(world, roles) {
  const slots = {
    blue: { host: null, user: null, script: ensureBlueImpl(world), work_dir: world.sandbox(SPEC_BLUE_WORK_DIR), hang_detect_limit_minutes: 0 },
    green: { host: 'host-green-01', user: 'batch', script: SPEC_SCRIPT, work_dir: SPEC_WORK_DIR, hang_detect_limit_minutes: 60 },
  };
  const spec = {
    schema_version: '1',
    run_id: RERUN_RUN_ID,
    parent_run_id: RUN_ID,
    job_id: 'JOB001',
    params: [],
    rapid_crosscheck_mode: 'background',
    slots: {},
  };
  for (const role of roles) {
    spec.slots[role] = {
      mode: SLOT_MODES[role],
      ...slots[role],
      fixed_params: [],
      credential_ref: null,
      map_version: null,
      impl_version: IMPL_VERSIONS[role],
      finalized_at: '2026-08-30T11:30:00Z',
    };
  }
  const file = path.join(runDir(world, RERUN_RUN_ID), 'execution-spec.json');
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, `${JSON.stringify(spec, null, 2)}\n`);
  return file;
}

function insertParallelRun(world, runId, parent, status, completedAt) {
  h.dbRows(
    world,
    `INSERT INTO parallel_runs (run_id, parent_run_id, job_id, parameters, execution_spec_uri, status, requested_at, completed_at)
     VALUES ('${runId}', ${parent}, 'JOB001', '[]', '${path.join(runDir(world, runId), 'execution-spec.json')}', '${status}', '2026-08-30 11:30:00', ${completedAt})`,
  );
}

function insertSlotExecution(world, runId, role, status, completedAt) {
  h.dbRows(
    world,
    `INSERT INTO slot_executions (run_id, slot, mode, pid, artifact_dir, status, exit_code, started_at, completed_at)
     VALUES ('${runId}', '${role}', '${SLOT_MODES[role]}', NULL, '${path.join(runDir(world, runId), role)}', '${status}', NULL, '2026-08-30 11:30:00', ${completedAt})`,
  );
}

// 暫定注入・契約確定後に削除: 新しい run_id の発行、parallel_runs / slot_executions の行の作成、execution-spec.json の複製と書き換え、
// runner へ渡す環境変数は「元の execution-spec.json から復元して新しい run_id で起動する」機能(background-rerun.sh。9aedf7cc)の担当で、
// まだ無い。step が代行する。parent_run_id の参照先(元の run)は中止済みの行として補う
// (根拠: docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 1 の表と 2 の #11、4 の表)。
// 参照名の結び付け(PGSERVICEFILE)は features/uc/steps/support/facade-harness.js と同じ
// (前提 A-001。docs/impl/latest/09730858/stages/attempt-3/S4_tier-impl.tier-facade.assumptions.yaml)
function arrangeRerun(world, roles) {
  h.startManagementDb(world);
  ensureImpl(world);
  h.installSsh(world, 'remote', { paths: REMOTE_PATHS });
  insertParallelRun(world, RUN_ID, 'NULL', 'ABORTED', "'2026-08-30 12:00:00'");
  insertParallelRun(world, RERUN_RUN_ID, `'${RUN_ID}'`, 'RUNNING', 'NULL');
  for (const role of roles) {
    insertSlotExecution(world, RERUN_RUN_ID, role, 'RUNNING', 'NULL');
  }
  world.eirRerunRoles = roles;
  world.eirRerunSpec = writeRerunSpec(world, roles);
  world.eirEnv = { RAPID_CROSSCHECK_MODE: 'background', RAPID_CROSSCHECK_RUNNER: writeNoticeRunner(world), PGSERVICEFILE: world.pgServiceFile };
}

// ---- 確かめる ----

function logEntries(world, runId) {
  return h.standardRunnerLogEntries(world, runId || world.eirRunId).map((entry) => world.unsandbox(entry));
}

function dump(world) {
  const lines = [`--- runner ${JSON.stringify(world.eirRun || world.eirStatuses || {})}`];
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

// Runner Result の 3 ファイルが確定名で揃い、書きかけの一時ファイルが残っていない
function assertResultFiles(world, role) {
  const dir = roleDir(world, role);
  for (const name of RESULT_FILES) {
    assert.ok(fs.existsSync(path.join(dir, name)) && fs.statSync(path.join(dir, name)).isFile(), `${role}/${name} should exist\n${dump(world)}`);
  }
  assert.deepEqual(fs.readdirSync(dir).filter((name) => name.endsWith('.tmp')), [], `no .tmp file should remain\n${dump(world)}`);
}

function slotRows(world, runId) {
  return h.dbRows(world, `SELECT slot, status, exit_code, completed_at IS NOT NULL FROM slot_executions WHERE run_id = '${runId}' ORDER BY slot`);
}

// ---- SPEC-003-01-1(@atdd_SPEC-003-01-1) ----

// facade → 標準の slot runner → 実装スクリプトを通しで動かし、両 slot(blue はローカル実行、green は SSH 実行)の実行を終える
Given(literal('slot 実行が終了した'), function () {
  runRelayGateToEnd(this);
});

// その時点の成果物ディレクトリ(role ごとのファイル名)を控える。SPEC-003-01-1 と SPEC-003-01-3 が使う
When(literal('成果物ディレクトリを確認する'), function () {
  if (this.finalSteps) {
    return; // 確報(SPEC-006-02-4)は、依頼を処理したときに控えてある
  }
  assert.ok(this.eirRunId, 'the runner should be started first');
  this.eirFiles = {};
  for (const role of ['blue', 'green']) {
    const dir = roleDir(this, role);
    if (fs.existsSync(dir)) {
      this.eirFiles[role] = fs.readdirSync(dir);
    }
  }
});

Then(literal('stdout.log、stderr.log、exitcode.txt が揃って存在し、exitcode.txt は数値 1 行である'), function () {
  assert.deepEqual(Object.keys(this.eirFiles), ['blue', 'green'], dump(this));
  for (const role of ['blue', 'green']) {
    for (const name of RESULT_FILES) {
      assert.ok(this.eirFiles[role].includes(name), `${role}/${name} should exist: ${this.eirFiles[role]}\n${dump(this)}`);
    }
    assertResultFiles(this, role);
    // 数値だけの 1 行(前後に空白や余分な行が無い)
    assert.match(resultText(this, role, 'exitcode.txt'), /^[0-9]+\n$/, `${role}/exitcode.txt`);
    // 実装が実際に実行された結果である
    assert.equal(resultText(this, role, 'stdout.log'), 'done\n', dump(this));
  }
  assert.ok(fs.existsSync(`${this.eirImpl}.executed`) && fs.existsSync(`${this.eirBlueImpl}.executed`), 'both implementations should be executed');
});

// ---- SPEC-003-01-2(@atdd_SPEC-003-01-2) ----

// 終了コードが 0 でない実装で確かめる(0 どうしの偶然の一致にしない)
Given(literal('runner が終了した'), function () {
  writeImpl(this, ['exit 4']);
  ensureTargets(this, ['green']);
  launchDirect(this, { runId: RUN_ID });
});

When(literal('runner の終了コードを確認する'), function () {
  this.eirObservedStatus = this.eirRun.status;
});

Then(literal('exitcode.txt の値と一致する'), function () {
  assertResultFiles(this, 'green');
  assert.equal(resultText(this, 'green', 'exitcode.txt'), `${this.eirObservedStatus}\n`, dump(this));
  // 実装の終了コードがそのまま runner の終了コードになっている
  assert.equal(this.eirObservedStatus, 4, `exit code\n${dump(this)}`);
});

// ---- SPEC-003-01-3(@atdd_SPEC-003-01-3) ----

// 「起動時」= 実装が動き出してから終わるまでの間(実装はテストの合図まで終わらない)
Given(literal('role の起動時'), function () {
  startHeldGreen(this);
});

Then(literal('started-at.txt に起動時刻が記録されている'), function () {
  try {
    const files = this.eirFiles.green;
    assert.ok(files.includes('started-at.txt'), `started-at.txt should exist while the implementation runs: ${files}`);
    // UTC ISO 8601 の 1 行(例 2026-08-30T11:30:05Z)
    assert.match(resultText(this, 'green', 'started-at.txt'), /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\n$/);
    // 起動時に書かれている(実行の終了を待たない): この時点では exitcode.txt がまだ無い
    assert.ok(!files.includes('exitcode.txt'), `exitcode.txt should not exist while the implementation runs: ${files}`);
  } finally {
    // 実装に合図して終わらせる(プロセスを残さない)
    finishStarted(this);
  }
  assert.equal(this.eirRun.status, 0, `exit code\n${dump(this)}`);
});

// ---- SPEC-003-03-1(@atdd_SPEC-003-03-1) ----

// 「書き込み中」= 実装が出力を出した後、終わる前(実装はテストの合図まで終わらない。量は判定に関係しない)
Given(literal('成果物の書き込み中'), function () {
  startHeldGreen(this);
});

// ハング検知や比較処理と同じく、成果物ディレクトリを外から読む
When(literal('ハング検知や比較処理が成果物を読む'), function () {
  this.eirFilesWhileRunning = fs.readdirSync(roleDir(this, 'green'));
  this.eirReadWhileRunning = Object.fromEntries(RESULT_FILES.map((name) => [name, resultText(this, 'green', name)]));
});

Then(literal('書き込み途中の確定名ファイルは存在しない'), function () {
  try {
    const files = this.eirFilesWhileRunning;
    // 実行中であること(started-at.txt は公開済み)と、確定名の 3 ファイルがどれも見えないこと
    assert.ok(files.includes('started-at.txt'), `started-at.txt should exist: ${files}`);
    for (const name of RESULT_FILES) {
      assert.ok(!files.includes(name), `${name} should not exist while the implementation runs: ${files}`);
      assert.equal(this.eirReadWhileRunning[name], null, `${name} should not be readable while the implementation runs`);
    }
  } finally {
    finishStarted(this);
  }
  // 終了後は確定名で揃い、一時ファイルは残らない。実行中に出した分が確定名の stdout.log に入っている
  assert.equal(this.eirRun.status, 0, `exit code\n${dump(this)}`);
  assertResultFiles(this, 'green');
  assert.equal(resultText(this, 'green', 'stdout.log'), 'partial output\n');
});

// ---- SPEC-003-04-1(@atdd_SPEC-003-04-1) ----

Given(literal('GREEN_MODE=background'), function () {
  h.deployStandardRunner(this);
  h.setFlags(this, 'GREEN_MODE=background');
});

When(literal('green の実行が終了する'), function () {
  runRelayGateToEnd(this);
});

Then(literal('green/ 配下に 3 ファイルが残る'), function () {
  h.assertExit(this, 0);
  assert.equal(this.flags.GREEN_MODE, 'background');
  // facade は green を background で起動している(runner IF の --mode。execution-spec.json の slots.green.mode に残る)
  const spec = JSON.parse(fs.readFileSync(path.join(runDir(this, this.eirRunId), 'execution-spec.json'), 'utf8'));
  assert.equal(spec.slots.green.mode, 'background');
  assert.equal(this.eirStatuses.green, 0, `green runner exit code\n${dump(this)}`);
  assertResultFiles(this, 'green');
  assert.equal(resultText(this, 'green', 'exitcode.txt'), '0\n');
});

// ---- SPEC-005-04-1(@atdd_SPEC-005-04-1) ----

// 管理 DB の接続設定(rapid-crosscheck.env)も一時 PostgreSQL も用意しない
Given(literal('RAPID_CROSSCHECK_MODE=off'), function () {
  h.setFlags(this, 'RAPID_CROSSCHECK_MODE=off');
  assert.equal(fs.existsSync(path.join(this.configDir, 'rapid-crosscheck.env')), false, 'rapid-crosscheck.env should not exist');
  assert.equal(this.db, undefined, 'the management db should not be prepared');
});

When(literal('slot を実行する'), function () {
  runRelayGateToEnd(this);
});

Then(literal('速報管理 DB の接続設定なしで実行でき、DB へ何も書き込まれない'), function () {
  // 接続設定が無いまま、両 slot の実行が成功している
  assert.equal(fs.existsSync(path.join(this.configDir, 'rapid-crosscheck.env')), false);
  h.assertExit(this, 0);
  assert.deepEqual(this.eirStatuses, { blue: 0, green: 0 }, dump(this));
  for (const role of ['blue', 'green']) {
    assertResultFiles(this, role);
    assert.equal(resultText(this, role, 'exitcode.txt'), '0\n');
  }
  // RDB クライアント CLI(PATH の先頭の記録用ラッパー)は facade からも runner からも 1 回も呼ばれていない
  assert.equal(h.psqlCalled(this), false, 'the RDB client should not be invoked');
  // 実行ログに、管理 DB の更新の行が無い
  assert.deepEqual(logEntries(this).filter((entry) => /management db|parallel_run status/.test(entry)), [], dump(this));
});

// ---- SPEC-011-06-3(@atdd_SPEC-011-06-3) ----

// 行と execution-spec.json は step が用意する(arrangeRerun の暫定注入)。Then はこの機能で判定できる
Given(literal('--role green でリランした parallel_run'), function () {
  arrangeRerun(this, ['green']);
  assert.deepEqual(h.dbRows(this, `SELECT status, parent_run_id FROM parallel_runs WHERE run_id = '${RERUN_RUN_ID}'`), [`RUNNING|${RUN_ID}`]);
});

When(literal('background green slot が終端する'), function () {
  launchDirect(this, { runId: RERUN_RUN_ID, role: 'green', spec: this.eirRerunSpec });
  assert.notEqual(resultText(this, 'green', 'exitcode.txt'), null, `exitcode.txt should be published\n${dump(this)}`);
});

Then(literal('parallel_run は COMPLETED になる'), function () {
  assert.equal(this.eirRun.status, 0, `exit code\n${dump(this)}`);
  assert.deepEqual(h.dbRows(this, `SELECT status, completed_at IS NOT NULL FROM parallel_runs WHERE run_id = '${RERUN_RUN_ID}'`), ['COMPLETED|t'], dump(this));
  assert.ok(logEntries(this).includes(`INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=${RERUN_RUN_ID}`), dump(this));
  // slot の終端の更新も行われている。元の run の行には触れていない
  assert.deepEqual(slotRows(this, RERUN_RUN_ID), ['green|SUCCEEDED|0|t'], dump(this));
  assert.deepEqual(h.dbRows(this, `SELECT status FROM parallel_runs WHERE run_id = '${RUN_ID}'`), ['ABORTED']);
});

// ---- SPEC-005-02-9(@atdd_SPEC-005-02-9) ----
// Given(中止 = d0977c60、リラン = 9aedf7cc)、When の完了通知(71e88789)、Then の依頼の作成(fe00211d)はどれも他の機能の担当。
// 確定済みの判断(docs/impl/latest/5ebe8db7/review/review-notes.md の 2、
// docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 6 の問い 2 の案 A)に従い、この機能の担当部分
// (新しい run の slot 実行が成功、元の run は中止のまま)を判定してから、依頼の作成だけ保留にする。

// 暫定注入・契約確定後に削除: 元の run の中止(aborted.txt の公開、slot_executions / parallel_runs の ABORTED)は「実行を ABORTED へ
// 遷移させる」機能(abort-blue.sh / abort-green.sh。d0977c60)の担当で、まだ無い。step が代行する(同 issue の 2 の #14 と同じ書き方)。
// リランの側(新しい run の行と execution-spec.json)は arrangeRerun の暫定注入
Given(literal('中止した run を background-rerun でリランした'), function () {
  arrangeRerun(this, ['blue', 'green']);
  for (const role of ['blue', 'green']) {
    const dir = roleDir(this, role, RUN_ID);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'aborted.txt'), '2026-08-30T11:40:00Z\n');
    insertSlotExecution(this, RUN_ID, role, 'ABORTED', "'2026-08-30 11:40:00'");
  }
  this.eirOriginalRows = slotRows(this, RUN_ID);
  assert.deepEqual(this.eirOriginalRows, ['blue|ABORTED||t', 'green|ABORTED||t']);
});

// 新しい run の両 slot の runner を復元起動(--execution-spec)で実行し、どちらも実装が終了コード 0 で終わる
When(literal('新しい run の両系が成功する'), function () {
  this.eirRerunStatuses = {};
  for (const role of this.eirRerunRoles) {
    this.eirRerunStatuses[role] = launchDirect(this, { runId: RERUN_RUN_ID, role, spec: this.eirRerunSpec });
  }
  assert.deepEqual(this.eirRerunStatuses, { blue: 0, green: 0 }, dump(this));
  for (const role of this.eirRerunRoles) {
    assertResultFiles(this, role);
    assert.equal(resultText(this, role, 'exitcode.txt'), '0\n', dump(this));
  }
});

// 前半(この機能の担当)はここで判定する。後半の「速報比較依頼が作成される」は「両系成功時に速報比較依頼を作成する」機能(fe00211d)の
// 担当で、この機能では作らない。依頼の行がまだ無い間だけ cucumber の skipped を返す(合格にしない)。
// 保留の解除は fe00211d: 依頼の作成ができると、同じ step がそのまま「新しい run_id の依頼だけがある」を判定する
Then(literal('新しい run_id で速報比較依頼が作成される'), function () {
  // 新しい run の slot 実行は、runner の終端の更新で両方 SUCCEEDED になっている(依頼を作るかどうかの判定材料)
  assert.deepEqual(slotRows(this, RERUN_RUN_ID), ['blue|SUCCEEDED|0|t', 'green|SUCCEEDED|0|t'], dump(this));
  // 元の run は中止のまま(行も成果物も変わっていない)
  assert.deepEqual(slotRows(this, RUN_ID), this.eirOriginalRows, dump(this));
  assert.deepEqual(h.dbRows(this, `SELECT status FROM parallel_runs WHERE run_id = '${RUN_ID}'`), ['ABORTED']);
  for (const role of ['blue', 'green']) {
    assert.deepEqual(fs.readdirSync(roleDir(this, role, RUN_ID)), ['aborted.txt'], `the original ${role} artifacts should not be touched`);
  }
  // 一時 PostgreSQL のスキーマは、実装済みの機能が使う表だけを持つ。依頼の表(rapid_crosscheck_requests)がまだ無い間も「依頼が無い」に含める
  const tableExists = h.dbRows(this, "SELECT to_regclass('rapid_crosscheck_requests') IS NOT NULL")[0] === 't';
  const requests = tableExists ? h.dbRows(this, 'SELECT run_id FROM rapid_crosscheck_requests ORDER BY run_id') : [];
  if (requests.length === 0) {
    return 'skipped';
  }
  assert.deepEqual(requests, [RERUN_RUN_ID], 'the request should be created only for the new run_id');
  return undefined;
});

// ---- SPEC-003-01-5(@atdd_SPEC-003-01-5) ----
// 「成果物の置き場に書けない」(SPEC-003-01-4)の step は select-slot-mode-and-launch-runners.steps.js にある

function startWaitingForeground(world, body) {
  live.setStandardFlags(h, world, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off');
  live.writeImpl(world, 'blue', ['echo first', live.WAIT_FOR_GO, ...body]);
  world.liveRun = h.startRelayGate(world, ['JOB001']);
  live.waitStarted(world, 'blue');
  [world.liveRunId] = live.runIds(world);
  live.waitUntil(() => fs.existsSync(path.join(world.artifactRoot, 'facade', world.liveRunId, 'blue', 'impl-process.txt')), 'impl-process.txt');
}

Given(literal('foreground の実行中に成果物の置き場へ書けなくなった'), function () {
  assert.notEqual(process.getuid(), 0, 'environment: root can write anywhere; run the tests as a non-root user');
  startWaitingForeground(this, ['exit 4']);
  this.lockedDir = path.join(this.artifactRoot, 'facade', this.liveRunId, 'blue');
  fs.chmodSync(this.lockedDir, 0o555);
});

When(literal('実装が終わる'), { timeout: 60000 }, async function () {
  live.letFinish(this, 'blue');
  this.result = await this.liveRun.done;
});

Then(literal('実装の終了コードと、保存できた分の出力が返り、出力が欠けている場合があることが標準エラーに出る'), function () {
  assert.equal(this.result.status, 4, this.result.stderr);
  assert.equal(this.result.stdout, 'first\n');
  assert.ok(this.result.stderr.startsWith('warn: runner result is not saved; output may be incomplete path:'), this.result.stderr);
});

// ---- SPEC-003-02-4(@atdd_SPEC-003-02-4) ----

Given(literal('実装の実行中に runner が強制終了され、実装は終了コード 0 で終わった'), function () {
  startWaitingForeground(this, ['echo second', 'exit 0']);
  const runners = live.pidsOf(`--run-id ${this.liveRunId} --job-id JOB001 --role blue`);
  assert.ok(runners.length > 0, 'the runner should be running');
  runners.forEach((pid) => process.kill(pid, 'SIGKILL'));
  live.letFinish(this, 'blue');
});

When(literal('facade が結果を確かめる'), { timeout: 60000 }, async function () {
  this.result = await this.liveRun.done;
});

Then(literal('終了コード 0 と実装の出力が返る'), function () {
  assert.deepEqual(this.result, { status: 0, stdout: 'first\nsecond\n', stderr: '' });
});

// ---- SPEC-003-02-2 / SPEC-003-02-5 / SPEC-017-01-2(接続先の代わりは ssh のスタブ。切断は合図のファイルで起こす) ----

Given(literal('SSH 先で実装の実行中に接続が切れた'), function () {
  live.startRemoteBlue(h, this, [live.WAIT_FOR_GO, 'exit 0']);
});

When(literal('runner が切断に気づく'), async function () {
  await live.cutRemote(h, this);
});

Then(literal('つなぎ直さずに、終了コード 6 と結果不明を表す標準エラーの 1 行で終わり、実装は起動し直されていない'), function () {
  live.assertResultUnknown(this);
  assert.equal(h.allSshCalls(this).length, 2, 'only the record check and the launch should connect');
  assert.equal(live.starts(this, 'blue').length, 1);
});

Given(literal('SSH の通信が黙って途切れた'), function () {
  live.startRemoteBlue(h, this, [live.WAIT_FOR_GO, 'exit 0']);
});

// 気づくのは ssh 自身(ServerAliveInterval × ServerAliveCountMax)。スタブは、その時間が過ぎて 255 で終わった後を表す
When(literal('一定の時間が過ぎる'), async function () {
  await live.cutRemote(h, this);
});

Then(literal('切断とみなして結果不明で終わる'), function () {
  const args = h.sshCalls(this)[0];
  assert.ok(args.includes('ServerAliveInterval=15') && args.includes('ServerAliveCountMax=4'), JSON.stringify(args));
  live.assertResultUnknown(this);
});

Given(literal('前回が結果不明で終わった'), async function () {
  live.startRemoteBlue(h, this, ['mkdir "$0.first" 2>/dev/null || exit 5', live.WAIT_FOR_GO, 'exit 3']);
  await live.cutRemote(h, this);
  live.assertResultUnknown(this);
  sshStub.reconnect(h.sshRecordFile(this));
});

When(literal('同じ JOB_ID と引数で起動する'), async function () {
  this.secondResult = await h.startRelayGate(this, ['JOB001', '20260830']).done;
});

Then(literal('実装が起動される'), function () {
  assert.equal(live.starts(this, 'blue').length, 2);
  assert.equal(this.secondResult.status, 5, this.secondResult.stderr);
});
