// ATDD(①)step definition。uc_id=43850d68 / branch_slug=persist-execution-spec(S7 atdd で実装)。
// 対象は uc-map の atdd_scenarios(SPEC-001-01-5 / SPEC-004-03-1 / SPEC-004-03-2 / SPEC-011-04-1)だけ。
// feature 本文(features/atdd/SPEC-001-01.feature / SPEC-004-03.feature / SPEC-011-04.feature)は bootstrap P7 の生成物で、変更しない。
// ここに定義するのは、同じディレクトリの既存の step 定義に一致しない文言だけ(既存の step と同じ文言を再定義しない)。
// 再利用する既存の step(select-slot-mode-and-launch-runners.steps.js): SPEC-004-03-1 の Given「run を開始した」と、
// SPEC-011-04-1 の 3 step すべて(UC「slot 実行モードを選択して runner を起動する」の S7 で実装・合格済み。ここでは再定義しない)。
//   「run を開始した」はテスト用 runner(execution-spec.json を書かない)で facade を起動する。SPEC-004-03-1 では保存の中身を見るため、
//   このファイルの Before(@atdd_SPEC-004-03-1 だけに掛かる)が World に「標準の slot runner で run を開始する」処理を置き、
//   共有の Given はそれがあるときだけそちらを使う(SPEC-011-04-1 の起動は変えない)。
// World と Before / After は configure-feature-flags.steps.js のもの、後始末(After / AfterAll)は select-slot-mode-and-launch-runners.steps.js のものを使う。
//
// I/O 境界は実体で検証する(UC BDD features/uc/steps/persist-execution-spec.steps.js と同じ方式。step ファイルは別の glob で読まれるため、
// UC BDD の step を require すると文言が重なるので、必要な補助だけをここに置く。facade の起動と観測は support/facade-harness.js を使う):
//   - relay-gate を Scenario の一時ディレクトリの /opt/relay-gate に配置し(複製。リポジトリの facade/ には書かない)、
//     その標準の slot runner(runners/standard-runner.sh)を facade.sh から実プロセスとして起動する。
//     暫定注入・契約確定後に削除: 配置した runners/standard-runner.sh の位置に「本物(standard-runner.real.sh へ名前を変えた複製)へ
//     同じ引数で処理を渡し、終了コードを <runner>.<role>.status に記録する」包みを置く。facade が待たない background の runner の
//     終わりを待つためだけに使う(根拠: docs/impl/latest/09730858/issues/20261118_091109_cross-uc-scenarios.md の 4 の案 A と同じ包み)
//   - 保存に成功したかは、成果物(execution-spec.json・lock)と実行ログで判定する。保存の後の段(実装の実行)は 5ebe8db7 が作った。
//     ここでは仕様の例示のホスト名の行を使うため、実行は ssh のスタブ(記録だけして終了コード 0)で終わる。runner と facade の
//     終了コードは、この機能の成功の印にも失敗の印にも使わない(docs/impl/latest/43850d68/issues/20261126_083000_cross-uc-scenarios.md の 2)
//   - SPEC-004-03-2 は、1 回目の runner が公開した Runner Result を消してから再起動する(Given のコメント。
//     docs/impl/latest/5ebe8db7/issues/20261215_161500_resave-scenario-needs-unpublished-state.md)
// この機能は管理 DB に触らない。run は RAPID_CROSSCHECK_MODE=off で開始する。
// リポジトリの中にはファイルを書かない。書くのは World の root(Scenario ごとの一時ディレクトリ)の中だけ。
'use strict';
const { Before, Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const h = require('../../uc/steps/support/facade-harness');

const { literal } = h;

const SPEC_STANDARD_RUNNER = '/opt/relay-gate/runners/standard-runner.sh';
// 配置ディレクトリの複製に写すディレクトリ(標準の slot runner の入口 runners/ と lib/、入口が読む本体の src/)
const DEPLOY_DIRS = ['runners', 'lib', 'src'];
const HEADER_9 = 'job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version';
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
const IMPL_VERSIONS = { blue: 'blue-2.9.1', green: 'green-1.4.0' };
// 鍵ファイルの中身(一時ディレクトリの鍵ファイルに書き、execution-spec.json に現れないことを確かめる)
const KEY_BODY = '-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ-relay-gate-atdd-only\n-----END OPENSSH PRIVATE KEY-----\n';

// 本物の標準の slot runner へ処理を渡し、終了コードを <runner>.<role>.status に書く包み(冒頭コメントの暫定注入。前提 A-013)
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

function mapFile(world, role) {
  return path.join(world.configDir, `${role}-job-map.csv`);
}

// slot ジョブマップ(9 列。実装版の列は無い)を書く。overrides は例示の行の値の差し替え
function writeMap9(world, role, overrides = {}) {
  const row = { ...ROWS_9[role], ...overrides };
  const cells = HEADER_9.split(',').map((column) => (column === 'job_id' ? 'JOB001' : row[column]));
  fs.mkdirSync(world.configDir, { recursive: true });
  fs.writeFileSync(mapFile(world, role), `${HEADER_9}\n${cells.join(',')}\n`);
}

function specFile(world, runId) {
  return path.join(world.artifactRoot, 'facade', runId, 'execution-spec.json');
}

// ---- 起動 ----

// 両 slot(blue=foreground / green=background、速報クロスチェックは off)に配置した標準の slot runner を割り当て、
// 実装版(BLUE_IMPL / GREEN_IMPL)と両ジョブマップを置く
function prepareStandardRun(world) {
  deployStandardRunner(world);
  h.setFlags(
    world,
    `BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=${IMPL_VERSIONS.blue} GREEN_IMPL=${IMPL_VERSIONS.green} ` +
      `BLUE_RUNNER=${SPEC_STANDARD_RUNNER} GREEN_RUNNER=${SPEC_STANDARD_RUNNER}`,
  );
  h.supplementFlags(world);
  for (const role of ['blue', 'green']) {
    if (!fs.existsSync(mapFile(world, role))) {
      writeMap9(world, role);
    }
  }
}

// facade.sh JOB001 20260830 を実行し、両 slot の標準の slot runner の終わりを待つ(background は facade の終了後も動く)
function startStandardRun(world) {
  if (!world.pesRunner) {
    prepareStandardRun(world);
  }
  h.runRelayGate(world, ['JOB001', '20260830']);
  h.runDir(world);
  world.pesStatuses = {};
  for (const role of ['blue', 'green']) {
    const file = `${world.pesRunner}.${role}.status`;
    h.waitForFile(file);
    world.pesStatuses[role] = fs.readFileSync(file, 'utf8').trim();
  }
}

// facade が runner へ渡すのと同じ環境変数(テストのプロセスの環境は引き継がない)。
// PATH の先頭は ssh のスタブ(標準の slot runner は保存の後に実装を実行する。仕様の例示のホスト名へ実際に接続しない。
// features/uc/steps/support/facade-harness.js の runnerPath)
function directEnv(world, role) {
  const env = {
    PATH: h.runnerPath(world),
    RELAY_GATE_CONFIG_DIR: world.configDir,
    RELAY_GATE_ARTIFACT_ROOT: world.artifactRoot,
    RELAY_GATE_LOG_DIR: world.logDir,
    RAPID_CROSSCHECK_MODE: 'off',
    [`${role.toUpperCase()}_IMPL`]: IMPL_VERSIONS[role],
    [`${role.toUpperCase()}_JOB_MAP_CSV`]: mapFile(world, role),
  };
  if (process.env.TMPDIR) {
    env.TMPDIR = process.env.TMPDIR;
  }
  return env;
}

// 同じ run の runner をもう一度起動する。
// 暫定注入・契約確定後に削除: facade は run ごとに新しい run_id を発行するため、同じ run_id での再起動は facade が渡すのと同じ環境変数
// (RAPID_CROSSCHECK_MODE=off と自 slot の *_IMPL を含む)と runner IF の引数で runner を直接起動する
// (根拠: docs/impl/latest/7c41c7cd/issues/20261123_142047_cross-uc-scenarios.md の 5、
//  docs/impl/latest/43850d68/issues/20261126_094000_direct-runner-needs-rapid-crosscheck-mode.md)
function relaunchSameRun(world, role) {
  const mode = role === 'blue' ? 'foreground' : 'background';
  const args = ['--run-id', world.runId, '--job-id', 'JOB001', '--role', role, '--mode', mode, '--', '20260830'];
  const proc = spawnSync(world.pesRunner, args, { cwd: world.root, encoding: 'utf8', env: directEnv(world, role) });
  assert.equal(proc.error, undefined, `spawn failed: ${proc.error}`);
  return proc.status;
}

// ---- 確かめる ----

function logEntries(world) {
  return h.standardRunnerLogEntries(world, world.runId);
}

function dump(world) {
  return `--- runner statuses ${JSON.stringify(world.pesStatuses || {})}\n--- standard runner log (${world.runId}) ---\n${logEntries(world).join('\n')}\n${world.result ? h.dump(world) : ''}`;
}

function assertNoErrorLog(world) {
  const errors = logEntries(world).filter((entry) => entry.startsWith('ERROR '));
  assert.deepEqual(errors, [], `no ERROR line expected\n${dump(world)}`);
}

function readSpecText(world) {
  const file = specFile(world, world.runId);
  assert.ok(fs.existsSync(file), `execution-spec.json should exist: ${file}\n${dump(world)}`);
  return fs.readFileSync(file, 'utf8');
}

// 保存が完了している(ERROR の行が無い・lock が外れている・一時ファイルが残っていない・完全な JSON で両 slot の節がある)
function assertSaved(world) {
  assertNoErrorLog(world);
  const dir = path.join(world.artifactRoot, 'facade', world.runId);
  assert.equal(spawnSync('flock', ['-n', path.join(dir, 'execution-spec.lock'), 'true']).status, 0, `execution-spec.lock should be released\n${dump(world)}`);
  assert.ok(!fs.existsSync(path.join(dir, 'execution-spec.json.tmp')), `execution-spec.json.tmp should not remain\n${dump(world)}`);
  const spec = JSON.parse(readSpecText(world));
  for (const role of ['blue', 'green']) {
    assert.ok(spec.slots && spec.slots[role], `slots.${role} should be saved\n${dump(world)}`);
  }
  return spec;
}

function assertSlot(slot, expected, role) {
  for (const [key, value] of Object.entries(expected)) {
    assert.ok(Object.prototype.hasOwnProperty.call(slot, key), `slots.${role} should have ${key}: ${JSON.stringify(slot)}`);
    assert.deepEqual(slot[key], value, `slots.${role}.${key}`);
  }
}

// ---- 共有の Given「run を開始した」の起動の切り替え(冒頭コメント) ----

Before({ tags: '@atdd_SPEC-004-03-1' }, function () {
  this.startRunOverride = () => {
    prepareStandardRun(this);
    // 実行環境に鍵ファイルがあっても、execution-spec.json には参照名(credential_ref)だけが残ることを見る。
    // 暫定注入・契約確定後に削除: 実在の /home に書けないため、鍵ファイルは一時ディレクトリの下の home/batch/.ssh/id_green に置く
    // (前提 A-016、docs/impl/latest/43850d68/stages/attempt-5/S4_tier-impl.tier-facade.assumptions.yaml)
    this.pesKeyFile = this.sandbox('/home/batch/.ssh/id_green');
    fs.mkdirSync(path.dirname(this.pesKeyFile), { recursive: true });
    fs.writeFileSync(this.pesKeyFile, KEY_BODY, { mode: 0o600 });
    startStandardRun(this);
  };
});

// ---- SPEC-001-01-5(@atdd_SPEC-001-01-5) ----

Given(literal('BLUE_IMPL / GREEN_IMPL が設定されている'), function () {
  prepareStandardRun(this);
  assert.equal(this.flags.BLUE_IMPL, IMPL_VERSIONS.blue);
  assert.equal(this.flags.GREEN_IMPL, IMPL_VERSIONS.green);
});

When(literal('run を開始する'), function () {
  startStandardRun(this);
});

Then(literal('execution-spec.json の実装版は BLUE_IMPL / GREEN_IMPL の値を出所とし、ジョブマップに実装版の列を要求しない'), function () {
  const spec = assertSaved(this);
  assert.equal(spec.slots.blue.impl_version, this.flags.BLUE_IMPL);
  assert.equal(spec.slots.green.impl_version, this.flags.GREEN_IMPL);
  // ジョブマップ(両 slot)には実装版の列も実装版の値も無い。それでも保存できている
  for (const role of ['blue', 'green']) {
    const text = fs.readFileSync(mapFile(this, role), 'utf8');
    const header = text.split('\n')[0].split(',');
    assert.deepEqual(header.filter((column) => /impl/i.test(column)), [], `${role}-job-map.csv must not have an implementation version column`);
    assert.ok(!text.includes(IMPL_VERSIONS.blue) && !text.includes(IMPL_VERSIONS.green), `${role}-job-map.csv must not carry the implementation version`);
  }
});

// ---- SPEC-004-03-1(@atdd_SPEC-004-03-1。Given は共有の「run を開始した」) ----

When(literal('facade/<run_id>/execution-spec.json を確認する'), function () {
  assert.ok(this.pesRunner, 'the run should be started with the standard slot runner');
  this.pesSpec = assertSaved(this);
  this.pesSpecText = readSpecText(this);
});

Then(literal('解決済みの実行設定・追加引数・マップ版・実装版・role ごとの hang_detect_limit_minutes が記録され、認証情報の値は含まれない'), function () {
  const spec = this.pesSpec;
  assert.equal(spec.run_id, this.runId);
  assert.equal(spec.job_id, 'JOB001');
  assert.deepEqual(spec.params, ['20260830']);
  assertSlot(
    spec.slots.blue,
    {
      mode: 'foreground', host: 'host-blue-01', user: 'batch', script: '/opt/legacy/bin/job001.sh', work_dir: '/var/legacy/work',
      fixed_params: [], hang_detect_limit_minutes: 0, credential_ref: 'ssh-key-blue', map_version: 'map-v3', impl_version: IMPL_VERSIONS.blue,
    },
    'blue',
  );
  assertSlot(
    spec.slots.green,
    {
      mode: 'background', host: 'host-green-01', user: 'batch', script: '/opt/app/bin/job001.sh', work_dir: '/var/app/work',
      fixed_params: ['--mode', 'full'], hang_detect_limit_minutes: 60, credential_ref: 'ssh-key-green', map_version: 'map-v3',
      impl_version: IMPL_VERSIONS.green,
    },
    'green',
  );
  // 認証情報は参照名だけ。鍵ファイルのパス・各行は含まれない
  const text = this.pesSpecText;
  assert.ok(!text.includes('/home/batch/.ssh/id_green') && !text.includes(this.pesKeyFile), 'execution-spec.json must not include the key path');
  for (const line of KEY_BODY.split('\n').filter(Boolean)) {
    assert.ok(!text.includes(line), `execution-spec.json must not include the key content: ${line}`);
  }
  for (const pattern of [/pass(word)?/i, /secret/i, /token/i, /PRIVATE KEY/]) {
    assert.ok(!pattern.test(text), `execution-spec.json must not contain ${pattern}`);
  }
});

// ---- SPEC-004-03-2(@atdd_SPEC-004-03-2) ----

Given(literal('run 開始後にジョブマップを変更した'), function () {
  startStandardRun(this);
  assertSaved(this);
  const file = specFile(this, this.runId);
  this.pesBefore = { text: fs.readFileSync(file, 'utf8'), mtimeMs: fs.statSync(file).mtimeMs };
  // 1 回目の runner は実装の実行まで終えて Runner Result を公開している。そのまま同じ run_id で起動すると、二重起動の判定
  // (exitcode.txt が既にある = 既存の値で終える)が先に働き、保存の段まで進まない。この Scenario が見るのは保存の段の「上書きしない」
  // なので、「保存の後、Runner Result の公開の前に前回の runner が止まった」状態(started-at.txt だけが残る。通常起動は再実行する)に
  // して再起動させる(UC BDD features/uc/steps/persist-execution-spec.steps.js と同じ読み替え。
  // 根拠: docs/impl/latest/5ebe8db7/issues/20261215_161500_resave-scenario-needs-unpublished-state.md)
  for (const role of ['blue', 'green']) {
    for (const name of ['stdout.log', 'stderr.log', 'exitcode.txt']) {
      fs.rmSync(path.join(this.artifactRoot, 'facade', this.runId, role, name));
    }
  }
  // 両 slot の JOB001 行の実行先とマップ版を変える
  writeMap9(this, 'blue', { host: 'host-blue-02', map_version: 'map-v4' });
  writeMap9(this, 'green', { host: 'host-green-02', map_version: 'map-v4' });
  // 変更後に、同じ run の runner がもう一度保存の段を通る(冒頭の relaunchSameRun の暫定注入)
  this.pesRelaunch = {};
  for (const role of ['blue', 'green']) {
    this.pesRelaunch[role] = relaunchSameRun(this, role);
  }
});

When(literal('同じ run の execution-spec.json を確認する'), function () {
  const file = specFile(this, this.runId);
  this.pesAfter = { text: readSpecText(this), mtimeMs: fs.statSync(file).mtimeMs };
});

Then(literal('変更前の内容のまま上書きされていない'), function () {
  assert.equal(this.pesAfter.text, this.pesBefore.text, `execution-spec.json must not be overwritten\n${dump(this)}`);
  assert.equal(this.pesAfter.mtimeMs, this.pesBefore.mtimeMs, 'execution-spec.json must not be rewritten');
  const spec = JSON.parse(this.pesAfter.text);
  assert.equal(spec.slots.blue.host, 'host-blue-01');
  assert.equal(spec.slots.green.host, 'host-green-01');
  assert.equal(spec.slots.green.map_version, 'map-v3');
  // 変更後の値そのもの(実行先とマップ版)で判定する。'-02' だけで探すと、run_id や時刻に含まれる日付(毎月 2 日・2 月)に一致して誤って落ちる
  for (const changed of ['map-v4', 'host-blue-02', 'host-green-02']) {
    assert.ok(!this.pesAfter.text.includes(changed), `changed job map value must not be saved: ${changed}`);
  }
  // 再起動した runner は保存の段を既にある節として通り過ぎ、ERROR にはならない
  assertNoErrorLog(this);
  for (const role of ['blue', 'green']) {
    const expected = `execution-spec slot already exists run_id=${this.runId} role=${role}`;
    const hit = logEntries(this).some((entry) => entry.slice(entry.indexOf(' ') + 1) === expected);
    assert.ok(hit, `execution log should include "${expected}"\n${dump(this)}`);
  }
});
