// 業務ジョブの入口 relay-gate.sh を実プロセスとして起動する統合テストの補助(UC BDD と ATDD の step が共有する。step も hook も登録しない)。
// 対象: UC「slot 実行モードを選択して runner を起動する」(uc_id=09730858)と、facade.sh や標準の slot runner を起動するほかの UC の Scenario。
// cucumber の読込対象のディレクトリ(features/uc/steps/)にあるが、@cucumber/cucumber を require しない。
// features/atdd/steps/ からは相対パスの require で使う(複製しない)。
//
// I/O 境界は実体で検証する:
//   - 業務ジョブの入口 relay-gate.sh(facade/bin/relay-gate.sh の複製と relay-gate.env)を実プロセスとして起動する。
//     起動先はコンテナなし(LAUNCH_WITH=host)。relay-gate.sh が facade.sh(環境変数 RELAY_GATE_HOME のディレクトリ)を呼ぶ
//   - 検証の受け持ち(facade.sh --only background)は本番と切り離して動くため、relay-gate.sh の終了後に、その終わり
//     (background のテスト用 runner が動き続ける Scenario では、起動と管理 DB への登録)を待ってから判定に進む
//   - runner は 2 種類を使い分ける:
//       (a) Scenario の一時ディレクトリ(World の root)に置く実スクリプトのテスト用 runner。runner IF に従う自作の runner の代わりで、
//           起動引数・環境変数・起動の順を記録し、Runner Result の 3 ファイルを書く。facade の起動のしかたを見る Scenario が使う
//       (b) 標準の slot runner(一時ディレクトリの /opt/relay-gate に複製した runners/standard-runner.sh)。ジョブマップの解決・
//           execution-spec.json の保存・実装の実行・Runner Result の公開までを本物が行う(deployStandardRunner)
//   - 実ホストへ接続しない: runner を起動する環境の PATH の先頭には、必ず ssh のスタブを置く(runnerPath。facadeEnv も同じ)。
//     仕様の例示のホスト名(host-green-01 など)の行を標準の slot runner が実行しても、スタブが起動引数を記録するだけで終わる。
//     ローカルの sshd も使わない(docs/impl/latest/5ebe8db7/issues/20261215_150000_cross-uc-scenarios.md の 5)
//   - 管理 DB は initdb + pg_ctl の一時 PostgreSQL(facade/features/steps/support/temp-postgres.js を再利用)。常設のサービスに接続しない
//   - 暫定注入・契約確定後に削除: 参照名(RAPID_DB_CONN_REF=mgmt-db)を一時の pg_service.conf(環境変数 PGSERVICEFILE)で
//     一時 PostgreSQL に結び付ける。参照名の解決方法は仕様に無く、実装者の前提 A-001
//     (docs/impl/latest/09730858/stages/attempt-3/S4_tier-impl.tier-facade.assumptions.yaml)に合わせている
// リポジトリの中にはファイルを書かない。書くのは World の root(Scenario ごとの一時ディレクトリ)の中だけ。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const pg = require('../../../../facade/features/steps/support/temp-postgres');
const verification = require('../../../../facade/features/steps/support/verification');
const live = require('./live-run');

const REPO_ROOT = path.resolve(__dirname, '../../../..');
const FACADE_HOME = path.join(REPO_ROOT, 'facade');
const FACADE_BIN = path.join(FACADE_HOME, 'bin');
const FACADE_SH = path.join(FACADE_BIN, 'facade.sh');
const CONN_REF = 'mgmt-db';
const RUN_ID_PATTERN = /^[0-9]{8}T[0-9]{6}-JOB001-[0-9a-f]{8}$/;
const SPEC_RUNNER_DIR = '/opt/relay-gate/runners';
const SPEC_HOME = '/opt/relay-gate';
// facade が background を待ってしまったときに、テストが長時間止まらないための打ち切り(判定の対象ではない)
const FACADE_SPAWN_TIMEOUT_MS = 120000;

function literal(text) {
  return new RegExp('^' + text.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&') + '$');
}

function writeExecutable(file, body) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, body, { mode: 0o755 });
  return file;
}

function sleepMs(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

// facade の終了後も動く background の runner が書くファイルを待つ(上限 10 秒。出なければ失敗)
function waitForFile(file) {
  for (let i = 0; i < 100; i += 1) {
    if (fs.existsSync(file)) {
      return;
    }
    sleepMs(100);
  }
  throw new Error(`timed out waiting for ${file}`);
}

// ---- テスト用 runner ----
// --help には runner-if-version=1 を返す。runner IF で起動されると、自分の PID を <runner>.self、起動引数を <runner>.invoked
// (1 起動 1 行)、環境変数を <runner>.env に記録し、facade が作った role ディレクトリに started-at.txt を書く。
// behavior:
//   { kind: 'result', code, delaySec } … delaySec 秒待ってから Runner Result の 3 ファイル(exitcode.txt=code)を書いて終わる
//   { kind: 'hold', sec }              … PID を <runner>.pid に書いて exec sleep <sec>(exitcode.txt は書かない。cleanup が止める)
// role ディレクトリは作らない(作るのは facade。無ければ started-at.txt を書けず、判定が失敗する)
function runnerBody(behavior) {
  const lines = [
    '#!/usr/bin/env bash',
    'if [ "${1:-}" = "--help" ]; then echo "usage: test-runner.sh"; echo "runner-if-version=1"; exit 0; fi',
    'printf "%s\\n" "$$" >"$0.self"',
    'printf "%s\\n" "$*" >>"$0.invoked"',
    'env >"$0.env"',
    'run_id=""; role=""',
    'while [ "$#" -gt 0 ]; do case "$1" in --run-id) run_id="$2"; shift 2 ;; --role) role="$2"; shift 2 ;; --) break ;; *) shift ;; esac; done',
    'dir="$RELAY_GATE_ARTIFACT_ROOT/facade/$run_id/$role"',
    'date "+%Y-%m-%dT%H:%M:%S" >"$dir/started-at.txt"',
  ];
  if (behavior.kind === 'hold') {
    lines.push('printf "%s\\n" "$$" >"$0.pid"', ': >"$0.ready"', `exec sleep ${behavior.sec}`);
  } else {
    lines.push(': >"$0.ready"');
    if (behavior.delaySec) {
      lines.push(`sleep ${behavior.delaySec}`);
    }
    lines.push(
      ': >"$dir/stdout.log"; : >"$dir/stderr.log"',
      `echo ${behavior.code || 0} >"$dir/exitcode.txt.tmp" && mv "$dir/exitcode.txt.tmp" "$dir/exitcode.txt"`,
      ': >"$0.finished"',
    );
  }
  lines.push('exit 0');
  return lines.join('\n') + '\n';
}

const RESULT_OK = { kind: 'result', code: 0 };
const HOLD = { kind: 'hold', sec: 600 };

// テスト用 runner を置く(同じ場所なら置き直す)。置いた runner は world.fhRunners に控える(cleanup と「起動されない」の判定に使う)
function writeRunnerAt(world, file, behavior = RESULT_OK) {
  writeExecutable(file, runnerBody(behavior));
  world.fhRunners = world.fhRunners || {};
  world.fhRunners[file] = true;
  return file;
}

// slot のテスト用 runner の置き場(仕様の例示 /opt/relay-gate/runners/<slot>-runner.sh を root 配下へ写像)
function slotRunnerPath(world, slot) {
  return world.sandbox(`${SPEC_RUNNER_DIR}/${slot}-runner.sh`);
}

// feature-flag.env が指している slot の runner(解決後のパス)。相対パスは設定ファイル置き場が基準
function runnerOf(world, slot) {
  const value = world.flags[`${slot.toUpperCase()}_RUNNER`];
  return path.isAbsolute(value) ? value : `${world.configDir}/${value}`;
}

function setSlotBehavior(world, slot, behavior) {
  return writeRunnerAt(world, runnerOf(world, slot), behavior);
}

function invocations(file) {
  const log = `${file}.invoked`;
  return fs.existsSync(log) ? fs.readFileSync(log, 'utf8').split('\n').filter((l) => l.length > 0) : [];
}

// 起動されたはずの runner の起動引数。記録を書き終えた印を待ってから読む(facade は background を待たないため)
function startedInvocations(file) {
  waitForFile(`${file}.ready`);
  return invocations(file);
}

function parseEnv(text) {
  const env = {};
  for (const line of text.split('\n')) {
    const index = line.indexOf('=');
    if (index > 0) {
      env[line.slice(0, index)] = line.slice(index + 1);
    }
  }
  return env;
}

function recordedEnv(file) {
  waitForFile(`${file}.ready`);
  return parseEnv(fs.readFileSync(`${file}.env`, 'utf8'));
}

function runnerPid(file) {
  waitForFile(`${file}.ready`);
  return fs.readFileSync(`${file}.self`, 'utf8').trim();
}

function processAlive(pid) {
  try {
    process.kill(Number(pid), 0);
    return true;
  } catch (error) {
    return error.code === 'EPERM';
  }
}

function assertNoInvocations(world) {
  for (const file of Object.keys(world.fhRunners || {})) {
    assert.deepEqual(invocations(file), [], `runner should not be started: ${file}\n${dump(world)}`);
  }
}

// ---- ssh のスタブ(実ホストへ接続しない) ----
// スタブは呼び出しごとに「call」の行と起動引数(1 行 1 引数)を <root>/ssh-stub-calls に記録してから、種類ごとの動きをする。
//   record … 何も出さず終了コード 0(既定)
//   refuse … 接続拒否(ssh 自身の失敗の終了コード 255)
//   remote … 接続先のホストの代わり。最後の引数(接続先のシェルへ渡す 1 つの文字列)を、接続先のシェルと同じく sh に解釈させて実行する。
//            options.paths に挙げた仕様の例示の絶対パス(/var/app/work など)は、接続先のファイルシステムの代わりに World の root の下の
//            同じ相対位置へ読み替える(ジョブマップ・execution-spec.json・実行ログには仕様の例示のパスがそのまま残る)
function sshBinDir(world) {
  return path.join(world.root, 'ssh-stub-bin');
}

function sshRecordFile(world) {
  return path.join(world.root, 'ssh-stub-calls');
}

function installSsh(world, kind, options = {}) {
  const bodies = {
    record: ['exit 0'],
    refuse: ['echo "ssh: connect to host ${4#*@} port 22: Connection refused" >&2', 'exit 255'],
    remote: [
      'cmd="${@: -1}"',
      ...(options.paths || []).map((specPath) => `cmd="\${cmd//${specPath.replace(/\//g, '\\/')}/${world.sandbox(specPath)}}"`),
      'exec sh -c "$cmd"',
    ],
  };
  assert.ok(bodies[kind], `unknown ssh stub kind: ${kind}`);
  const lines = ['#!/usr/bin/env bash', `{ echo call; printf 'arg=%s\\n' "$@"; } >>'${sshRecordFile(world)}'`, ...bodies[kind]];
  writeExecutable(path.join(sshBinDir(world), 'ssh'), lines.join('\n') + '\n');
}

// runner を起動する環境の PATH(先頭が ssh のスタブ)。スタブがまだ無ければ、記録だけするスタブを置く
function runnerPath(world) {
  if (!fs.existsSync(path.join(sshBinDir(world), 'ssh'))) {
    installSsh(world, 'record');
  }
  return `${sshBinDir(world)}:${process.env.PATH}`;
}

// ssh のスタブの呼び出し(呼び出しごとの起動引数の配列)
function sshCalls(world) {
  const file = sshRecordFile(world);
  const calls = [];
  // 記録は行ごとに改行で終わる(最後の改行の後ろの空文字は行ではない)
  for (const line of fs.existsSync(file) ? fs.readFileSync(file, 'utf8').split('\n').slice(0, -1) : []) {
    if (line === 'call') {
      calls.push([]);
    } else if (line.startsWith('arg=') && calls.length > 0) {
      calls[calls.length - 1].push(line.slice('arg='.length));
    } else if (calls.length > 0 && calls[calls.length - 1].length > 0) {
      // 改行を含む引数の続き
      const last = calls[calls.length - 1];
      last[last.length - 1] += `\n${line}`;
    }
  }
  return calls;
}

// ---- 標準の slot runner の配置 ----
// relay-gate を一時ディレクトリの /opt/relay-gate に配置する(複製。リポジトリの facade/ には書かない。1 Scenario で 1 回)。
// 入口(runners/standard-runner.sh)の位置には「本物(standard-runner.real.sh へ名前を変えた複製)へ同じ引数で処理を渡し、終了コードを
// <runner>.<role>.status に記録する」包みを置く。facade が待たない background の runner の終わりを、テストが待つためだけに使う
// (代わりのスタブではない。解決・保存・実行・公開は本物が行う。
//  根拠: docs/impl/latest/09730858/issues/20261118_091109_cross-uc-scenarios.md の 4 の案 A と同じ包み)
const STANDARD_RUNNER_DEPLOY_DIRS = ['runners', 'lib', 'src'];
const STANDARD_RUNNER_STATUS_WRAPPER =
  '#!/usr/bin/env bash\n' +
  'real="$(dirname "$0")/standard-runner.real.sh"\n' +
  'if [ "${1:-}" = "--help" ]; then exec "$real" "$@"; fi\n' +
  'role=""; prev=""\n' +
  'for a in "$@"; do if [ "$a" = "--" ]; then break; fi; if [ "$prev" = "--role" ]; then role="$a"; fi; prev="$a"; done\n' +
  'status=0\n' +
  '"$real" "$@" || status=$?\n' +
  'printf "%s\\n" "$status" >"$0.$role.status.tmp" && mv "$0.$role.status.tmp" "$0.$role.status"\n' +
  'exit "$status"\n';

function deployStandardRunner(world) {
  if (!world.fhStandardRunner) {
    const home = world.sandbox(SPEC_HOME);
    for (const dir of STANDARD_RUNNER_DEPLOY_DIRS) {
      fs.cpSync(path.join(FACADE_HOME, dir), path.join(home, dir), { recursive: true });
    }
    const runner = path.join(home, 'runners', 'standard-runner.sh');
    fs.accessSync(runner, fs.constants.X_OK);
    fs.renameSync(runner, path.join(path.dirname(runner), 'standard-runner.real.sh'));
    writeExecutable(runner, STANDARD_RUNNER_STATUS_WRAPPER);
    world.fhStandardRunner = runner;
  }
  return world.fhStandardRunner;
}

// facade が起動した標準の slot runner(その role)の終わりを待ち、終了コード(文字列)を返す
function waitStandardRunner(world, role) {
  const file = `${world.fhStandardRunner}.${role}.status`;
  waitForFile(file);
  return fs.readFileSync(file, 'utf8').trim();
}

// ---- feature-flag.env ----
// Given に書かれた KEY=value を world.flags に載せる。仕様の例示の絶対パス(/opt/relay-gate/… /etc/relay-gate/…)は root 配下へ写像する
function setFlags(world, text) {
  world.flags = world.flags || {};
  for (const [, key, value] of text.matchAll(/([A-Z_]+)=(\S*)/g)) {
    world.flags[key] = value.startsWith('/opt/relay-gate') || value.startsWith('/etc/relay-gate') ? world.sandbox(value) : value;
  }
}

// 仕様の Given が要点(mode など)だけを書いている Scenario の補い(書かれた値は変えない):
//   off でない slot の実装版と runner、off でない速報クロスチェックの runner / worker。書かれた runner のパスに実体が無ければ置く。
//   off の slot にも、起動されないことを観測するためのテスト用 runner を割り当てる。
// 根拠: docs/impl/latest/09730858/issues/20261118_091109_cross-uc-scenarios.md「仕様に書かれていない前提(step が補うもの)」
function supplementFlags(world) {
  const f = world.flags;
  const impls = { BLUE: 'v1', GREEN: 'v2' };
  for (const slot of ['BLUE', 'GREEN']) {
    if (f[`${slot}_MODE`] === undefined) {
      continue;
    }
    if (f[`${slot}_MODE`] !== 'off' && f[`${slot}_IMPL`] === undefined) {
      f[`${slot}_IMPL`] = impls[slot];
    }
    if (f[`${slot}_RUNNER`] === undefined) {
      f[`${slot}_RUNNER`] = slotRunnerPath(world, slot.toLowerCase());
    }
    const runner = runnerOf(world, slot.toLowerCase());
    if (!fs.existsSync(runner)) {
      writeRunnerAt(world, runner);
    }
  }
  if (f.RAPID_CROSSCHECK_MODE && f.RAPID_CROSSCHECK_MODE !== 'off') {
    for (const [key, name] of [
      ['RAPID_CROSSCHECK_RUNNER', 'rapid-crosscheck-runner.sh'],
      ['RAPID_CROSSCHECK_WORKER', 'rapid-crosscheck-worker.sh'],
    ]) {
      if (f[key] === undefined) {
        f[key] = world.sandbox(`${SPEC_HOME}/${name}`);
      }
      if (!fs.existsSync(f[key])) {
        writeExecutable(f[key], '#!/usr/bin/env bash\nexit 0\n');
      }
    }
  }
}

function flushFlags(world) {
  world.envPath = path.join(world.configDir, 'feature-flag.env');
  fs.writeFileSync(world.envPath, Object.entries(world.flags || {}).map(([k, v]) => `${k}=${v}\n`).join(''));
}

// ---- 管理 DB ----
// 一時 PostgreSQL に Scenario 用のデータベースを作り、参照名 mgmt-db を pg_service.conf で結び付け、rapid-crosscheck.env を置く
// (既に Given が置いた rapid-crosscheck.env は書き換えない)
function startManagementDb(world) {
  if (world.db) {
    return;
  }
  world.db = pg.createDatabase();
  verification.installStatusHistory(world.db);
  world.pgServiceFile = path.join(world.root, 'pg_service.conf');
  pg.writeServiceFile(world.pgServiceFile, CONN_REF, world.db);
  const rapidEnv = path.join(world.configDir, 'rapid-crosscheck.env');
  if (!fs.existsSync(rapidEnv)) {
    fs.writeFileSync(rapidEnv, `RAPID_DB_CONN_REF=${CONN_REF}\n`);
  }
}

// 管理 DB を止める(参照名の結び付けと rapid-crosscheck.env は残す。一時 PostgreSQL は次に使う Scenario が起動し直す)
function stopManagementDb(world) {
  startManagementDb(world);
  pg.stopTempPostgres();
  world.dbStopped = true;
}

function dbRows(world, sql) {
  return pg.query(world.db, sql);
}

// RDB クライアント CLI のパス(PATH の先頭)に psql という名前の記録用ラッパーを置く。
// 記録は <root>/psql.log(1 呼び出しの引数・SQL・PG で始まる環境変数)。管理 DB を用意した Scenario では記録の後に本物の psql へ
// 同じ引数と SQL を渡す。用意していない Scenario では渡さない(呼ばれたこと自体が判定の対象)
function installPsqlWrapper(world) {
  const realPsql = pg.which('psql');
  assert.ok(realPsql, 'environment: psql not found on PATH');
  world.fhFakeBin = path.join(world.root, 'fakebin');
  world.psqlLog = path.join(world.root, 'psql.log');
  const lines = [
    '#!/usr/bin/env bash',
    'sql="$(cat)"',
    `{ printf "args:"; printf " %s" "$@"; printf "\\n"; printf "%s\\n" "$sql"; env | grep "^PG" || true; printf -- "---\\n"; } >>'${world.psqlLog}'`,
  ];
  if (world.db || world.silentDb) {
    lines.push(`exec '${realPsql}' "$@" <<<"$sql"`);
  } else {
    lines.push('exit 0');
  }
  writeExecutable(path.join(world.fhFakeBin, 'psql'), lines.join('\n') + '\n');
}

// parallel_runs の run_id の行が STARTED から RUNNING になったこと。foreground が終わると続けて COMPLETED に進むため、状態の履歴で見る
function assertBecameRunning(world) {
  assert.deepEqual(dbRows(world, 'SELECT run_id FROM parallel_runs'), [runDir(world) && world.runId]);
  assert.deepEqual(verification.statusHistory(world.db, world.runId).slice(0, 2), ['STARTED', 'RUNNING']);
}

function psqlCalled(world) {
  return fs.existsSync(world.psqlLog);
}

// ---- relay-gate.sh の起動 ----
// options: cwd(作業ディレクトリ)、home(facade.sh のあるディレクトリ。既定はリポジトリの facade/bin)

// 起動スクリプトの複製と relay-gate.env を一時ディレクトリに置く(既に置いてある relay-gate.env は書き換えない)
function deployLauncher(world) {
  const dir = path.join(world.root, 'launcher');
  const launcher = path.join(dir, 'relay-gate.sh');
  fs.mkdirSync(dir, { recursive: true });
  fs.copyFileSync(path.join(FACADE_HOME, 'bin', 'relay-gate.sh'), launcher);
  const envFile = path.join(dir, 'relay-gate.env');
  if (!fs.existsSync(envFile)) {
    fs.writeFileSync(envFile, 'LAUNCH_WITH=host\nVERIFICATION=on\n');
  }
  return launcher;
}

function launchEnv(world, cwd = world.root, home = FACADE_BIN) {
  flushFlags(world);
  installPsqlWrapper(world);
  world.artifactRoot = path.join(world.root, 'artifacts');
  world.logDir = path.join(world.root, 'logs');
  const env = {
    ...process.env,
    ...(world.extraEnv || {}),
    RELAY_GATE_CONFIG_DIR: world.configDir,
    RELAY_GATE_ARTIFACT_ROOT: world.artifactRoot,
    RELAY_GATE_LOG_DIR: world.logDir,
    PWD: cwd,
    // 先頭から: psql の記録用ラッパー、ssh のスタブ(実ホストへ接続しない)
    PATH: `${world.fhFakeBin}:${runnerPath(world)}`,
  };
  env.RELAY_GATE_HOME = home;
  if (world.pgServiceFile) {
    env.PGSERVICEFILE = world.pgServiceFile;
  }
  return env;
}

// relay-gate.sh を起動して、終了を待たずに返す(実行中の様子を確かめる Scenario 用)。
// 戻り値: { child, done(終わったときの { status, stdout, stderr } で解決する Promise) }。終わっていなければ cleanup が止める
function startRelayGate(world, args) {
  return live.start(world, deployLauncher(world), args, launchEnv(world));
}

// 動き続けるテスト用 runner(hold)を background に起動し、管理 DB の登録まで済んだか(検証の受け持ちはその終わりを待つため、終了までは待てない)
function heldRunnerIsStarted(world) {
  const held = Object.keys(world.fhRunners || {}).filter((file) => fs.existsSync(`${file}.pid`) && fs.existsSync(`${file}.ready`));
  return (
    held.some((file) => executionLog(world).includes(`pid=${fs.readFileSync(`${file}.self`, 'utf8').trim()}`)) &&
    registrationIsDone(world)
  );
}

// 管理 DB を使わないか、検証の受け持ちが管理 DB を閉じ終えたか
function registrationIsDone(world) {
  return !world.db || world.dbStopped || verification.statusHistory(world.db, world.runId).includes('COMPLETED');
}

function runRelayGate(world, args, options = {}) {
  const cwd = options.cwd || world.root;
  const env = launchEnv(world, cwd, options.home);
  const proc = spawnSync(deployLauncher(world), args, { cwd, encoding: 'utf8', env, timeout: FACADE_SPAWN_TIMEOUT_MS });
  world.facadeEndedAtMs = Date.now();
  assert.equal(proc.error, undefined, `spawn failed: ${proc.error}`);
  world.result = { status: proc.status, stdout: proc.stdout, stderr: proc.stderr };
  const runRoot = path.join(world.artifactRoot, 'facade');
  const runs = fs.existsSync(runRoot) ? fs.readdirSync(runRoot) : [];
  world.runIds = runs;
  world.runId = runs.length === 1 ? runs[0] : null;
  // facade の終了時点の成果物(role ディレクトリごとのファイル名)を控える
  world.filesAtFacadeExit = {};
  if (world.runId) {
    for (const slot of ['blue', 'green']) {
      const dir = path.join(runRoot, world.runId, slot);
      world.filesAtFacadeExit[slot] = fs.existsSync(dir) ? fs.readdirSync(dir) : null;
    }
    // options.backgroundHeld: background の実装がテストの合図まで動き続ける(終わりまでは待てない)
    verification.waitVerification(world.runId, () => heldRunnerIsStarted(world) || (options.backgroundHeld === true && registrationIsDone(world)));
  }
}

function runDir(world) {
  assert.ok(world.runId, `exactly one run directory expected under ${world.artifactRoot}/facade: ${world.runIds}\n${dump(world)}`);
  return path.join(world.artifactRoot, 'facade', world.runId);
}

function dump(world) {
  if (!world.result) {
    return '(relay-gate.sh not started)';
  }
  return `--- status ${world.result.status}\n--- stdout ---\n${world.unsandbox(world.result.stdout)}\n--- stderr ---\n${world.unsandbox(world.result.stderr)}`;
}

// stderr の行(空行を除く。root の接頭辞を落として、feature の文言の絶対パスと比べられる形にする)
function stderrLines(world) {
  return world.unsandbox(world.result.stderr).split('\n').filter((line) => line.length > 0);
}

function assertExit(world, code) {
  assert.equal(world.result.status, code, `exit code\n${dump(world)}`);
}

function assertStderrIncludes(world, expected) {
  assert.ok(stderrLines(world).includes(expected), `stderr should include line "${expected}"\n${dump(world)}`);
}

function executionLog(world) {
  const file = path.join(world.logDir, 'facade.sh.log');
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '';
}

// 標準の slot runner の実行ログの行のうち、指定した run_id のものの `{LEVEL} {message}`
// (行形式 `{script} {run_id} {ローカル日時} {LEVEL} {message}`。置き場は facade と同じ RELAY_GATE_LOG_DIR)
function standardRunnerLogEntries(world, runId) {
  const file = path.join(world.logDir, 'standard-runner.sh.log');
  const prefix = `standard-runner.sh ${runId} `;
  return (fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '')
    .split('\n')
    .filter((line) => line.startsWith(prefix))
    .map((line) => line.slice(prefix.length).replace(/^\S+ /, ''));
}

// 実行ログの `slot started` の行の位置(行の pid は、その slot のテスト用 runner が記録した自分の PID と同じ)
function slotStartedIndex(world, slot, mode) {
  const pid = runnerPid(runnerOf(world, slot));
  return executionLog(world).split('\n').findIndex((l) => l.includes(`slot started slot=${slot} mode=${mode} pid=${pid}`));
}

// first → second の順に起動されたこと(実行ログの行の順)
function assertStartedInOrder(world, first, second) {
  const a = slotStartedIndex(world, first.slot, first.mode);
  const b = slotStartedIndex(world, second.slot, second.mode);
  assert.ok(a >= 0 && b >= 0 && a < b, `${first.slot} must be started before ${second.slot}\n${executionLog(world)}`);
}

// facade が待ったのは foreground の PID だけ: 実行ログの待機の行は foreground の PID の 1 行だけで、
// facade の終了後も background の runner は動いている
function assertWaitedOnly(world, foreground, background) {
  assertExit(world, 0);
  const waits = executionLog(world).split('\n').filter((l) => l.includes(' INFO waiting foreground '));
  assert.equal(waits.length, 1, `exactly one waiting line expected\n${executionLog(world)}`);
  assert.ok(waits[0].endsWith(` waiting foreground slot=${foreground} pid=${runnerPid(runnerOf(world, foreground))}`), waits[0]);
  const backgroundPid = runnerPid(runnerOf(world, background));
  assert.ok(processAlive(backgroundPid), `${background} runner (pid ${backgroundPid}) should still be running after facade exit`);
  assert.ok(
    !(world.filesAtFacadeExit[background] || []).includes('exitcode.txt'),
    `${background}/exitcode.txt must not exist when facade exits`,
  );
}

// ---- 後始末 ----
// 長く動くテスト用 runner(hold)が記録した PID を止める(プロセスを残さない)
function cleanup(world) {
  live.cleanup(world);
  for (const file of Object.keys(world.fhRunners || {})) {
    for (const record of [`${file}.pid`]) {
      if (!fs.existsSync(record)) {
        continue;
      }
      try {
        process.kill(Number(fs.readFileSync(record, 'utf8').trim()), 'SIGKILL');
      } catch {
        // 既に終わっている
      }
    }
  }
}

function stopDatabase() {
  pg.stopTempPostgres();
}

module.exports = {
  REPO_ROOT,
  FACADE_HOME,
  FACADE_SH,
  CONN_REF,
  RUN_ID_PATTERN,
  SPEC_HOME,
  RESULT_OK,
  HOLD,
  literal,
  writeExecutable,
  waitForFile,
  writeRunnerAt,
  slotRunnerPath,
  runnerOf,
  setSlotBehavior,
  invocations,
  startedInvocations,
  parseEnv,
  recordedEnv,
  runnerPid,
  processAlive,
  assertNoInvocations,
  setFlags,
  supplementFlags,
  flushFlags,
  startManagementDb,
  stopManagementDb,
  dbRows,
  psqlCalled,
  installSsh,
  runnerPath,
  sshCalls,
  deployStandardRunner,
  waitStandardRunner,
  deployLauncher,
  launchEnv,
  startRelayGate,
  runRelayGate,
  assertBecameRunning,
  runDir,
  dump,
  stderrLines,
  assertExit,
  assertStderrIncludes,
  executionLog,
  standardRunnerLogEntries,
  assertStartedInOrder,
  assertWaitedOnly,
  cleanup,
  stopDatabase,
};
