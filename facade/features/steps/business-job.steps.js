// tier BDD(③)step definition。UC「業務ジョブの実行結果を確認する」(uc_id=052abe8b)と「切り替えた運用モードで業務ジョブを実行する」(uc_id=15a5e2db)の tier-facade。
// facade.sh の Scenario は、select-slot-mode-and-launch-runners.steps.js の「`facade.sh JOB001` を実行する」と起動の補助(runFacadeJob)を使う。
// relay-gate.sh の Scenario は、起動スクリプトの複製を置いて実プロセスで動かす features/uc/steps/support の補助を使う。
// World と Before / After は configure-feature-flags.steps.js のものを使う。リポジトリの中にはファイルを書かない。
'use strict';
const { Given, When, Then, After } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const pg = require('./support/temp-postgres');
const verification = require('./support/verification');
const h = require('../../../features/uc/steps/support/facade-harness');
const live = require('../../../features/uc/steps/support/live-run');
const container = require('../../../features/uc/steps/support/container-run');

const { literal } = h;
const LONG = { timeout: 60000 };
const BLUE_ONLY = 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off';
const PARALLEL = 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off';

// ---- facade.sh ----

// 標準出力に text を書いて 0 で終わる、slot のスタブ
function assignStub(world, slot, text = '') {
  const file = h.writeExecutable(path.join(world.workDir, `${slot}-says.sh`), [
    '#!/usr/bin/env bash', 'if [ "${1:-}" = "--help" ]; then echo "runner-if-version=1"; exit 0; fi', 'echo "$*" >>"$0.invoked"',
    `dir="$RELAY_GATE_ARTIFACT_ROOT/facade/$2/${slot}"`, 'date -u +%Y-%m-%dT%H:%M:%SZ >"$dir/started-at.txt"',
    `printf '%s' '${text}' >"$dir/stdout.log"; : >"$dir/stderr.log"; echo 0 >"$dir/exitcode.txt"`, '',
  ].join('\n'));
  world.flags = { ...world.flags, [`${slot.toUpperCase()}_IMPL`]: `${slot}-1`, [`${slot.toUpperCase()}_RUNNER`]: file };
}

function setModes(world, blue, green, rapid) {
  Object.assign(world.flags, { BLUE_MODE: blue, GREEN_MODE: green, RAPID_CROSSCHECK_MODE: rapid });
}

const invokedCount = (world, slot) => h.invocations(path.join(world.workDir, `${slot}-says.sh`)).length;

// 2 回目以降の実行も、検証の受け持ちが終わるのを待つ
function runFacade(world) {
  world.runFacadeJob(['JOB001']);
  fs.readdirSync(path.join(world.artifactRoot, 'facade')).forEach((runId) => verification.waitVerification(world.artifactRoot, runId));
}

const facadeLog = (world) => fs.readFileSync(path.join(world.logDir, 'facade.sh.log'), 'utf8').split('\n');

Given(literal('スタブ runner は blue/stdout.log に "blue ok"、green/stdout.log に "green ok" を書き、両 slot とも stderr.log(空)と exitcode.txt に 0 を書く'), function () {
  assignStub(this, 'blue', 'blue ok');
  assignStub(this, 'green', 'green ok');
});

Then(literal('stdout は "blue ok" のみで、"green ok" と "run_id" と "info:" を含まない'), function () {
  assert.deepEqual(this.result, { status: 0, stdout: 'blue ok', stderr: '' });
  verification.waitVerification(this.artifactRoot, this.runId);
  assert.equal(invokedCount(this, 'green'), 1);
});

Given(literal('feature-flag.env を BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off に変更した'), function () {
  this.flags = {};
  setModes(this, 'off', 'foreground', 'off');
});

Given(literal('スタブ runner は green/stdout.log に "green ok"、stderr.log(空)、exitcode.txt に 0 を書く'), function () {
  assignStub(this, 'green', 'green ok');
});

Then(literal('stdout は "green ok"、stderr は空、終了コードは 0 である'), function () {
  assert.deepEqual(this.result, { status: 0, stdout: 'green ok', stderr: '' });
});

for (const end of ['がある', 'である']) {
  Given(literal(`feature-flag.env ${end === "がある" ? "に" : "が"} BLUE_MODE=foreground GREEN_MODE=foreground ${end}`), function () {
    assignStub(this, 'blue');
    assignStub(this, 'green');
    setModes(this, 'foreground', 'foreground', 'off');
  });
}

Then(literal('終了コード 2 で stderr の 1 行目は "error: " で始まる'), function () {
  assert.equal(this.result.status, 2);
  assert.ok(this.result.stderr.startsWith('error: '), this.result.stderr);
});

Then(literal('終了コード 2 で、blue / green のスタブはどちらも起動されない'), function () {
  assert.equal(this.result.status, 2);
  assert.deepEqual([invokedCount(this, 'blue'), invokedCount(this, 'green')], [0, 0]);
});

Given(literal('スタブ runner が blue/stdout.log に "blue"、green/stdout.log に "green" を書き exitcode.txt に 0 を書く'), function () {
  assignStub(this, 'blue', 'blue');
  assignStub(this, 'green', 'green');
});

Given(literal('feature-flag.env が BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.3.1 GREEN_IMPL=green-1.4.0(両 RUNNER はスタブ)である'), function () {
  setModes(this, 'foreground', 'background', 'off');
  Object.assign(this.flags, { BLUE_IMPL: 'blue-2.3.1', GREEN_IMPL: 'green-1.4.0' });
});

Then(literal('stdout は "blue" である'), function () {
  assert.equal(this.result.stdout, 'blue');
});

When(literal('feature-flag.env を BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off に書き換えて `facade.sh JOB001` を実行する'), LONG, function () {
  this.blueCount = invokedCount(this, 'blue');
  setModes(this, 'off', 'foreground', 'off');
  runFacade(this);
});

Then(literal('stdout は "green" であり、blue のスタブは起動されない'), function () {
  assert.equal(this.result.stdout, 'green');
  assert.deepEqual([this.blueCount, invokedCount(this, 'blue')], [1, 1]);
});

Given(literal('feature-flag.env が BLUE_MODE=background GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off である'), function () {
  assignStub(this, 'blue');
  assignStub(this, 'green');
  setModes(this, 'background', 'foreground', 'off');
});

Then(literal('RELAY_GATE_LOG_DIR/facade.sh.log に "operation_mode=custom" と "blue_impl=" "green_impl=" を含む行が出る'), function () {
  assert.ok(facadeLog(this).some((line) => line.includes('operation_mode=custom') && line.includes('blue_impl=blue-1') && line.includes('green_impl=green-1')));
});

Then(literal('feature-flag.env を RAPID_CROSSCHECK_MODE=background(管理 DB あり。RAPID_CROSSCHECK_RUNNER / RAPID_CROSSCHECK_WORKER を設定)にして実行すると "operation_mode=next_gen_parallel" が出る'), LONG, function () {
  this.db = pg.createDatabase();
  verification.installStatusHistory(this.db);
  this.pgServiceFile = path.join(this.workDir, 'pg_service.conf');
  pg.writeServiceFile(this.pgServiceFile, h.CONN_REF, this.db);
  fs.writeFileSync(path.join(this.configDir, 'rapid-crosscheck.env'), `RAPID_DB_CONN_REF=${h.CONN_REF}\n`);
  const crosscheck = h.writeExecutable(path.join(this.workDir, 'crosscheck.sh'), '#!/usr/bin/env bash\nexit 0\n');
  Object.assign(this.flags, { RAPID_CROSSCHECK_MODE: 'background', RAPID_CROSSCHECK_RUNNER: crosscheck, RAPID_CROSSCHECK_WORKER: crosscheck });
  runFacade(this);
  assert.equal(this.result.status, 0, this.result.stderr);
  assert.ok(facadeLog(this).some((line) => line.includes('operation_mode=next_gen_parallel')));
});

// ---- relay-gate.sh ----

// features/uc/steps/support の補助が使う World の代わり。置き場は、この Scenario の一時ディレクトリの下
function launcherOf(world) {
  if (!world.launcher) {
    const root = path.join(world.workDir, 'launch');
    world.launcher = {
      root,
      configDir: world.configDir,
      sandbox: (specPath) => path.join(root, specPath),
      unsandbox: (text) => text.split(root).join(''),
    };
    fs.mkdirSync(root);
  }
  return world.launcher;
}

After(function () {
  if (this.launcher) {
    h.cleanup(this.launcher);
  }
});

const runPath = (w, name) => path.join(w.artifactRoot, 'facade', w.runId, name);

Given(literal('relay-gate.env に VERIFICATION=on があり、green のスタブは終わらない'), function () {
  const w = launcherOf(this);
  h.setFlags(w, PARALLEL);
  h.supplementFlags(w);
  h.setSlotBehavior(w, 'green', h.HOLD);
});

When(literal('`relay-gate.sh JOB001 20260830` を実行し、blue のスタブが 5 で終わる'), LONG, function () {
  const w = this.launcher;
  h.setSlotBehavior(w, 'blue', { kind: 'result', code: 5 });
  const startedAt = Date.now();
  h.runRelayGate(w, ['JOB001', '20260830']);
  this.elapsedMs = w.facadeEndedAtMs - startedAt;
  assert.ok(fs.readFileSync(path.join(w.root, 'launcher/relay-gate.env'), 'utf8').includes('VERIFICATION=on\n'));
});

Then(literal('終了コード 5 で 10 秒以内に終わり、blue と green の起動記録の --run-id は同じ値で、received.txt がある'), function () {
  const w = this.launcher;
  h.assertExit(w, 5);
  assert.ok(this.elapsedMs <= 10000);
  for (const [slot, mode] of [['blue', 'foreground'], ['green', 'background']]) {
    assert.deepEqual(h.startedInvocations(h.runnerOf(w, slot)), [`--run-id ${w.runId} --job-id JOB001 --role ${slot} --mode ${mode} -- 20260830`]);
  }
  assert.ok(fs.existsSync(runPath(w, 'received.txt')));
});

// 「30 秒後」は、強制終了のあとに実装が終わることを表す。テストでは、合図で終わらせる
Given(literal('relay-gate.env に LAUNCH_WITH=host があり、blue の実装は 30 秒後に 5 で終わる'), function () {
  container.defineJob(launcherOf(this), BLUE_ONLY, [live.WAIT_FOR_GO, 'echo done', 'exit 5']);
});

function startImplementation(w) {
  container.startRelayGate(w);
  live.waitStarted(w, 'blue');
  live.waitUntil(() => container.roleFile(w, 'impl-process.txt') !== null, 'impl-process.txt');
  [w.runId] = live.runIds(w);
}

When(literal('`relay-gate.sh JOB001` を実行し、実装の実行中に facade.sh だけへ KILL を送る'), LONG, async function () {
  const w = this.launcher;
  startImplementation(w);
  container.killFacade(w);
  await new Promise((resolve) => setTimeout(resolve, 2000));
  this.waited = w.containerRun.child.exitCode === null;
  live.letFinish(w, 'blue');
  await container.finish(w);
});

Then(literal('relay-gate.sh は実装が終わるまで待ち、終了コード 5 で終わる'), function () {
  assert.ok(this.waited);
  assert.equal(this.launcher.result.status, 5, this.launcher.result.stderr);
});

Then(literal('標準エラーに "error: relay interrupted; output is kept" を含む 1 行があり、received.txt がある'), function () {
  container.assertInterrupted(this.launcher, 5);
  assert.ok(fs.existsSync(runPath(this.launcher, 'received.txt')));
});

Given(literal('relay-gate.env に LAUNCH_WITH=host があり、blue の実装が実行中である'), LONG, function () {
  const w = launcherOf(this);
  container.defineJob(w, BLUE_ONLY, [live.WAIT_FOR_GO, 'exit 0']);
  startImplementation(w);
});

When(literal('facade.sh と runner と実装のすべてへ KILL を送る'), LONG, async function () {
  const w = this.launcher;
  container.killFacade(w);
  container.killRunner(w);
  process.kill(-live.implementationGroup(w, w.runId, 'blue'), 'SIGKILL');
  await container.finish(w);
});

Then(literal('relay-gate.sh は終了コード 6 で終わり、標準エラーの最後の行は "relay-gate: status=error" で始まる'), function () {
  const { status, stderr } = this.launcher.result;
  assert.equal(status, 6);
  assert.match(stderr.trimEnd().split('\n').at(-1), /^relay-gate: status=error /);
});

// 受け取った引数を 1 つずつ控えて、foreground なら 0 で終わる実行の跡を残すスタブ(facade.sh と podman の代わり)
function recorder(file) {
  h.writeExecutable(file, [
    '#!/usr/bin/env bash', 'case " $* " in *" --only background "*) mode=background ;; *) mode=foreground ;; esac',
    '[ "$mode" = background ] || printf "%s\\0" "$@" >"$0.args"', '[[ " $* " =~ \\ --run-id\\ ([^ ]+)\\  ]] || exit 0',
    'dir="$RELAY_GATE_ARTIFACT_ROOT/facade/${BASH_REMATCH[1]}/blue"', '[ "$mode" = background ] || { mkdir -p "$dir"; echo x >"$dir/started-at.txt"; }', '',
  ].join('\n'));
  return () => fs.readFileSync(`${file}.args`, 'utf8').split('\0').slice(0, -1);
}

const CONTAINER_ARGS = ['--volume=/srv/a b:/data', '--env=X=$HOME', '--network=none'];

Given(literal('relay-gate.env の LAUNCH_WITH を podman にし、podman をコンテナの引数を記録するスタブに置き換えた'), function () {
  const w = launcherOf(this);
  container.defineJob(w, BLUE_ONLY, ['exit 0']);
  this.facadeArgs = recorder(path.join(w.root, 'recorded-home/facade.sh'));
  h.runRelayGate(w, ['JOB001', '20260830'], { home: path.join(w.root, 'recorded-home') });
  container.useContainers(w);
  this.podmanArgs = recorder(path.join(container.binDir(w), 'podman'));
  fs.writeFileSync(path.join(w.root, 'launcher/args'), `${CONTAINER_ARGS.join('\n')}\n`);
  fs.appendFileSync(path.join(w.root, 'launcher/relay-gate.env'), `CONTAINER_ARGS_FILE=${path.join(w.root, 'launcher/args')}\n`);
});

When(literal('`relay-gate.sh JOB001 20260830` を実行する'), LONG, async function () {
  container.startRelayGate(this.launcher, ['JOB001', '20260830']);
  await container.finish(this.launcher);
});

Then(literal('コンテナの最初のプロセスは entrypoint.sh で、その引数の JOB_ID と PARAM は、LAUNCH_WITH=host のときに facade.sh へ渡る値と同一である'), function () {
  const args = this.podmanArgs();
  assert.equal(this.launcher.result.status, 0, this.launcher.result.stderr);
  assert.ok(args.includes('--entrypoint=/opt/relay-gate/facade/bin/entrypoint.sh'), args.join('\n'));
  const jobOf = (list) => list.slice(list.indexOf('--only') + 2);
  assert.deepEqual(jobOf(this.facadeArgs()), ['JOB001', '20260830']);
  assert.deepEqual(jobOf(args), jobOf(this.facadeArgs()));
});

Then(literal('CONTAINER_ARGS_FILE の各行は、コンテナを作るコマンドの引数に 1 つずつ入っている'), function () {
  const args = this.podmanArgs();
  assert.deepEqual(args.slice(args.indexOf(CONTAINER_ARGS[0]), args.indexOf(CONTAINER_ARGS[0]) + CONTAINER_ARGS.length), CONTAINER_ARGS);
});

Given(literal('検証の起動(コンテナでは、検証用のコンテナを作るコマンド)が失敗する'), function () {
  const w = launcherOf(this);
  container.defineJob(w, PARALLEL, ['echo out', 'exit 0']);
  container.useContainers(w);
  const podman = path.join(container.binDir(w), 'podman');
  fs.renameSync(podman, `${podman}.works`);
  h.writeExecutable(podman, [
    '#!/usr/bin/env bash', 'case " $* " in *" --only background "*) echo refused >>"$0.refused"; echo "Error: no such image" >&2; exit 125 ;; esac', 'exec "$0.works" "$@"', '',
  ].join('\n'));
  this.refused = `${podman}.refused`;
});

When(literal('`relay-gate.sh JOB001` を実行し、blue のスタブが 0 で終わる'), LONG, async function () {
  container.startRelayGate(this.launcher);
  await container.finish(this.launcher);
});

Then(literal('終了コード 0 で終わり、標準出力は blue のスタブの出力と同一である'), function () {
  live.waitUntil(() => fs.existsSync(this.refused), 'the verification container to be refused');
  assert.deepEqual([this.launcher.result.status, this.launcher.result.stdout], [0, 'out\n'], this.launcher.result.stderr);
  assert.deepEqual(live.starts(this.launcher, 'green'), []);
});
