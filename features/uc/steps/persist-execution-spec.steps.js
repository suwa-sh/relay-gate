// UC BDD(②)step definition。uc_id=43850d68 / branch_slug=persist-execution-spec(S6 uc-bdd で実装)。
// source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/execution-spec.json を確定保存する/spec.md#E2E完了条件(BDD)
// step 文言は feature から転写したリテラルを正規表現で完全一致させる(S2 skeleton の方式を踏襲)。
// ここに定義するのは、同じディレクトリの既存の step 定義に一致しない文言だけ(既存の step と同じ文言を再定義しない)。
// 再利用する既存の step: 「ジョブスケジューラが facade.sh JOB001 を実行する」(select-slot-mode-and-launch-runners.steps.js)。
// World と Before / After は configure-feature-flags.steps.js のもの、後始末(After / AfterAll)は select-slot-mode-and-launch-runners.steps.js のものを使う。
//
// I/O 境界は実体で検証する:
//   - relay-gate を Scenario の一時ディレクトリの /opt/relay-gate に配置し(複製。リポジトリの facade/ には書かない)、
//     その標準の slot runner(runners/standard-runner.sh)を実プロセスとして起動する。
//     配置した runners/standard-runner.sh の位置には「本物(standard-runner.real.sh へ名前を変えた複製)へ同じ引数で処理を渡し、終了コードを
//     <runner>.<role>.status に記録する」包みを置く。facade が待たない background の runner の終わりを待つためだけに使う
//     (根拠: docs/impl/latest/09730858/issues/20261118_091109_cross-uc-scenarios.md の 4 の案 A と同じ包み)
//   - 標準の slot runner は保存の後に実装を実行する(UC「実装スクリプトを実行して Runner Result を出力する」5ebe8db7)。
//     仕様の例示のホスト名(host-green-01 など)へ実際に接続しないよう、runner を起動する環境の PATH の先頭に ssh のスタブを置く
//     (support/facade-harness.js の runnerPath。スタブは起動引数を記録して終了コード 0 で終わる)
//   - 「ジョブスケジューラが facade.sh … を実行する」「run を開始する」: facade/bin/facade.sh を実プロセスとして起動する(support/facade-harness.js)
//   - 固定の run_id を書く Scenario(既存の節・一時ファイル・復元起動・読み取り専用・残留 lock): facade が渡すのと同じ環境変数
//     (設定・成果物・実行ログの置き場、自 slot の実装版とジョブマップの場所、RAPID_CROSSCHECK_MODE=off)と runner IF の引数で runner を
//     直接起動する。role ディレクトリは facade が作るものなので、起動の前に step が作る
//     (根拠: docs/impl/latest/7c41c7cd/issues/20261123_142047_cross-uc-scenarios.md の 5、
//      docs/impl/latest/43850d68/issues/20261126_094000_direct-runner-needs-rapid-crosscheck-mode.md)
//   - 保存に成功したかは、成果物(execution-spec.json・lock・一時ファイル)と実行ログで判定する。保存の失敗は、実行ログの ERROR の行と
//     runner の終了コード 6・role ディレクトリの exitcode.txt=6 で見分ける(保存に成功した回は、実装の終了コードが exitcode.txt に入る)
// Given が要点だけを書いている Scenario は、書かれていない列・ジョブマップを仕様のほかの例示の値で補う(書かれた値は変えない)。
// この機能は管理 DB に触らない。速報クロスチェックが off 以外の Scenario だけ、facade のために一時 PostgreSQL を使う。
// リポジトリの中にはファイルを書かない。書くのは World の root(Scenario ごとの一時ディレクトリ)の中だけ。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const h = require('./support/facade-harness');

const { literal } = h;

const SPEC_STANDARD_RUNNER = '/opt/relay-gate/runners/standard-runner.sh';
// 配置ディレクトリの複製に写すディレクトリ(標準の slot runner の入口 runners/ と lib/、入口が読む本体の src/)
const DEPLOY_DIRS = ['runners', 'lib', 'src'];
const RUN_ID = '20260830T113000-JOB001-3f9a1c2e';
const RESTORE_RUN_ID = '20260830T150000-JOB001-9b8c7d6e';
const HEADER_9 = 'job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version';
const HEADER_LOCAL_5 = 'job_id,work_dir,script,fixed_params,hang_detect_limit_minutes';
// 仕様の例示(spec.md「run 開始時に自 slot の節を保存する」・canonical C1)の行
const ROWS_9 = {
  blue: {
    host: 'host-blue-01', user: 'batch', work_dir: '/var/legacy/work', script: '/opt/legacy/bin/job001.sh', fixed_params: '[]',
    hang_detect_limit_minutes: '0', credential_ref: 'ssh-key-blue', map_version: 'map-v3',
  },
  green: {
    host: 'host-green-01', user: 'batch', work_dir: '/var/app/work', script: '/opt/app/bin/job001.sh',
    fixed_params: '"[""--mode"",""full""]"', hang_detect_limit_minutes: '60', credential_ref: 'ssh-key-green', map_version: 'map-v3',
  },
};
const LOCAL_ROW_5 = { blue: 'JOB001,/var/legacy/work,/opt/legacy/bin/job001.sh,[],0' };
const IMPL_VERSIONS = { blue: 'blue-2.9.1', green: 'green-1.4.0' };
// 鍵ファイルの中身(読み替えた鍵ファイルに書き、execution-spec.json に現れないことを確かめる)
const KEY_BODY = 'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ-relay-gate-uc-test-only';

// 本物の標準の slot runner へ処理を渡し、終了コードを <runner>.<role>.status に書く包み(上の冒頭コメントの暫定注入)
const STATUS_RECORDING_WRAPPER =
  '#!/usr/bin/env bash\n' +
  'real="$(dirname "$0")/standard-runner.real.sh"\n' +
  'if [ "${1:-}" = "--help" ]; then exec "$real" "$@"; fi\n' +
  'role=""; prev=""\n' +
  'for a in "$@"; do if [ "$a" = "--" ]; then break; fi; if [ "$prev" = "--role" ]; then role="$a"; fi; prev="$a"; done\n' +
  'status=0\n' +
  '"$real" "$@" || status=$?\n' +
  'printf "%s\\n" "$status" >"$0.$role.status.tmp" && mv "$0.$role.status.tmp" "$0.$role.status"\n' +
  'exit "$status"\n';

// ---- 置き場と配置 ----

// relay-gate を一時ディレクトリの /opt/relay-gate に配置し、入口を包みに差し替える(1 Scenario で 1 回)。戻り値は包みのパス
function deployStandardRunner(world) {
  if (!world.pesRunner) {
    const home = world.sandbox(h.SPEC_HOME);
    for (const dir of DEPLOY_DIRS) {
      fs.cpSync(path.join(h.FACADE_HOME, dir), path.join(home, dir), { recursive: true });
    }
    const runner = world.sandbox(SPEC_STANDARD_RUNNER);
    fs.accessSync(runner, fs.constants.X_OK);
    fs.renameSync(runner, path.join(path.dirname(runner), 'standard-runner.real.sh'));
    h.writeExecutable(runner, STATUS_RECORDING_WRAPPER);
    world.pesRunner = runner;
  }
  return world.pesRunner;
}

function artifactRoot(world) {
  return path.join(world.root, 'artifacts');
}

function runDir(world, runId) {
  return path.join(artifactRoot(world), 'facade', runId);
}

function specFile(world, runId) {
  return path.join(runDir(world, runId), 'execution-spec.json');
}

function mapFile(world, role) {
  return path.join(world.configDir, `${role}-job-map.csv`);
}

function writeMap(world, role, header, rows) {
  fs.mkdirSync(world.configDir, { recursive: true });
  fs.writeFileSync(mapFile(world, role), [header, ...rows].map((line) => `${line}\n`).join(''));
}

// slot ジョブマップ(9 列)を書く。overrides は例示の行の値の差し替え
function writeMap9(world, role, overrides = {}) {
  const row = { ...ROWS_9[role], ...overrides };
  const cells = HEADER_9.split(',').map((column) => (column === 'job_id' ? 'JOB001' : row[column]));
  writeMap(world, role, HEADER_9, [cells.join(',')]);
}

// Given が書いていない role のジョブマップを、例示の行で補う
function ensureMap(world, role) {
  if (!fs.existsSync(mapFile(world, role))) {
    writeMap9(world, role);
  }
}

// ---- facade を介した起動 ----

// feature flag の要点を載せ、両 slot の runner に配置した標準の slot runner を割り当て、検証を通る値を補う
// (supplementFlags は、書かれた runner に実体があればテスト用 runner に置き換えない)。速報クロスチェックが off 以外なら管理 DB を用意する
function defineStandardFlags(world, text) {
  deployStandardRunner(world);
  h.setFlags(world, `${text} BLUE_RUNNER=${SPEC_STANDARD_RUNNER} GREEN_RUNNER=${SPEC_STANDARD_RUNNER}`);
  h.supplementFlags(world);
  if (world.flags.RAPID_CROSSCHECK_MODE !== 'off') {
    h.startManagementDb(world);
  }
}

function launchedSlots(world) {
  return ['blue', 'green'].filter((slot) => world.flags && world.flags[`${slot.toUpperCase()}_MODE`] !== 'off');
}

// facade が起動した標準の slot runner(off でない slot)の終わりを待ち、終了コードを返す(background は facade の終了後も動く)
function waitRunners(world) {
  const statuses = {};
  for (const slot of launchedSlots(world)) {
    const file = `${world.pesRunner}.${slot}.status`;
    h.waitForFile(file);
    statuses[slot] = fs.readFileSync(file, 'utf8').trim();
  }
  world.pesStatuses = statuses;
  return statuses;
}

// ---- runner の直接起動 ----

// facade が runner へ渡すのと同じ環境変数(テストのプロセスの環境は引き継がない)。PATH の先頭は ssh のスタブ(実ホストへ接続しない)
function directEnv(world, role) {
  const env = {
    PATH: h.runnerPath(world),
    RELAY_GATE_CONFIG_DIR: world.configDir,
    RELAY_GATE_ARTIFACT_ROOT: artifactRoot(world),
    RELAY_GATE_LOG_DIR: world.logDir,
    RAPID_CROSSCHECK_MODE: 'off',
    [`${role.toUpperCase()}_IMPL`]: IMPL_VERSIONS[role],
    [`${role.toUpperCase()}_JOB_MAP_CSV`]: mapFile(world, role),
  };
  if (world.pesClockNow) {
    env.RELAY_GATE_NOW = world.pesClockNow;
  }
  if (process.env.TMPDIR) {
    env.TMPDIR = process.env.TMPDIR;
  }
  return env;
}

// 標準の slot runner を runner IF の引数で直接起動する(プロセスの stdout / stderr に出さないことも確かめる)。
// options.extra: --mode の後ろに足す引数 / options.cwd: 作業ディレクトリ / options.params: `--` 以降
function launchDirect(world, role, runId, options = {}) {
  const runner = deployStandardRunner(world);
  world.artifactRoot = artifactRoot(world);
  world.logDir = path.join(world.root, 'logs');
  const mode = role === 'blue' ? 'foreground' : 'background';
  fs.mkdirSync(path.join(runDir(world, runId), role), { recursive: true });
  const args = ['--run-id', runId, '--job-id', 'JOB001', '--role', role, '--mode', mode, ...(options.extra || []), '--', ...(options.params || [])];
  const proc = spawnSync(runner, args, { cwd: options.cwd || world.root, encoding: 'utf8', env: directEnv(world, role) });
  assert.equal(proc.error, undefined, `spawn failed: ${proc.error}`);
  assert.equal(proc.stdout, '', `the runner should not write to stdout\n${proc.stdout}`);
  assert.equal(proc.stderr, '', `the runner should not write to stderr\n${proc.stderr}`);
  world.pesDirect = { role, runId, status: proc.status };
  return world.pesDirect;
}

// ---- 確かめる ----

function logEntries(world, runId) {
  return h.standardRunnerLogEntries(world, runId);
}

function dump(world, runId) {
  const id = runId || world.runId;
  return `--- runner statuses ${JSON.stringify(world.pesStatuses || world.pesDirect || {})}\n--- standard runner log (${id}) ---\n${logEntries(world, id).join('\n')}\n${world.result ? h.dump(world) : ''}`;
}

function readSpecText(world, runId) {
  const file = specFile(world, runId);
  assert.ok(fs.existsSync(file), `execution-spec.json should exist: ${file}\n${dump(world, runId)}`);
  return fs.readFileSync(file, 'utf8');
}

function readSpec(world, runId) {
  return JSON.parse(readSpecText(world, runId));
}

function keyCount(text, key) {
  return (text.match(new RegExp(`"${key}"\\s*:`, 'g')) || []).length;
}

// 実行ログの `{LEVEL} {message}` のうち、message が一致する行がある(level を指定しなければ LEVEL は問わない)
function assertLogMessage(world, runId, message, level) {
  const hit = logEntries(world, runId).some((entry) => {
    const separator = entry.indexOf(' ');
    return entry.slice(separator + 1) === message && (!level || entry.slice(0, separator) === level);
  });
  assert.ok(hit, `execution log should include "${level ? `${level} ` : ''}${message}"\n${dump(world, runId)}`);
}

function assertNoErrorLog(world, runId) {
  const errors = logEntries(world, runId).filter((entry) => entry.startsWith('ERROR '));
  assert.deepEqual(errors, [], `no ERROR line expected\n${dump(world, runId)}`);
}

// slots.<role> が、期待する値を持つ(fixed_params は配列、hang_detect_limit_minutes は数値、'null' は JSON の null)
function assertSlot(slot, expected) {
  for (const [key, value] of Object.entries(expected)) {
    assert.ok(Object.prototype.hasOwnProperty.call(slot, key), `slot should have ${key}: ${JSON.stringify(slot)}`);
    assert.deepEqual(slot[key], value, `slot.${key}`);
  }
}

// ---- run 開始時に自 slot の節を保存する(SPEC-004-03) ----

Given(
  literal(
    'green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version" で、JOB001 行が host=host-green-01 user=batch work_dir=/var/app/work script=/opt/app/bin/job001.sh fixed_params="[""--mode"",""full""]" hang_detect_limit_minutes=60 credential_ref=ssh-key-green map_version=map-v3 である',
  ),
  function () {
    writeMap9(this, 'green');
    assert.equal(
      fs.readFileSync(mapFile(this, 'green'), 'utf8'),
      `${HEADER_9}\nJOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,"[""--mode"",""full""]",60,ssh-key-green,map-v3\n`,
    );
  },
);

Given(literal('feature flag に BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off GREEN_IMPL=green-1.4.0 がある'), function () {
  defineStandardFlags(this, 'BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off GREEN_IMPL=green-1.4.0');
});

When(literal('ジョブスケジューラが relay-gate.sh JOB001 20260830 を実行する'), function () {
  h.runRelayGate(this, ['JOB001', '20260830']);
  waitRunners(this);
});

Then(literal('facade/<run_id>/execution-spec.json が存在する'), function () {
  assert.ok(fs.statSync(specFile(this, h.runDir(this) && this.runId)).isFile(), `execution-spec.json should be a file\n${dump(this)}`);
});

Then(
  literal('run 単位キーは run_id=<run_id> parent_run_id=null job_id=JOB001 params=["20260830"] rapid_crosscheck_mode=off である'),
  function () {
    const spec = readSpec(this, this.runId);
    assert.equal(spec.run_id, this.runId);
    assert.equal(spec.parent_run_id, null);
    assert.equal(spec.job_id, 'JOB001');
    assert.deepEqual(spec.params, ['20260830']);
    assert.equal(spec.rapid_crosscheck_mode, 'off');
  },
);

Then(
  literal(
    'slots.green は mode=foreground host=host-green-01 user=batch script=/opt/app/bin/job001.sh work_dir=/var/app/work fixed_params=["--mode","full"] hang_detect_limit_minutes=60 credential_ref=ssh-key-green map_version=map-v3 impl_version=green-1.4.0 を含む(impl_version は GREEN_IMPL の値)',
  ),
  function () {
    const green = readSpec(this, this.runId).slots.green;
    assert.ok(green, `slots.green should exist\n${dump(this)}`);
    assertSlot(green, {
      mode: 'foreground',
      host: 'host-green-01',
      user: 'batch',
      script: '/opt/app/bin/job001.sh',
      work_dir: '/var/app/work',
      fixed_params: ['--mode', 'full'],
      hang_detect_limit_minutes: 60,
      credential_ref: 'ssh-key-green',
      map_version: 'map-v3',
      impl_version: this.flags.GREEN_IMPL,
    });
    assert.equal(this.flags.GREEN_IMPL, 'green-1.4.0');
  },
);

Then(literal('slots.blue は存在しない'), function () {
  const spec = readSpec(this, this.runId);
  assert.equal(Object.prototype.hasOwnProperty.call(spec.slots, 'blue'), false, `slots.blue should not exist\n${dump(this)}`);
});

// 実行の段(UC「実装スクリプトを実行して Runner Result を出力する」5ebe8db7)ができたので、保留(skipped)を外して前後を判定する
// (docs/impl/latest/43850d68/issues/20261126_083000_cross-uc-scenarios.md の 2 の #1、
//  docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 7)。見るのは 2 つ:
//   - 実装は起動されている(ssh のスタブが 1 回呼ばれ、Runner Result が公開されている)
//   - execution-spec.json の確定(mtime)が、実装の起動の直前に書く started-at.txt と、実装の出力 stdout.log より後でない
//     (保存の成功は実行ログに行が出ないため、ファイルの確定の時刻で前後を見る)
Then(literal('実装スクリプトの起動より前に確定保存されている'), function () {
  assertNoErrorLog(this, this.runId);
  const file = specFile(this, this.runId);
  assert.ok(readSpec(this, this.runId).slots.green, `slots.green should be saved\n${dump(this)}`);
  const roleDir = path.join(runDir(this, this.runId), 'green');
  for (const name of ['started-at.txt', 'stdout.log', 'exitcode.txt']) {
    assert.ok(fs.existsSync(path.join(roleDir, name)), `${name} should exist (the implementation should be started)\n${dump(this)}`);
  }
  assert.equal(h.sshCalls(this).length, 1, `the implementation should be started once through ssh\n${dump(this)}`);
  for (const name of ['started-at.txt', 'stdout.log']) {
    assert.ok(
      fs.statSync(file).mtimeMs <= fs.statSync(path.join(roleDir, name)).mtimeMs,
      `execution-spec.json should be finalized before ${name}\n${dump(this)}`,
    );
  }
});

// ---- ローカル実行と任意列なしのジョブマップでは null で保存する(SPEC-004-04) ----

Given(literal('blue-job-map.csv のヘッダーが "job_id,work_dir,script,fixed_params,hang_detect_limit_minutes" で JOB001 行がある'), function () {
  writeMap(this, 'blue', HEADER_LOCAL_5, [LOCAL_ROW_5.blue]);
});

Given(literal('feature flag に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.9.1 がある'), function () {
  defineStandardFlags(this, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.9.1');
});

Then(literal('slots.blue は host=null user=null credential_ref=null map_version=null impl_version=blue-2.9.1 を含む'), function () {
  waitRunners(this);
  const blue = readSpec(this, h.runDir(this) && this.runId).slots.blue;
  assert.ok(blue, `slots.blue should exist\n${dump(this)}`);
  assertSlot(blue, { host: null, user: null, credential_ref: null, map_version: null, impl_version: 'blue-2.9.1' });
});

// ---- run_id は成果物ディレクトリ名と管理 DB の run_id と同じ値である(SPEC-011-04) ----

Given(literal('feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background がある'), function () {
  // 両 slot のジョブマップは Given に無いため、例示の行で補う(runner が実行先を解決して保存するための前提)
  ensureMap(this, 'blue');
  ensureMap(this, 'green');
  defineStandardFlags(this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background');
});

Then(literal('facade/<run_id>/execution-spec.json の run_id は <run_id> と等しく、parallel_runs.run_id とも等しい'), function () {
  waitRunners(this);
  const spec = readSpec(this, h.runDir(this) && this.runId);
  assert.equal(spec.run_id, this.runId);
  assert.deepEqual(h.dbRows(this, 'SELECT run_id FROM parallel_runs'), [this.runId]);
});

Then(literal('<run_id> は ^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$ に一致する'), function () {
  assert.match(this.runId, h.RUN_ID_PATTERN);
});

// ---- blue と green の両方が保存すると両節が揃う ----

Given(
  literal(
    'feature flag に BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background があり両ジョブマップに JOB001 の行(blue は hang_detect_limit_minutes=0、green は 60)がある',
  ),
  function () {
    writeMap9(this, 'blue', { hang_detect_limit_minutes: '0' });
    writeMap9(this, 'green', { hang_detect_limit_minutes: '60' });
    defineStandardFlags(this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background');
  },
);

When(literal('ジョブスケジューラが relay-gate.sh JOB001 を実行し両 runner が保存を終える'), function () {
  h.runRelayGate(this, ['JOB001']);
  waitRunners(this);
});

Then(
  literal('execution-spec.json に slots.blue(mode=foreground hang_detect_limit_minutes=0)と slots.green(mode=background hang_detect_limit_minutes=60)の両方がある'),
  function () {
    assertNoErrorLog(this, h.runDir(this) && this.runId);
    const text = readSpecText(this, this.runId);
    const spec = JSON.parse(text);
    assertSlot(spec.slots.blue, { mode: 'foreground', hang_detect_limit_minutes: 0 });
    assertSlot(spec.slots.green, { mode: 'background', hang_detect_limit_minutes: 60 });
    assert.equal(keyCount(text, 'blue'), 1, 'slots.blue should appear once');
    assert.equal(keyCount(text, 'green'), 1, 'slots.green should appear once');
  },
);

Then(literal('run 単位キーは 1 組だけで、rapid_crosscheck_mode=background である'), function () {
  const text = readSpecText(this, this.runId);
  for (const key of ['schema_version', 'run_id', 'parent_run_id', 'job_id', 'params', 'rapid_crosscheck_mode', 'slots']) {
    assert.equal(keyCount(text, key), 1, `${key} should appear once\n${text}`);
  }
  assert.equal(JSON.parse(text).rapid_crosscheck_mode, 'background');
});

Then(literal('facade/<run_id>/execution-spec.lock は残っていない'), function () {
  assert.equal(fs.existsSync(path.join(runDir(this, this.runId), 'execution-spec.lock')), false, 'execution-spec.lock should not remain');
});

// ---- 既存の節は上書きしない(SPEC-004-03) ----

Given(literal('run_id=20260830T113000-JOB001-3f9a1c2e の execution-spec.json に slots.green が host=host-green-01 map_version=map-v3 で保存済みである'), function () {
  // 保存済みの状態は、runner に 1 回保存させて作る(手書きの JSON にしない)
  writeMap9(this, 'green');
  launchDirect(this, 'green', RUN_ID);
  assertNoErrorLog(this, RUN_ID);
  const green = readSpec(this, RUN_ID).slots.green;
  assertSlot(green, { host: 'host-green-01', map_version: 'map-v3' });
  this.pesSpecBefore = readSpecText(this, RUN_ID);
});

// 保存済みの状態を作った 1 回目の runner は、実装の実行まで終えて Runner Result を公開している。そのまま同じ run_id で起動すると、
// 二重起動の判定(exitcode.txt が既にある = 既存の値で終える)が先に働き、保存の段まで進まない。仕様の Given どおり
// 「保存の後・公開の前に前回の runner が止まった」状態(started-at.txt だけが残る。通常起動は再実行する)にするため、公開済みの 3 ファイルを消す
Given(literal('Runner Result はまだ公開されていない(前回の runner が保存の後・公開の前に停止した。green/ に exitcode.txt も aborted.txt もまだ無い)'), function () {
  const roleDir = path.join(runDir(this, RUN_ID), 'green');
  for (const name of ['stdout.log', 'stderr.log', 'exitcode.txt']) {
    fs.rmSync(path.join(roleDir, name));
  }
  for (const name of ['exitcode.txt', 'aborted.txt']) {
    assert.equal(fs.existsSync(path.join(roleDir, name)), false, `${name} should not exist`);
  }
  // 保存済みの節はそのまま(消したのは Runner Result だけ)
  assert.equal(readSpecText(this, RUN_ID), this.pesSpecBefore, 'execution-spec.json should be unchanged');
});

Given(literal('その後 green-job-map.csv の JOB001 行を host=host-green-02 map_version=map-v4 に変更した'), function () {
  writeMap9(this, 'green', { host: 'host-green-02', map_version: 'map-v4' });
});

When(literal('同じ run_id で green runner を再度起動する'), function () {
  launchDirect(this, 'green', RUN_ID);
});

Then(literal('slots.green は host=host-green-01 map_version=map-v3 のままで、slots.green は 1 つだけである'), function () {
  const text = readSpecText(this, RUN_ID);
  assertSlot(JSON.parse(text).slots.green, { host: 'host-green-01', map_version: 'map-v3' });
  assert.equal(keyCount(text, 'green'), 1, 'slots.green should appear once');
  assert.equal(text, this.pesSpecBefore, 'execution-spec.json should be unchanged');
});

Then(literal('実行ログに "execution-spec slot already exists run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出る'), function () {
  assertLogMessage(this, RUN_ID, 'execution-spec slot already exists run_id=20260830T113000-JOB001-3f9a1c2e role=green');
});

// ---- 一時ファイル経由で確定保存する(SPEC-003-03) ----

Given(literal('green runner が execution-spec.json を保存しようとしている'), function () {
  ensureMap(this, 'green');
  deployStandardRunner(this);
});

When(literal('保存処理が完了する'), function () {
  launchDirect(this, 'green', RUN_ID);
});

Then(literal('facade/<run_id>/execution-spec.json.tmp と execution-spec.lock は存在しない'), function () {
  assertNoErrorLog(this, RUN_ID);
  assert.equal(fs.existsSync(`${specFile(this, RUN_ID)}.tmp`), false, 'execution-spec.json.tmp should not remain');
  assert.equal(fs.existsSync(path.join(runDir(this, RUN_ID), 'execution-spec.lock')), false, 'execution-spec.lock should not remain');
});

Then(literal('facade/<run_id>/execution-spec.json は完全な JSON である'), function () {
  const text = readSpecText(this, RUN_ID);
  assert.ok(text.endsWith('}\n'), `execution-spec.json should end with the closing brace and a newline\n${text}`);
  const spec = JSON.parse(text);
  assert.equal(spec.run_id, RUN_ID);
  assert.ok(spec.slots && spec.slots.green, `slots.green should exist\n${text}`);
});

// ---- 復元起動では保存しない(SPEC-009-02) ----

Given(literal('background-rerun.sh が新 run_id=20260830T150000-JOB001-9b8c7d6e のディレクトリに元の execution-spec.json をコピーしている'), function () {
  // 暫定注入・契約確定後に削除: 元の execution-spec.json のコピーは「元の execution-spec.json から復元して新しい run_id で起動する」機能の担当で、
  // まだ無い。元の run を runner に保存させ、その execution-spec.json を新しい run_id のディレクトリへ step が写す
  // (根拠: docs/impl/latest/43850d68/issues/20261126_083000_cross-uc-scenarios.md の 2 の #2)
  writeMap9(this, 'green');
  launchDirect(this, 'green', RUN_ID);
  assertNoErrorLog(this, RUN_ID);
  const copy = specFile(this, RESTORE_RUN_ID);
  fs.mkdirSync(path.join(path.dirname(copy), 'green'), { recursive: true });
  fs.copyFileSync(specFile(this, RUN_ID), copy);
  const mtime = new Date('2026-08-30T11:30:01Z');
  fs.utimesSync(copy, mtime, mtime);
  this.pesRestore = { mtimeMs: fs.statSync(copy).mtimeMs, text: fs.readFileSync(copy, 'utf8') };
  // 「ジョブマップを読まない」を観測できるように、復元起動の前にジョブマップを片付ける(読みに行けば実行ログに解決の行が出る)
  fs.rmSync(mapFile(this, 'green'));
});

When(literal('green runner を --execution-spec facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json 付きで起動する'), function () {
  // 文言のパスは成果物の置き場からの相対。成果物の置き場を作業ディレクトリにして、そのまま渡す
  launchDirect(this, 'green', RESTORE_RUN_ID, {
    extra: ['--execution-spec', 'facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json'],
    cwd: artifactRoot(this),
  });
});

Then(literal('runner はジョブマップを読まず、execution-spec.json の更新日時は変わらない'), function () {
  const jobMapLines = logEntries(this, RESTORE_RUN_ID).filter((entry) => entry.includes('job map'));
  assert.deepEqual(jobMapLines, [], `the runner should not read the job map\n${dump(this, RESTORE_RUN_ID)}`);
  const copy = specFile(this, RESTORE_RUN_ID);
  assert.equal(fs.statSync(copy).mtimeMs, this.pesRestore.mtimeMs, `mtime\n${dump(this, RESTORE_RUN_ID)}`);
  assert.equal(fs.readFileSync(copy, 'utf8'), this.pesRestore.text, 'execution-spec.json should be unchanged');
});

// ---- 認証情報の値を保存しない(SPEC-004-03) ----

Given(literal('ジョブマップの credential_ref 列が ssh-key-green である'), function () {
  writeMap9(this, 'green', { credential_ref: 'ssh-key-green' });
});

Given(literal('実行環境に SSH 秘密鍵 /home/batch/.ssh/id_green が存在する'), function () {
  // 暫定注入・契約確定後に削除: テストから実在の /home に書けないため、Scenario の一時ディレクトリの下の home/batch/.ssh/id_green に
  // 鍵の形の内容を置いて読み替える(根拠: 前提 A-016、docs/impl/latest/43850d68/stages/attempt-5/S4_tier-impl.tier-facade.assumptions.yaml。
  // docs/impl/latest/43850d68/issues/20261126_083000_cross-uc-scenarios.md の 2)
  const keyFile = this.sandbox('/home/batch/.ssh/id_green');
  fs.mkdirSync(path.dirname(keyFile), { recursive: true });
  fs.writeFileSync(keyFile, `-----BEGIN OPENSSH PRIVATE KEY-----\n${KEY_BODY}\n-----END OPENSSH PRIVATE KEY-----\n`, { mode: 0o600 });
  this.pesKeyFile = keyFile;
});

When(literal('run を開始する'), function () {
  // run の開始は、ジョブスケジューラが facade.sh を実行すること。feature flag は Given に無いため、green だけを foreground で起動する値で補う
  defineStandardFlags(this, `BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off GREEN_IMPL=${IMPL_VERSIONS.green}`);
  h.runRelayGate(this, ['JOB001']);
  waitRunners(this);
});

Then(
  literal(
    'execution-spec.json に "ssh-key-green" は含まれるが "/home/batch/.ssh/id_green" と鍵の内容は含まれない(credential_ref が参照名なので、relay-gate が鍵パスや鍵の内容を書く経路は無い)',
  ),
  function () {
    const text = readSpecText(this, h.runDir(this) && this.runId);
    assert.equal(JSON.parse(text).slots.green.credential_ref, 'ssh-key-green');
    assert.ok(text.includes('"ssh-key-green"'), `execution-spec.json should include "ssh-key-green"\n${text}`);
    assert.equal(text.includes('/home/batch/.ssh/id_green'), false, `execution-spec.json should not include the key path\n${text}`);
    assert.equal(text.includes(this.pesKeyFile), false, 'execution-spec.json should not include the key path in the test');
    for (const line of fs.readFileSync(this.pesKeyFile, 'utf8').split('\n').filter((entry) => entry !== '')) {
      assert.equal(text.includes(line), false, `execution-spec.json should not include the key line "${line}"`);
    }
  },
);

// ---- 成果物ディレクトリへ書き込めない場合は終了コード 6 で終了する ----

Given(literal('facade/<run_id>/ が読み取り専用である'), function () {
  // ジョブマップは Given に無いため、ローカル実行の行で補う。実装スクリプトは、起動されたら印を残す一時ディレクトリの実スクリプトにする
  // (「実装スクリプトは起動されない」を、実装の実行の段ができた後も意味のある形で確かめる)
  const workDir = this.sandbox('/var/app/work');
  fs.mkdirSync(workDir, { recursive: true });
  this.pesImplScript = h.writeExecutable(this.sandbox('/opt/app/bin/job001.sh'), '#!/usr/bin/env bash\n: >"$0.invoked"\nexit 0\n');
  writeMap(this, 'green', HEADER_LOCAL_5, [`JOB001,${workDir},${this.pesImplScript},[],60`]);
  // role ディレクトリは facade が作るもの(Runner Result の置き場)。run ディレクトリそのものを読み取り専用にする
  deployStandardRunner(this);
  fs.mkdirSync(path.join(runDir(this, RUN_ID), 'green'), { recursive: true });
  fs.chmodSync(runDir(this, RUN_ID), 0o555);
  this.pesReadOnlyDir = runDir(this, RUN_ID);
});

When(literal('green runner が execution-spec.json を保存しようとする'), function () {
  try {
    launchDirect(this, 'green', RUN_ID);
  } finally {
    // 後始末(一時ディレクトリの削除)ができるように、書き込みの権限を戻す
    fs.chmodSync(this.pesReadOnlyDir, 0o755);
  }
});

Then(literal('runner は終了コード 6 で終了する'), function () {
  assert.equal(this.pesDirect.status, 6, `exit code\n${dump(this, RUN_ID)}`);
  // 保存の失敗は実装を実行せずに Runner Result を揃える(exitcode.txt=6。runner の終了コードと同じ値)
  assert.equal(fs.readFileSync(path.join(runDir(this, RUN_ID), 'green', 'exitcode.txt'), 'utf8'), '6\n');
  assert.equal(fs.existsSync(specFile(this, RUN_ID)), false, 'execution-spec.json should not be created');
});

Then(literal('実行ログに "ERROR execution-spec write failed run_id=<run_id> role=green path=<path>" が出る'), function () {
  const prefix = `ERROR execution-spec write failed run_id=${RUN_ID} role=green path=`;
  const lines = logEntries(this, RUN_ID).filter((entry) => entry.startsWith(prefix));
  assert.equal(lines.length, 1, `execution log should include "${prefix}<path>" once\n${dump(this, RUN_ID)}`);
  const shown = lines[0].slice(prefix.length);
  assert.ok(shown.startsWith(`${runDir(this, RUN_ID)}/`), `path should be under the run directory: ${shown}`);
});

Then(literal('実装スクリプトは起動されない'), function () {
  assert.equal(fs.existsSync(`${this.pesImplScript}.invoked`), false, 'the implementation script should not be started');
  // 実装を実行せずに終えた runner の stdout.log は空(Runner Result を揃えるときに空で作る)
  const stdoutLog = path.join(runDir(this, RUN_ID), 'green', 'stdout.log');
  if (fs.existsSync(stdoutLog)) {
    assert.equal(fs.readFileSync(stdoutLog, 'utf8'), '', 'stdout.log should be empty');
  }
});

// ---- 残留した古い lock は強制取得する ----

Given(literal('facade/<run_id>/execution-spec.lock が 120 秒前の mtime で残っている(前回の runner がクラッシュ)'), function () {
  // 経過秒数は、現在時刻を RELAY_GATE_NOW で固定し、lock の mtime をその 120 秒前にして作る(sleep しない)
  ensureMap(this, 'green');
  deployStandardRunner(this);
  this.pesClockNow = '2026-08-30T11:30:00Z';
  const lock = path.join(runDir(this, RUN_ID), 'execution-spec.lock');
  fs.mkdirSync(lock, { recursive: true });
  const mtime = new Date(Date.parse(this.pesClockNow) - 120 * 1000);
  fs.utimesSync(lock, mtime, mtime);
});

When(literal('green runner が保存しようとする'), function () {
  launchDirect(this, 'green', RUN_ID);
});

Then(literal('lock を強制取得して保存を完了し、実行ログに "WARN stale execution-spec lock reclaimed run_id=<run_id> age_seconds=120" が出る'), function () {
  assertNoErrorLog(this, RUN_ID);
  assert.ok(readSpec(this, RUN_ID).slots.green, `slots.green should be saved\n${dump(this, RUN_ID)}`);
  assert.equal(fs.existsSync(path.join(runDir(this, RUN_ID), 'execution-spec.lock')), false, 'execution-spec.lock should not remain');
  // 保存に成功したので実行の段へ進んでいる(実装の代わりの ssh のスタブが終了コード 0 で終わり、exitcode.txt は 0。保存の失敗なら 6)
  assert.equal(this.pesDirect.status, 0, `exit code\n${dump(this, RUN_ID)}`);
  assert.equal(fs.readFileSync(path.join(runDir(this, RUN_ID), 'green', 'exitcode.txt'), 'utf8'), '0\n');
  assertLogMessage(this, RUN_ID, `stale execution-spec lock reclaimed run_id=${RUN_ID} age_seconds=120`, 'WARN');
});
