// tier BDD(③)の step 定義: 実装スクリプトを実行して Runner Result を出力する(uc_id=5ebe8db7、tier-facade)。
// feature: facade/features/execute-implementation-and-publish-runner-result.feature(tier-facade.md「ティア完了条件(BDD)」の転写)。
// S2 test-scaffold が生成した skeleton の step 文言(feature から転写したリテラル)を完全一致の正規表現で受け、S4 で実装した。
// ここに定義するのは、同じディレクトリの既存の step 定義に一致しない文言だけ(既存の step と同じ文言を再定義しない)。
// 再利用する既存の step:
//   - 「`<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する」
//     (resolve-execution-target-from-job-map.steps.js。標準の slot runner を実プロセスで起動し world.result / world.lastInvocation を残す。
//     ここの Given が world.runnerEnvOverrides に載せた環境変数を重ねて渡す)
//   - 「RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" で、
//     行 "JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60" がある」(同じファイル)
//   - 「RELAY_GATE_CONFIG_DIR/rapid-crosscheck.env が存在しない」(select-slot-mode-and-launch-runners.steps.js)
// World と Before / After は configure-feature-flags.steps.js のものを使う(ここには置かない)。一時 PostgreSQL の停止は
// select-slot-mode-and-launch-runners.steps.js の AfterAll が行う。
// I/O 境界は実体で検証する:
//   - 標準の slot runner(facade/runners/standard-runner.sh)を、facade が渡すのと同じ環境変数と runner IF の引数で実プロセスとして起動する。
//     成果物ファイル・実行ログ・終了コード・管理 DB の行で判定する
//   - SSH 実行は実ホストへ接続しない: 仕様の Given が挙げる 2 つの方法のうち「ssh をスタブする PATH」を使う(sshd は立てない。
//     support/runner-stubs.js)。成功の回のスタブは、最後の引数(接続先のシェルへ渡す文字列)を sh に解釈させて実行するか、
//     実装の代わりに出力と終了コードを返す。接続失敗の回は 255 を返す
//   - 管理 DB は一時 PostgreSQL(support/temp-postgres.js)。参照名 mgmt-db を一時ディレクトリの pg_service.conf で結び付ける
//   - 「状態導出関数」は、自作の runner と同じく別の bash プロセスで lib/runner-result.sh を source して呼ぶ
// Given が要点だけを書いている Scenario は、書かれていない値を補う(書かれた値は変えない):
//   - 「host=127.0.0.1 user=<user> … SSH 接続は失敗する(ssh が 255 で終わる)」: <user> は仕様のほかの例示の値 batch にし、
//     ssh のスタブが 255 を返す。Then の <user> も同じ値で確かめる
//   - RAPID_CROSSCHECK_MODE が off 以外の Scenario: 仕様の Given のとおり RAPID_CROSSCHECK_RUNNER に実行できるスタブを渡す。
//     実行先が書かれていなければ、host=localhost の SSH 実行の行と終了コード 0 の実装スクリプトを置く
//   - 管理 DB の行: 書かれていない列と、外部キーの参照先(parallel_runs)の行を補う
//   - 「execution-spec.json の slots.blue が host=null user=null … である」+ --execution-spec の無い When: 通常起動なので、
//     同じ実行先のジョブマップ(host / user が空の行)も置く(保存済みの節と同じ内容。前提は AssumptionRecord に記録)
// 時間を測る step、MB 級の入力を作る step は書かない。リポジトリの中にはファイルを書かない(書くのは world.workDir の中だけ)。
'use strict';
const { Given, When, Then, After } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const pg = require('./support/temp-postgres');
const stubs = require('./support/runner-stubs');
const sshStub = require('./support/ssh-stub');
const { waitUntil } = require('./support/verification');

const FACADE_HOME = path.resolve(__dirname, '../..');
const STANDARD_RUNNER = path.join(FACADE_HOME, 'runners', 'standard-runner.sh');
const RESULT_LIBRARY = path.join(FACADE_HOME, 'lib', 'runner-result.sh');
const RUNNER_SCRIPT_NAME = 'standard-runner.sh';

const RUN_ID = '20260830T113000-JOB001-3f9a1c2e';
const RESTORE_RUN_ID = '20260830T150000-JOB001-9b8c7d6e';
const HEADER_7 = 'job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes';
const RESULT_FILES = ['started-at.txt', 'stdout.log', 'stderr.log', 'exitcode.txt'];
const CONN_REF = 'mgmt-db';

// 文言そのものに一致する正規表現(cucumber 式の記号を解釈させない)
function literal(text) {
  return new RegExp('^' + text.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&') + '$');
}

// ---- 置き場(Scenario ごとの一時ディレクトリの下。既存の step と同じ並び) ----

function artifactRoot(world) {
  return path.join(world.workDir, 'artifacts');
}

function logDir(world) {
  return path.join(world.workDir, 'logs');
}

function runDir(world, runId) {
  return path.join(artifactRoot(world), 'facade', runId);
}

function specFile(world, runId) {
  return path.join(runDir(world, runId), 'execution-spec.json');
}

function roleDir(world) {
  return path.join(runDir(world, world.lastInvocation.runId), world.lastInvocation.role);
}

function currentUser() {
  return os.userInfo().username;
}

// 実装の作業ディレクトリ(pwd の結果と比べるため、リンクを解いたパスにする)
function implWorkDir(world) {
  if (!world.implWorkDir) {
    const dir = path.join(world.workDir, 'impl-work');
    fs.mkdirSync(dir, { recursive: true });
    world.implWorkDir = fs.realpathSync(dir);
  }
  return world.implWorkDir;
}

// 実装スクリプトを置く。実行されたことの印(<script>.executed)を書いてから本文を実行する
function writeImpl(world, body) {
  const dir = path.join(fs.realpathSync(world.workDir), 'impl-bin');
  fs.mkdirSync(dir, { recursive: true });
  const script = path.join(dir, 'job001.sh');
  fs.writeFileSync(script, ['#!/usr/bin/env bash', `: >'${script}.executed'`, ...body].map((line) => `${line}\n`).join(''), { mode: 0o755 });
  world.implScript = script;
  return script;
}

function implExecuted(world) {
  return fs.existsSync(`${world.implScript}.executed`);
}

function writeMap(world, role, header, row) {
  fs.writeFileSync(path.join(world.configDir, `${role}-job-map.csv`), `${header}\n${row}\n`);
}

function hasMap(world, role) {
  return fs.existsSync(path.join(world.configDir, `${role}-job-map.csv`));
}

// fixed_params の JSON を CSV のセルにする(二重引用符を含むため囲んで二重化する)
function csvCell(text) {
  return /[",]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
}

// host=localhost の SSH 実行の行(ssh のスタブが接続先のシェルの代わりに実装を起動する)
function writeLocalhostSshMap(world, fixedParams) {
  stubs.installSsh(world, 'remote');
  writeMap(world, 'green', HEADER_7, `JOB001,localhost,${currentUser()},${implWorkDir(world)},${world.implScript},${csvCell(fixedParams)},60`);
}

// 実行先が書かれていない Scenario の補い: 終了コード 0 の実装と host=localhost の SSH 実行の行
function ensureDefaultTarget(world) {
  if (!world.implScript) {
    writeImpl(world, ['echo done', 'exit 0']);
  }
  if (!hasMap(world, 'green')) {
    writeLocalhostSshMap(world, '[]');
  }
}

// execution-spec.json を置く。slots は role → 節(書かれていないキーは仕様の例示の値で補う)
function writeSpec(world, runId, overrides, slots) {
  const document = {
    schema_version: '1',
    run_id: runId,
    parent_run_id: null,
    job_id: 'JOB001',
    params: [],
    rapid_crosscheck_mode: 'off',
    ...overrides,
    slots: {},
  };
  for (const [role, slot] of Object.entries(slots)) {
    document.slots[role] = {
      mode: role === 'blue' ? 'foreground' : 'background',
      host: null,
      user: null,
      script: '/opt/app/bin/job001.sh',
      work_dir: '/var/app/work',
      fixed_params: [],
      hang_detect_limit_minutes: 60,
      credential_ref: null,
      map_version: null,
      impl_version: role === 'blue' ? 'v1' : 'v2',
      finalized_at: '2026-08-30T11:30:00Z',
      ...slot,
    };
  }
  fs.mkdirSync(runDir(world, runId), { recursive: true });
  fs.writeFileSync(specFile(world, runId), `${JSON.stringify(document, null, 2)}\n`);
  return specFile(world, runId);
}

// runner へ重ねて渡す環境変数(既存の When の step もこれを読む)
function overrides(world) {
  world.runnerEnvOverrides = world.runnerEnvOverrides || {};
  return world.runnerEnvOverrides;
}

// RAPID_CROSSCHECK_MODE が off 以外の起動: 完了通知の送信先に実行できるスタブを渡す(送信はこの機能の範囲外。起動前の検査を通すため)
function enableRapidCrosscheck(world, mode) {
  const notice = path.join(world.workDir, 'rapid-crosscheck-runner.sh');
  fs.writeFileSync(notice, '#!/usr/bin/env bash\nexit 0\n', { mode: 0o755 });
  overrides(world).RAPID_CROSSCHECK_MODE = mode;
  overrides(world).RAPID_CROSSCHECK_RUNNER = notice;
}

// ---- 管理 DB(一時 PostgreSQL) ----

function startManagementDb(world) {
  if (world.db) {
    return;
  }
  world.db = pg.createDatabase();
  const serviceFile = path.join(world.workDir, 'pg_service.conf');
  pg.writeServiceFile(serviceFile, CONN_REF, world.db);
  overrides(world).PGSERVICEFILE = serviceFile;
  fs.writeFileSync(path.join(world.configDir, 'rapid-crosscheck.env'), `RAPID_DB_CONN_REF=${CONN_REF}\n`);
}

function insertParallelRun(world, runId, parentRunId) {
  const parent = parentRunId === null ? 'NULL' : `'${parentRunId}'`;
  pg.query(
    world.db,
    `INSERT INTO parallel_runs (run_id, parent_run_id, job_id, parameters, execution_spec_uri, status, requested_at, completed_at)
     VALUES ('${runId}', ${parent}, 'JOB001', '[]', '${specFile(world, runId)}', 'RUNNING', '2026-08-30 11:30:00', NULL)`,
  );
}

function insertRunningSlot(world, runId) {
  pg.query(
    world.db,
    `INSERT INTO slot_executions (run_id, slot, mode, pid, artifact_dir, status, exit_code, started_at, completed_at)
     VALUES ('${runId}', 'green', 'background', NULL, '${path.join(runDir(world, runId), 'green')}', 'RUNNING', NULL, '2026-08-30 11:30:00', NULL)`,
  );
}

function slotRow(world, runId) {
  return pg.query(world.db, `SELECT status, exit_code, completed_at IS NOT NULL FROM slot_executions WHERE run_id = '${runId}' AND slot = 'green'`);
}

function parallelRunRow(world, runId) {
  return pg.query(world.db, `SELECT status, completed_at IS NOT NULL FROM parallel_runs WHERE run_id = '${runId}'`);
}

// ---- 起動 ----

// facade が runner へ渡すのと同じ環境変数(テストのプロセスの環境は引き継がない)。PATH の先頭は ssh のスタブ
function runnerEnv(world, role, restored) {
  const env = {
    PATH: stubs.runnerPath(world),
    RELAY_GATE_CONFIG_DIR: world.configDir,
    RELAY_GATE_ARTIFACT_ROOT: artifactRoot(world),
    RELAY_GATE_LOG_DIR: logDir(world),
    RAPID_CROSSCHECK_MODE: 'off',
  };
  if (!restored) {
    env[`${role.toUpperCase()}_IMPL`] = role === 'blue' ? 'v1' : 'v2';
  }
  if (process.env.TMPDIR) {
    env.TMPDIR = process.env.TMPDIR;
  }
  return { ...env, ...overrides(world) };
}

// 標準の slot runner を実プロセスとして起動する。role ディレクトリは facade が作るもの(runner を直接起動するここでは、起動前に用意する)。
// runner はプロセスの stdout / stderr に出さない(runner IF)ことも、起動のたびに確かめる
function launch(world, options) {
  const { runId, role, mode, params = [], spec = null, cwd = world.workDir } = options;
  const args = ['--run-id', runId, '--job-id', 'JOB001', '--role', role, '--mode', mode];
  if (spec !== null) {
    args.push('--execution-spec', spec);
  }
  if (params.length > 0) {
    args.push('--', ...params);
  }
  fs.mkdirSync(path.join(runDir(world, runId), role), { recursive: true });
  const proc = spawnSync(STANDARD_RUNNER, args, { cwd, encoding: 'utf8', env: runnerEnv(world, role, spec !== null) });
  assert.equal(proc.error, undefined, `spawn failed: ${proc.error}`);
  assert.equal(proc.stdout, '', `the runner should not write to stdout\n${proc.stdout}`);
  assert.equal(proc.stderr, '', `the runner should not write to stderr\n${proc.stderr}`);
  world.result = { status: proc.status, stdout: proc.stdout, stderr: proc.stderr };
  world.lastInvocation = { args, runId, role };
}

// Given が決めた起動の形(通常起動か復元起動か)で green の runner を起動する
function launchPlanned(world) {
  ensureDefaultTarget(world);
  const plan = world.launchPlan || { runId: RUN_ID, spec: null };
  launch(world, { runId: plan.runId, role: 'green', mode: 'background', spec: plan.spec, params: world.params || [] });
}

// ---- 確かめる ----

function readLog(world) {
  const file = path.join(logDir(world), `${RUNNER_SCRIPT_NAME}.log`);
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '';
}

function resultText(world, name) {
  const file = path.join(roleDir(world), name);
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null;
}

function dump(world) {
  return [
    `--- exit code ---\n${world.result && world.result.status}`,
    `--- execution log ---\n${readLog(world)}`,
    `--- stderr.log ---\n${world.lastInvocation ? resultText(world, 'stderr.log') : ''}`,
  ].join('\n');
}

// 実行ログの行(行形式 `{script} {run_id} {ローカル日時} {LEVEL} {message}`)を {level, message} の並びで返す
function logEntries(world) {
  const pattern = /^(\S+) (\S+) (\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}) (\S+) (.*)$/;
  return readLog(world)
    .split('\n')
    .filter((line) => line.length > 0)
    .map((line) => {
      const match = line.match(pattern);
      assert.ok(match, `execution log line should follow the format: ${line}`);
      assert.equal(match[1], RUNNER_SCRIPT_NAME);
      return { level: match[4], message: match[5] };
    });
}

// 実行ログに「LEVEL message」の行がある(text は "INFO ..." / "WARN ..." の形。LEVEL を省いた text は message だけで探す)
function assertLogged(world, text) {
  const hit = logEntries(world).some((entry) => `${entry.level} ${entry.message}` === text || entry.message === text);
  assert.ok(hit, `execution log should include "${text}"\n${dump(world)}`);
}

function assertExit(world, code) {
  assert.equal(world.result.status, code, `exit code\n${dump(world)}`);
}

function assertResultFiles(world) {
  for (const name of RESULT_FILES) {
    assert.ok(fs.statSync(path.join(roleDir(world), name)).isFile(), `${name} should exist\n${dump(world)}`);
  }
  assert.match(resultText(world, 'started-at.txt'), /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\n$/);
}

function assertNoTmp(world) {
  const leftovers = fs.readdirSync(roleDir(world)).filter((name) => name.endsWith('.tmp'));
  assert.deepEqual(leftovers, []);
}

function assertStderrLogLine(world, expected) {
  const lines = (resultText(world, 'stderr.log') || '').split('\n');
  assert.ok(lines.includes(expected), `stderr.log should include line "${expected}"\n${dump(world)}`);
}

function stdoutLines(world) {
  return (resultText(world, 'stdout.log') || '').split('\n');
}

function readSpec(world, runId) {
  return JSON.parse(fs.readFileSync(specFile(world, runId), 'utf8'));
}

// ---- Given: 実行先 ----

Given(
  literal('ローカルの sshd(または ssh をスタブする PATH)で host=localhost user=<現在ユーザー> script=<stdout に "done" を出し終了コード 0 のスクリプト> が実行できる'),
  function () {
    writeImpl(this, ['echo done', 'exit 0']);
    writeLocalhostSshMap(this, '[]');
  },
);

Given(literal('host=127.0.0.1 user=<user> を解決するジョブマップがあり、その接続先への SSH 接続は失敗する(ssh が 255 で終わる)'), function () {
  // <user> の値は Then の期待と同じものを使う(this.sshUser)
  this.sshUser = 'batch';
  stubs.installSsh(this, 'refuse');
  writeMap(this, 'green', HEADER_7, `JOB001,127.0.0.1,${this.sshUser},/var/app/work,/opt/app/bin/job001.sh,[],60`);
});

Given(literal('fixed_params=["p2 p3"] で PARAM が a である'), function () {
  this.fixedParams = '["p2 p3"]';
  this.params = ['a'];
});

Given(literal('実装スクリプトは "$#" と "$1" を stdout に出す'), function () {
  writeImpl(this, ['echo "$#"', 'echo "$1"']);
});

Given(literal('RELAY_GATE_CONFIG_DIR/green-job-map.csv が存在しない'), function () {
  fs.rmSync(path.join(this.configDir, 'green-job-map.csv'), { force: true });
  assert.equal(hasMap(this, 'green'), false);
});

Given(
  literal('facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json の slots.green が host=localhost script=<スクリプト> を持ち run 単位の params が ["x"] である'),
  function () {
    const script = writeImpl(this, ['printf "arg=[%s]\\n" "$@"']);
    stubs.installSsh(this, 'remote');
    this.restoredSpec = writeSpec(
      this,
      RESTORE_RUN_ID,
      { parent_run_id: RUN_ID, params: ['x'] },
      { green: { host: 'localhost', user: currentUser(), script, work_dir: implWorkDir(this) } },
    );
  },
);

Given(literal('facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json に slots.green と params=["20260830"] がある'), function () {
  writeSpec(this, RUN_ID, { params: ['20260830'] }, { green: { host: 'host-green-01', user: 'batch' } });
});

Given(
  literal('execution-spec.json の slots.blue が host=null user=null work_dir=<一時ディレクトリ> script=<pwd と id -un を stdout に出すスクリプト> である'),
  function () {
    const script = writeImpl(this, ['pwd', 'id -un']);
    writeSpec(this, RUN_ID, {}, { blue: { host: null, user: null, script, work_dir: implWorkDir(this), hang_detect_limit_minutes: 0 } });
    // --execution-spec の無い通常起動なので、保存済みの節と同じ実行先のジョブマップ(host / user が空の行)も置く
    writeMap(this, 'blue', HEADER_7, `JOB001,,,${implWorkDir(this)},${script},[],0`);
  },
);

Given(
  literal(
    'RELAY_GATE_CONFIG_DIR/blue-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes" で、JOB001 の行は host と user が両方空、work_dir=<一時ディレクトリ> script=<pwd と hostname の結果を stdout に出し終了コード 0 のスクリプト> fixed_params=[] である',
  ),
  function () {
    const script = writeImpl(this, ['pwd', 'hostname', 'exit 0']);
    writeMap(this, 'blue', HEADER_7, `JOB001,,,${implWorkDir(this)},${script},[],0`);
  },
);

Given(
  literal(
    'RELAY_GATE_CONFIG_DIR/green-job-map.csv のヘッダーが "job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref" で、行 "JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60,prod-key" がある',
  ),
  function () {
    writeMap(this, 'green', `${HEADER_7},credential_ref`, 'JOB001,host-green-01,batch,/var/app/work,/opt/app/bin/job001.sh,[],60,prod-key');
  },
);

// ---- Given: ssh / RDB クライアントのスタブと環境変数 ----

Given(literal('PATH 上の ssh を呼び出し記録用スタブに置き換えている'), function () {
  stubs.installSsh(this, 'record');
});

Given(literal('環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している'), function () {
  overrides(this).RAPID_CROSSCHECK_MODE = 'off';
  overrides(this).GREEN_IMPL = 'v2';
});

Given(literal('PATH 上の ssh を呼び出し記録用スタブに置き換え、環境変数 RAPID_CROSSCHECK_MODE=off BLUE_IMPL=v1 を設定している'), function () {
  stubs.installSsh(this, 'record');
  overrides(this).RAPID_CROSSCHECK_MODE = 'off';
  overrides(this).BLUE_IMPL = 'v1';
});

Given(
  literal('PATH 上の ssh を、起動引数を記録し、記録の置き場を確かめる接続(契約 prepare_form)には "relay-gate-record=yes"、実装の起動には "done" を stdout に出して終了コード 0 で終わるスタブに置き換え、環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している'),
  function () {
    stubs.installSsh(this, 'done');
    overrides(this).RAPID_CROSSCHECK_MODE = 'off';
    overrides(this).GREEN_IMPL = 'v2';
  },
);

Given(
  literal('PATH 上の ssh を、起動引数を記録し、prepare_form には "relay-gate-record=yes" を出して、どれも終了コード 0 で終わるスタブに置き換え、環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=v2 を設定している'),
  function () {
    stubs.installSsh(this, 'record');
    overrides(this).RAPID_CROSSCHECK_MODE = 'off';
    overrides(this).GREEN_IMPL = 'v2';
  },
);

Given(literal('RDB クライアント CLI を呼び出し記録用スタブに置き換えている'), function () {
  stubs.installPsqlRecorder(this);
});

Given(literal('環境変数 RAPID_CROSSCHECK_MODE=off で runner を起動する(RAPID_CROSSCHECK_RUNNER は未設定)'), function () {
  overrides(this).RAPID_CROSSCHECK_MODE = 'off';
  assert.equal('RAPID_CROSSCHECK_RUNNER' in overrides(this), false);
  ensureDefaultTarget(this);
});

for (const text of [
  '環境変数 RAPID_CROSSCHECK_MODE=background で runner を起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)',
  '環境変数 RAPID_CROSSCHECK_MODE=background で runner を --mode background で起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)',
]) {
  Given(literal(text), function () {
    enableRapidCrosscheck(this, 'background');
    ensureDefaultTarget(this);
    this.launchPlan = { runId: RUN_ID, spec: null };
  });
}

Given(literal('環境変数 RAPID_CROSSCHECK_MODE=background で runner を --execution-spec 付きで起動する(RAPID_CROSSCHECK_RUNNER は実行できる実体を指す)'), function () {
  enableRapidCrosscheck(this, 'background');
  assert.ok(this.restoredSpec, 'the restored execution-spec.json should be given before');
  this.launchPlan = { runId: RESTORE_RUN_ID, spec: this.restoredSpec };
});

// ---- Given: 管理 DB の行 ----

Given(literal('管理 DB の slot_executions に run_id slot=green status=RUNNING の行がある'), function () {
  startManagementDb(this);
  insertParallelRun(this, RUN_ID, null);
  insertRunningSlot(this, RUN_ID);
});

Given(literal('管理 DB の slot_executions に run_id slot=green の行が無い'), function () {
  startManagementDb(this);
  assert.deepEqual(pg.query(this.db, 'SELECT count(*) FROM slot_executions'), ['0']);
});

Given(
  literal(
    '管理 DB の parallel_runs に run_id=20260830T150000-JOB001-9b8c7d6e parent_run_id=20260830T113000-JOB001-3f9a1c2e status=RUNNING の行と slot_executions の slot=green status=RUNNING の行がある',
  ),
  function () {
    startManagementDb(this);
    // parent_run_id の参照先(元の run)は終端済みの行として補う
    insertParallelRun(this, RUN_ID, null);
    pg.query(this.db, `UPDATE parallel_runs SET status = 'ABORTED', completed_at = '2026-08-30 12:00:00' WHERE run_id = '${RUN_ID}'`);
    insertParallelRun(this, RESTORE_RUN_ID, RUN_ID);
    insertRunningSlot(this, RESTORE_RUN_ID);
  },
);

Given(literal('facade/20260830T150000-JOB001-9b8c7d6e/execution-spec.json の parent_run_id が非 null で slots.green.mode が background である'), function () {
  const script = writeImpl(this, ['echo done', 'exit 0']);
  stubs.installSsh(this, 'remote');
  this.restoredSpec = writeSpec(
    this,
    RESTORE_RUN_ID,
    { parent_run_id: RUN_ID, rapid_crosscheck_mode: 'background' },
    { green: { mode: 'background', host: 'localhost', user: currentUser(), script, work_dir: implWorkDir(this) } },
  );
});

Given(literal('管理 DB の parallel_runs に run_id parent_run_id=NULL status=RUNNING の行がある'), function () {
  startManagementDb(this);
  insertParallelRun(this, RUN_ID, null);
  insertRunningSlot(this, RUN_ID);
});

// ---- Given / When / Then: 状態導出 ----

const STATE_CASES = [
  { name: 'exitcode-0', files: { 'exitcode.txt': '0\n' } },
  { name: 'exitcode-4', files: { 'exitcode.txt': '4\n' } },
  { name: 'aborted-only', files: { 'aborted.txt': '2026-08-30T11:40:00Z\n' } },
  { name: 'neither', files: {} },
  { name: 'exitcode-0-and-aborted', files: { 'exitcode.txt': '0\n', 'aborted.txt': '2026-08-30T11:40:00Z\n' } },
];

Given(
  literal('成果物ディレクトリの組合せ (exitcode.txt=0) / (exitcode.txt=4) / (aborted.txt のみ) / (どちらも無し) / (exitcode.txt=0 と aborted.txt の両方) を用意する'),
  function () {
    this.stateDirs = STATE_CASES.map((state) => {
      const dir = path.join(this.workDir, 'states', state.name, 'green');
      fs.mkdirSync(dir, { recursive: true });
      for (const [name, text] of Object.entries(state.files)) {
        fs.writeFileSync(path.join(dir, name), text);
      }
      return dir;
    });
  },
);

When(literal('状態導出関数をそれぞれに呼ぶ'), function () {
  // 成果物ディレクトリのファイル正本を読み、domain の judge_slot_status で導出する(lib/runner-result.sh の runner_result_repo_slot_status)
  const script = ['set -u', 'source "$1"', 'shift', 'for dir in "$@"; do', '  runner_result_repo_slot_status "$dir"', '  printf \'%s\\n\' "$SLOT_EXECUTION_STATUS"', 'done'];
  // 断片はファイルにして渡す(`bash -c` は、標準入力がソケットのとき利用者の ~/.bashrc を読むことがあり、テストの環境に左右される)
  const scriptFile = path.join(this.workDir, 'state-call.sh');
  fs.writeFileSync(scriptFile, `${script.join('\n')}\n`);
  const proc = spawnSync('bash', [scriptFile, RESULT_LIBRARY, ...this.stateDirs], {
    cwd: this.workDir,
    encoding: 'utf8',
    env: { PATH: process.env.PATH },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  assert.equal(proc.status, 0, `the library call should succeed\n${proc.stderr}`);
  assert.equal(proc.stderr, '');
  this.derivedStates = proc.stdout.split('\n').filter((line) => line.length > 0);
});

Then(literal('結果は順に SUCCEEDED / FAILED / ABORTED / RUNNING / SUCCEEDED である'), function () {
  assert.deepEqual(this.derivedStates, ['SUCCEEDED', 'FAILED', 'ABORTED', 'RUNNING', 'SUCCEEDED']);
});

// ---- When ----

When(literal('`<runner> ... --role green --mode background` を実行する'), function () {
  launch(this, { runId: RUN_ID, role: 'green', mode: 'background' });
});

When(literal('runner を実行する'), function () {
  assert.ok(this.fixedParams && this.implScript, 'fixed_params and the implementation script should be given before');
  writeLocalhostSshMap(this, this.fixedParams);
  launch(this, { runId: RUN_ID, role: 'green', mode: 'background', params: this.params });
});

When(
  literal('`<runner> --run-id 20260830T150000-JOB001-9b8c7d6e --job-id JOB001 --role green --mode background --execution-spec <そのパス>` を実行する'),
  function () {
    launch(this, { runId: RESTORE_RUN_ID, role: 'green', mode: 'background', spec: this.restoredSpec });
  },
);

When(
  literal(
    '`$GREEN_RUNNER --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background --execution-spec facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json -- 20260831` を実行する',
  ),
  function () {
    // --execution-spec の相対パスは、成果物の置き場(RELAY_GATE_ARTIFACT_ROOT)を作業ディレクトリにして文言のまま渡す
    launch(this, {
      runId: RUN_ID,
      role: 'green',
      mode: 'background',
      spec: `facade/${RUN_ID}/execution-spec.json`,
      params: ['20260831'],
      cwd: artifactRoot(this),
    });
  },
);

When(literal('実装が終了コード 0 で終了する'), function () {
  launchPlanned(this);
  assert.ok(implExecuted(this), `the implementation should be executed\n${dump(this)}`);
  assert.equal(resultText(this, 'exitcode.txt'), '0\n', `exitcode.txt\n${dump(this)}`);
});

When(literal('実装が終了する'), function () {
  launchPlanned(this);
  assert.ok(implExecuted(this), `the implementation should be executed\n${dump(this)}`);
});

for (const text of [
  '`<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` を実行する',
  '`<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` を実行する',
]) {
  When(literal(text), function () {
    launch(this, { runId: RUN_ID, role: 'blue', mode: 'foreground' });
  });
}

for (const text of [
  '同じ実体を `<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` で実行する',
  '`<RELAY_GATE_HOME>/runners/standard-runner.sh --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を実行する',
]) {
  When(literal(text), function () {
    launch(this, { runId: RUN_ID, role: 'green', mode: 'background' });
  });
}

// ---- Then: 終了コードと成果物 ----

Then(literal('終了コード 0 で終了し、green/ に started-at.txt stdout.log stderr.log exitcode.txt が揃う'), function () {
  assertExit(this, 0);
  assert.equal(this.lastInvocation.role, 'green');
  assertResultFiles(this);
});

Then(literal('stdout.log は "done"、exitcode.txt は "0" の 1 行、.tmp ファイルは残っていない'), function () {
  assert.equal(resultText(this, 'stdout.log'), 'done\n');
  assert.equal(resultText(this, 'exitcode.txt'), '0\n');
  assertNoTmp(this);
});

Then(
  literal('実行ログの "ssh exec finished run_id=20260830T113000-JOB001-3f9a1c2e role=green exit_code=0" は "runner result published" より前に出る'),
  function () {
    const messages = logEntries(this).map((entry) => entry.message);
    const finished = messages.indexOf(`ssh exec finished run_id=${RUN_ID} role=green exit_code=0`);
    const published = messages.findIndex((message) => message.startsWith('runner result published'));
    assert.ok(finished >= 0 && published >= 0, `both lines should be logged\n${dump(this)}`);
    assert.ok(finished < published, `"ssh exec finished" should come first\n${dump(this)}`);
  },
);

Then(literal('終了コード 6 で終了し、exitcode.txt は "6"、stderr.log は "error: ssh failed host=127.0.0.1 user=<user> exit_code=6" を含む'), function () {
  assertExit(this, 6);
  assert.equal(resultText(this, 'exitcode.txt'), '6\n');
  assertStderrLogLine(this, `error: ssh failed host=127.0.0.1 user=${this.sshUser} exit_code=6`);
  assert.equal(resultText(this, 'started-at.txt'), null);
  assert.equal(resultText(this, 'stdout.log'), '');
  // 記録の置き場を確かめる接続の失敗なので、実装の起動へは進まない
  assert.deepEqual([stubs.allSshCalls(this).length, stubs.sshCalls(this).length], [1, 0]);
});

Then(literal('stdout.log に "2" と "p2 p3" が含まれる'), function () {
  assertExit(this, 0);
  // 実装は "$#" と "$1" を 1 行ずつ出す: 引数は 2 個(固定引数 "p2 p3" と PARAM a)で、1 つ目が空白を含んだまま届く
  assert.deepEqual(stdoutLines(this).slice(0, 2), ['2', 'p2 p3'], dump(this));
  assert.equal(stubs.sshCalls(this).length, 1, 'the implementation should be executed through ssh');
});

Then(literal('終了コード 0 で終了し、実行ログに "job map" を含む行は無い'), function () {
  assertExit(this, 0);
  const hits = readLog(this)
    .split('\n')
    .filter((line) => line.includes('job map'));
  assert.deepEqual(hits, []);
  // run 単位の params(["x"])で実装が起動されている
  assert.equal(resultText(this, 'stdout.log'), 'arg=[x]\n', dump(this));
});

Then(
  literal('exitcode.txt は 2 で、stderr.log に "error: params are not allowed with --execution-spec run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出る'),
  function () {
    assertExit(this, 2);
    assert.equal(resultText(this, 'exitcode.txt'), '2\n');
    assertStderrLogLine(this, `error: params are not allowed with --execution-spec run_id=${RUN_ID} role=green`);
  },
);

Then(literal('SSH コマンドは実行されない'), function () {
  assert.deepEqual(stubs.sshCalls(this), []);
});

Then(
  literal('終了コード 2 で終了し、exitcode.txt は "2"、stderr.log に "error: config file not found path: <RELAY_GATE_CONFIG_DIR>/rapid-crosscheck.env" が出る'),
  function () {
    assertExit(this, 2);
    assert.equal(resultText(this, 'exitcode.txt'), '2\n');
    assertStderrLogLine(this, `error: config file not found path: ${this.configDir}/rapid-crosscheck.env`);
    assert.equal(implExecuted(this), false, 'the implementation should not be executed');
  },
);

Then(literal('RDB スタブの呼び出し記録は無く、3 ファイルは揃っており、完了通知は送られない'), function () {
  assertExit(this, 0);
  assert.deepEqual(stubs.psqlCalls(this), []);
  assertResultFiles(this);
  // 完了通知の送信先(RAPID_CROSSCHECK_RUNNER)は渡していない。実行ログに、解決・保存・実行・公開のほかの動きが無いことも確かめる
  const unexpected = logEntries(this).filter(
    (entry) => entry.level !== 'INFO' || !/^(job map resolved|execution-spec |ssh exec (started|finished)|runner result published) ?/.test(entry.message),
  );
  assert.deepEqual(unexpected, [], dump(this));
});

Then(literal('終了コード 0 で終了し、ssh スタブの呼び出し記録は無い'), function () {
  assertExit(this, 0);
  assert.deepEqual(stubs.sshCalls(this), []);
});

Then(
  literal(
    'stdout.log に <一時ディレクトリ> と runner のプロセスユーザー名が含まれ、実行ログに "INFO local exec started run_id=20260830T113000-JOB001-3f9a1c2e role=blue work_dir=<一時ディレクトリ> script=<スクリプト>" と "INFO local exec finished run_id=20260830T113000-JOB001-3f9a1c2e role=blue exit_code=0" が出る',
  ),
  function () {
    assert.deepEqual(stdoutLines(this).slice(0, 2), [implWorkDir(this), currentUser()], dump(this));
    assertLogged(this, `INFO local exec started run_id=${RUN_ID} role=blue work_dir=${implWorkDir(this)} script=${this.implScript}`);
    assertLogged(this, `INFO local exec finished run_id=${RUN_ID} role=blue exit_code=0`);
  },
);

Then(literal('blue/ に started-at.txt stdout.log stderr.log exitcode.txt が揃い、exitcode.txt は "0" の 1 行である'), function () {
  assert.equal(this.lastInvocation.role, 'blue');
  assertResultFiles(this);
  assert.equal(resultText(this, 'exitcode.txt'), '0\n');
  assertNoTmp(this);
});

Then(literal('stdout.log に <一時ディレクトリ> と、runner を実行したホストのホスト名が含まれる'), function () {
  const hostname = spawnSync('hostname', [], { encoding: 'utf8' }).stdout.trim();
  assert.deepEqual(stdoutLines(this).slice(0, 2), [implWorkDir(this), hostname], dump(this));
});

Then(literal('green/ に started-at.txt stdout.log stderr.log exitcode.txt が揃い、stdout.log は "done"、exitcode.txt は "0" の 1 行である'), function () {
  assert.equal(this.lastInvocation.role, 'green');
  assertResultFiles(this);
  assert.equal(resultText(this, 'stdout.log'), 'done\n');
  assert.equal(resultText(this, 'exitcode.txt'), '0\n');
  assertNoTmp(this);
});

// ---- Then: ssh の起動引数 ----

Then(
  literal(
    '終了コード 0 で終了し、実装の起動の ssh は 1 回だけで、その前に prepare_form の ssh が 1 回あり、どちらも記録した起動引数は先頭から順に "-n"、"-o"、"BatchMode=yes"、"-o"、"ConnectTimeout=30"、"-o"、"ServerAliveInterval=15"、"-o"、"ServerAliveCountMax=4"、"batch@host-green-01" で、実装の起動の ssh の次の引数に "/var/app/work" と "/opt/app/bin/job001.sh" が含まれる(ほかにオプションは無い。記録の片づけの ssh は数えない)',
  ),
  function () {
    assertExit(this, 0);
    const calls = stubs.allSshCalls(this).filter((args) => sshStub.purposeOf(args) !== 'cleanup');
    assert.deepEqual(calls.map(sshStub.purposeOf), ['prepare', 'launch']);
    for (const args of calls) {
      assert.deepEqual(args.slice(0, -1), [...sshStub.OPTIONS, 'batch@host-green-01']);
    }
    const command = calls[1].at(-1);
    assert.ok(command.includes('/var/app/work') && command.includes('/opt/app/bin/job001.sh'), command);
  },
);

Then(literal('終了コード 0 で終了し、実装の起動の ssh は 1 回だけで、記録したすべての ssh の接続先は "batch@host-green-01" である'), function () {
  assertExit(this, 0);
  assert.equal(stubs.sshCalls(this).length, 1);
  for (const args of stubs.allSshCalls(this)) {
    assert.equal(args.at(-2), 'batch@host-green-01');
  }
});

Then(literal('記録した起動引数のどれにも "prod-key" は含まれず、"-i" の引数も無い'), function () {
  const args = stubs.allSshCalls(this).flat();
  assert.deepEqual(
    args.filter((arg) => arg.includes('prod-key') || arg === '-i'),
    [],
  );
});

// ---- Then: execution-spec.json ----

Then(literal('facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.blue.host と slots.blue.user は null である'), function () {
  const blue = readSpec(this, RUN_ID).slots.blue;
  assert.equal(blue.host, null);
  assert.equal(blue.user, null);
});

Then(
  literal('facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.host は "host-green-01"、slots.green.user は "batch" である'),
  function () {
    const green = readSpec(this, RUN_ID).slots.green;
    assert.equal(green.host, 'host-green-01');
    assert.equal(green.user, 'batch');
  },
);

Then(literal('facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json の slots.green.credential_ref は "prod-key" である'), function () {
  assert.equal(readSpec(this, RUN_ID).slots.green.credential_ref, 'prod-key');
});

// ---- Then: 管理 DB と実行ログ ----

Then(literal('slot_executions の該当行は status=SUCCEEDED exit_code=0 で completed_at が設定されている'), function () {
  assertExit(this, 0);
  assert.deepEqual(slotRow(this, RUN_ID), ['SUCCEEDED|0|t'], dump(this));
});

Then(literal('終了コード 0 で終了し、実行ログに "WARN management db not updated run_id=<run_id> role=green" が出る'), function () {
  assertExit(this, 0);
  assertLogged(this, `WARN management db not updated run_id=${RUN_ID} role=green`);
});

Then(literal('slot_executions に行は作成されない'), function () {
  assert.deepEqual(pg.query(this.db, 'SELECT count(*) FROM slot_executions'), ['0']);
});

Then(literal('slot_executions の該当行は status=SUCCEEDED、parallel_runs の該当行は status=COMPLETED で completed_at が設定されている'), function () {
  assertExit(this, 0);
  assert.deepEqual(slotRow(this, RESTORE_RUN_ID), ['SUCCEEDED|0|t'], dump(this));
  assert.deepEqual(parallelRunRow(this, RESTORE_RUN_ID), ['COMPLETED|t'], dump(this));
});

Then(literal('実行ログに "parallel_run status changed from=RUNNING to=COMPLETED run_id=20260830T150000-JOB001-9b8c7d6e" が出る'), function () {
  assertLogged(this, `INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=${RESTORE_RUN_ID}`);
});

Then(literal('parallel_runs の該当行は status=RUNNING のままである(COMPLETED は facade の中継 UC が行う)'), function () {
  assertExit(this, 0);
  assert.deepEqual(parallelRunRow(this, RUN_ID), ['RUNNING|f'], dump(this));
  // slot の終端の更新は行われている(parallel_runs だけを更新しない)
  assert.deepEqual(slotRow(this, RUN_ID), ['SUCCEEDED|0|t'], dump(this));
});

// ---- 実行中の runner を外から見る Scenario(強制終了・停止・ロック・公開の失敗)の補助 ----
// runner は foreground のローカル実行で、facade と同じく running.lock を取って渡す。終わりは world.runnerExited で待つ

const HEADER_LOCAL_5 = 'job_id,work_dir,script,fixed_params,hang_detect_limit_minutes';

function blueFile(world, name) {
  return path.join(runDir(world, RUN_ID), 'blue', name);
}

function writeLocalImpl(world, body) {
  writeImpl(world, body);
  writeMap(world, 'blue', HEADER_LOCAL_5, `JOB001,${implWorkDir(world)},${world.implScript},[],60`);
}

// 合図のファイル(<script>.go)が置かれるまで続く実装
function writeWaitingImpl(world, after) {
  writeLocalImpl(world, ['until [ -e "$0.go" ]; do sleep 0.1; done', ...after]);
}

function letImplFinish(world) {
  fs.writeFileSync(`${world.implScript}.go`, '');
}

const LOCKED_LAUNCH = ['lock="$1"; shift', 'exec {fd}>>"$lock"', 'flock -x "$fd"', 'RELAY_GATE_RUNNING_LOCK_FD="$fd" exec "$@"'];

function startRunnerWithLock(world) {
  const launcher = path.join(world.workDir, 'locked-launch.sh');
  fs.writeFileSync(launcher, `${LOCKED_LAUNCH.join('\n')}\n`);
  fs.mkdirSync(path.join(runDir(world, RUN_ID), 'blue'), { recursive: true });
  world.lastInvocation = { args: [], runId: RUN_ID, role: 'blue' };
  world.lockFile = path.join(runDir(world, RUN_ID), 'running.lock');
  world.runner = spawn(
    'bash',
    [launcher, world.lockFile, STANDARD_RUNNER, '--run-id', RUN_ID, '--job-id', 'JOB001', '--role', 'blue', '--mode', 'foreground'],
    { cwd: world.workDir, env: runnerEnv(world, 'blue', false), stdio: 'ignore', detached: true },
  );
  world.runnerExited = new Promise((resolve) => world.runner.on('exit', (code, signal) => resolve({ code, signal })));
  waitUntil(() => implExecuted(world) && fs.existsSync(blueFile(world, 'impl-process.txt')), 'the implementation to start');
  world.implPid = Number(fs.readFileSync(blueFile(world, 'impl-process.txt'), 'utf8').split(' ')[0]);
}

function groupAlive(pid) {
  try {
    process.kill(-pid, 0);
    return true;
  } catch {
    return false;
  }
}

function lockIsFree(world) {
  return spawnSync('flock', ['-n', '-x', world.lockFile, 'true']).status === 0;
}

After(function () {
  for (const pid of [this.runner && this.runner.pid, this.implPid]) {
    if (pid && groupAlive(pid)) {
      process.kill(-pid, 'SIGKILL');
    }
  }
  if (this.leftChildPidFile && fs.existsSync(this.leftChildPidFile)) {
    try {
      process.kill(Number(fs.readFileSync(this.leftChildPidFile, 'utf8')), 'SIGKILL');
    } catch {
      // 既に終わっている
    }
  }
  // 合図を待ったままの実装(SSH 先の代わりで動くものを含む)。この Scenario の一時ディレクトリの名前を持つものに限る
  if (this.workDir) {
    spawnSync('pkill', ['-KILL', '-f', '--', `${this.workDir}/impl-bin/`]);
  }
  if (this.readOnlyDir && fs.existsSync(this.readOnlyDir)) {
    fs.chmodSync(this.readOnlyDir, 0o755);
  }
});

// ---- judge_slot_status は結果不明と停止未確認を中止まで RUNNING とする ----

Given(literal('foreground の outcome.txt=result-unknown と exitcode.txt=6 に、(追加なし) / (aborted.txt) を組み合わせ、background の outcome.txt=stop-unconfirmed と exitcode.txt=6 も用意する'), function () {
  this.stateDirs = [
    { 'outcome.txt': 'result-unknown\n' },
    { 'outcome.txt': 'result-unknown\n', 'aborted.txt': '' },
    { 'outcome.txt': 'stop-unconfirmed\n' },
  ].map((files, index) => {
    const dir = path.join(this.workDir, `state-outcome-${index}`);
    fs.mkdirSync(dir);
    for (const [name, text] of Object.entries({ 'exitcode.txt': '6\n', ...files })) {
      fs.writeFileSync(path.join(dir, name), text);
    }
    return dir;
  });
});

Then(literal('結果は順に RUNNING / ABORTED / RUNNING である'), function () {
  assert.deepEqual(this.derivedStates, ['RUNNING', 'ABORTED', 'RUNNING']);
});

// ---- runner が強制終了されても実装の番号と終了コードが残る ----

Given(literal('ローカル実行の実装が実行中で、impl-process.txt に番号と開始時刻がある'), function () {
  writeWaitingImpl(this, ['exit 4']);
  startRunnerWithLock(this);
  const [pid, start] = fs.readFileSync(blueFile(this, 'impl-process.txt'), 'utf8').split(' ');
  const stat = fs.readFileSync(`/proc/${pid}/stat`, 'utf8');
  assert.equal(stat.slice(stat.lastIndexOf(')') + 2).split(' ')[19], start);
});

When(literal('runner へ KILL を送る'), async function () {
  this.runner.kill('SIGKILL');
  assert.equal((await this.runnerExited).signal, 'SIGKILL');
});

Then(literal('実装は動き続け、終わると impl-exitcode.txt に実装の終了コードが残る'), function () {
  assert.ok(groupAlive(this.implPid), 'the implementation should keep running');
  assert.equal(fs.existsSync(blueFile(this, 'impl-exitcode.txt')), false);
  letImplFinish(this);
  waitUntil(() => fs.existsSync(blueFile(this, 'impl-exitcode.txt')), 'impl-exitcode.txt');
  assert.equal(fs.readFileSync(blueFile(this, 'impl-exitcode.txt'), 'utf8'), '4\n');
});

// ---- runner だけが消えても、実装が終わるまで running.lock は外れない ----

Given(literal('foreground のローカル実行の実装が実行中で、runner は running.lock のファイル記述子を引き継いでいる'), function () {
  writeWaitingImpl(this, ['exit 0']);
  startRunnerWithLock(this);
  assert.equal(lockIsFree(this), false);
});

Then(literal('実装が終わるまで別のプロセスは running.lock を取れず、実装が終わると取れる'), function () {
  assert.ok(groupAlive(this.implPid));
  assert.equal(lockIsFree(this), false, 'the lock should be held while the implementation is running');
  letImplFinish(this);
  waitUntil(() => lockIsFree(this), 'running.lock to be released');
});

// ---- 実装は running.lock を引き継がない ----

Given(literal('実装が、終了後も残る子プロセスを 1 つ起動する'), function () {
  writeLocalImpl(this, ['setsid sleep 60 >/dev/null 2>&1 </dev/null &', 'echo "$!" >"$0.child"', 'exit 0']);
  this.leftChildPidFile = `${this.implScript}.child`;
});

When(literal('runner が終わる'), async function () {
  startRunnerWithLock(this);
  assert.equal((await this.runnerExited).code, 0, dump(this));
});

Then(literal('子プロセスが残っていても、running.lock を別のプロセスが取れる'), function () {
  const child = Number(fs.readFileSync(this.leftChildPidFile, 'utf8'));
  assert.doesNotThrow(() => process.kill(child, 0), 'the left child should still be running');
  waitUntil(() => lockIsFree(this), 'running.lock to be released', 5000);
  assert.doesNotThrow(() => process.kill(child, 0), 'the left child should still be running');
});

// ---- runner は成果物を公開できなくても実装の終了コードで終わる ----

Given(literal('foreground の実装の実行中に、成果物の置き場が書き込みできなくなる'), function () {
  assert.notEqual(process.getuid(), 0, 'environment: root can write anywhere; run the tests as a non-root user');
  writeWaitingImpl(this, ['echo done', 'exit 4']);
  startRunnerWithLock(this);
  this.readOnlyDir = path.join(runDir(this, RUN_ID), 'blue');
  fs.chmodSync(this.readOnlyDir, 0o555);
});

When(literal('実装が標準出力に "done" を書いて終了コード 4 で終わる'), async function () {
  letImplFinish(this);
  this.runnerExit = await this.runnerExited;
});

Then(literal('runner は終了コード 4 で終わり、確定名の exitcode.txt は無く、ほかの場所に出力のファイルを作らない'), function () {
  assert.deepEqual(this.runnerExit, { code: 4, signal: null });
  assert.equal(fs.existsSync(blueFile(this, 'exitcode.txt')), false);
  const copies = fs.readdirSync(this.workDir, { recursive: true }).filter((name) => {
    const file = path.join(this.workDir, name);
    return fs.statSync(file).isFile() && path.dirname(file) !== this.readOnlyDir && fs.readFileSync(file, 'utf8') === 'done\n';
  });
  assert.deepEqual(copies, []);
});

// ---- runner は記録なしの実行で出力をそのまま流す ----

Given(literal('環境変数 RELAY_GATE_RECORD=off があり、実装は標準出力に "done"、標準エラーに "e1" を書いて終了コード 4 で終わる'), function () {
  overrides(this).RELAY_GATE_RECORD = 'off';
  writeLocalImpl(this, ['echo done', 'echo e1 >&2', 'exit 4']);
});

When(literal('runner を --mode foreground で起動する'), function () {
  const args = ['--run-id', RUN_ID, '--job-id', 'JOB001', '--role', 'blue', '--mode', 'foreground'];
  const proc = spawnSync(STANDARD_RUNNER, args, { cwd: this.workDir, encoding: 'utf8', env: runnerEnv(this, 'blue', false) });
  this.result = { status: proc.status, stdout: proc.stdout, stderr: proc.stderr };
});

Then(literal('runner の標準出力は "done"、標準エラーは "e1"、終了コードは 4 で、facade/ の下に何も作られない'), function () {
  assert.deepEqual(this.result, { status: 4, stdout: 'done\n', stderr: 'e1\n' });
  assert.equal(fs.existsSync(path.join(artifactRoot(this), 'facade')), false);
});

// ---- TERM を受けてから時間をかけて終わる実装の停止を待つ ----

Given(literal('実装は TERM を受けると 5 秒かけて片付けて終わり、STOP_TIMEOUT_SEC は 30 である'), function () {
  fs.writeFileSync(path.join(this.configDir, 'job-runtime.env'), 'STOP_TIMEOUT_SEC=30\n');
  // KILL されれば片付けの終わりの印(<script>.cleaned)は残らない
  writeLocalImpl(this, ['trap \'sleep 5; : >"$0.cleaned"; exit 0\' TERM', ': >"$0.trapped"', 'while :; do sleep 0.1; done']);
});

When(literal('runner が停止の要求を受ける'), { timeout: 60000 }, async function () {
  startRunnerWithLock(this);
  waitUntil(() => fs.existsSync(`${this.implScript}.trapped`), 'the trap to be set');
  this.runner.kill('SIGTERM');
  this.abortedWhileAlive = false;
  let exited = false;
  this.runnerExited.then(() => { exited = true; });
  while (!exited) {
    // aborted.txt を先に見る(見つけた後にグループが残っていれば、早すぎる公開)
    const aborted = fs.existsSync(blueFile(this, 'aborted.txt'));
    if (aborted && groupAlive(this.implPid)) {
      this.abortedWhileAlive = true;
    }
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
});

Then(literal('実装のプロセスグループに 1 つも残らなくなるまで aborted.txt は無く、5 秒後に aborted.txt が公開され、KILL は送られない'), function () {
  assert.equal(this.abortedWhileAlive, false, 'aborted.txt must not exist while the group is alive');
  assert.ok(fs.existsSync(blueFile(this, 'aborted.txt')), dump(this));
  assert.ok(fs.existsSync(`${this.implScript}.cleaned`), 'the implementation should finish its cleanup without KILL');
});

// ---- SSH の接続の記録と切断(接続先の代わりは ssh のスタブ) ----

// blue(foreground)の行を SSH 実行にする
function writeBlueSshMap(world) {
  writeMap(world, 'blue', HEADER_7, `JOB001,host-blue-01,batch,${implWorkDir(world)},${world.implScript},[],60`);
}

// blue(foreground)の runner を起動し、終わるのを待たない
function startBlueRunner(world, runId = RUN_ID, umask = '022') {
  fs.mkdirSync(path.join(runDir(world, runId), 'blue'), { recursive: true });
  world.lastInvocation = { args: [], runId, role: 'blue' };
  const runner = spawn(
    'bash',
    ['-c', 'umask "$1"; shift; exec "$@"', 'launch', umask, STANDARD_RUNNER, '--run-id', runId, '--job-id', 'JOB001', '--role', 'blue', '--mode', 'foreground'],
    { cwd: world.workDir, env: runnerEnv(world, 'blue', false), stdio: 'ignore', detached: true },
  );
  world.runner = runner;
  world.runnerExited = new Promise((resolve) => runner.on('exit', (status) => resolve(status)));
}

async function runBlueRunner(world, runId, umask) {
  startBlueRunner(world, runId, umask);
  world.result = { status: await world.runnerExited, stdout: '', stderr: '' };
}

// 実装の起動の回数を <script>.starts に残す
const COUNT_START = 'echo "$$" >>"$0.starts"';

function implStarts(world) {
  return fs.readFileSync(`${world.implScript}.starts`, 'utf8').trimEnd().split('\n').length;
}

function remoteRecord(world, name) {
  return sshStub.recordFile(stubs.sshRecord(world), RUN_ID, 'blue', name);
}

// SSH 先で、合図まで続く実装を動かし始める
function startRemoteImpl(world) {
  writeImpl(world, [COUNT_START, 'until [ -e "$0.go" ]; do sleep 0.1; done', 'exit 0']);
  stubs.installSsh(world, 'remote');
  writeBlueSshMap(world);
  startBlueRunner(world);
  waitUntil(() => implExecuted(world) && fs.existsSync(remoteRecord(world, 'pid')), 'the remote implementation to start');
  world.implPid = Number(fs.readFileSync(remoteRecord(world, 'pid'), 'utf8').split(' ')[0]);
}

When(literal('runner が foreground で実装を起動する'), async function () {
  await runBlueRunner(this, RUN_ID, '027');
});

// ---- runner は起動後に SSH が切れたらつなぎ直さずに結果不明にする ----

Given(
  literal('PATH 上の ssh を、prepare_form には "relay-gate-record=yes" を出し、実装の起動では "part" を出して 255 で終わるスタブに置き換えている'),
  function () {
    writeImpl(this, ['exit 0']);
    stubs.installSsh(this, 'body', { body: ['echo part', 'exit 255'] });
    writeBlueSshMap(this);
  },
);

Then(
  literal('終了コード 6 で終了し、outcome.txt は "result-unknown" の 1 行、stdout.log は "part" で、ssh の起動は prepare_form と実装の起動の 2 回だけである'),
  function () {
    assertExit(this, 6);
    assert.equal(resultText(this, 'outcome.txt'), 'result-unknown\n');
    assert.equal(resultText(this, 'stdout.log'), 'part\n');
    assert.deepEqual(stubs.allSshCalls(this).map(sshStub.purposeOf), ['prepare', 'launch']);
  },
);

// ---- 実装の動く環境は直接起動したときと変わらない ----

function givenUmaskImpl(world, remote) {
  writeImpl(world, ['umask', ': >made.txt']);
  stubs.installSsh(world, 'remote');
  if (remote) {
    writeBlueSshMap(world);
  } else {
    writeMap(world, 'blue', HEADER_7, `JOB001,,,${implWorkDir(world)},${world.implScript},[],60`);
  }
  world.remoteImpl = remote;
}

Given(literal('SSH 実行 の実装が、自分の umask を標準出力へ書き、作業ディレクトリに made.txt を作る'), function () {
  givenUmaskImpl(this, true);
});

Given(literal('ローカル実行 の実装が、自分の umask を標準出力へ書き、作業ディレクトリに made.txt を作る'), function () {
  givenUmaskImpl(this, false);
});

Then(literal('stdout.log の umask と made.txt の権限は、`cd work_dir && script` を同じ方法で直接実行したときと同じである'), function () {
  assertExit(this, 0);
  assert.equal(stubs.sshCalls(this).length, this.remoteImpl ? 1 : 0);
  const made = path.join(implWorkDir(this), 'made.txt');
  const mode = fs.statSync(made).mode;
  fs.rmSync(made);
  const direct = spawnSync('bash', ['-c', `umask 027; cd '${implWorkDir(this)}' && '${this.implScript}'`], { encoding: 'utf8' });
  assert.equal(resultText(this, 'stdout.log'), direct.stdout);
  assert.equal(mode, fs.statSync(made).mode);
});

// ---- 実行中に接続先が再起動したら結果不明とする ----

Given(literal('SSH 先で実装が実行中である'), function () {
  startRemoteImpl(this);
});

When(literal('接続先が再起動し、ssh が 255 で終わる'), async function () {
  sshStub.cut(stubs.sshRecord(this));
  this.result = { status: await this.runnerExited, stdout: '', stderr: '' };
  process.kill(-this.implPid, 'SIGKILL');
});

Then(literal('runner はつなぎ直さずに outcome.txt=result-unknown と exitcode.txt=6 を公開する'), function () {
  assertExit(this, 6);
  assert.equal(resultText(this, 'outcome.txt'), 'result-unknown\n');
  assert.equal(resultText(this, 'exitcode.txt'), '6\n');
  assert.deepEqual(stubs.allSshCalls(this).map(sshStub.purposeOf), ['prepare', 'launch']);
});

// ---- 記録を残せない接続先でも実装を 2 回起動しない ----

Given(literal('接続先に setsid が無く、実装は 127 で終わる'), function () {
  writeImpl(this, [COUNT_START, 'exit 127']);
  stubs.installSsh(this, 'remote', { noRecord: true });
  writeBlueSshMap(this);
});

Then(literal('実装は記録なしの形で 1 回だけ起動され、exitcode.txt は 127 である'), function () {
  assertExit(this, 127);
  assert.equal(resultText(this, 'exitcode.txt'), '127\n');
  assert.equal(implStarts(this), 1);
  assert.equal(stubs.sshCalls(this)[0].at(-1), `cd ${implWorkDir(this)} && ${this.implScript}`);
  assertLogged(this, `WARN remote implementation record is not available run_id=${RUN_ID} role=blue host=host-blue-01`);
});

When(literal('同じ接続先で実行中に ssh が 255 で終わる'), async function () {
  // 2 回目の run(別の run_id)。実装は合図まで続く
  writeImpl(this, [COUNT_START, 'echo "$$" >"$0.pid"', 'until [ -e "$0.go" ]; do sleep 0.1; done']);
  fs.rmSync(`${this.implScript}.starts`);
  startBlueRunner(this, RESTORE_RUN_ID);
  waitUntil(() => fs.existsSync(`${this.implScript}.pid`), 'the implementation to start');
  sshStub.cut(stubs.sshRecord(this));
  this.result = { status: await this.runnerExited, stdout: '', stderr: '' };
});

Then(literal('exitcode.txt は 6 で、実装はもう一度起動されない'), function () {
  letImplFinish(this);
  assertExit(this, 6);
  assert.equal(resultText(this, 'exitcode.txt'), '6\n');
  assert.equal(resultText(this, 'outcome.txt'), 'result-unknown\n');
  assert.equal(implStarts(this), 1);
});

// ---- 記録の置き場を確かめる接続に失敗したら起動前の失敗とする ----

Given(literal('foreground の接続先へ ssh がつながらない'), function () {
  writeImpl(this, ['exit 0']);
  stubs.installSsh(this, 'refuse');
  writeBlueSshMap(this);
  writeMap(this, 'green', HEADER_7, `JOB001,,,${implWorkDir(this)},${this.implScript},[],60`);
});

When(literal('runner が foreground で実装を起動しようとする'), async function () {
  await runBlueRunner(this);
});

Then(
  literal('exitcode.txt は 6 で、started-at.txt は無く、検証の受け持ちは green を起動せずに skipped.txt へ "reason=foreground-not-started" を残す'),
  function () {
    assertExit(this, 6);
    assert.equal(resultText(this, 'exitcode.txt'), '6\n');
    assert.equal(resultText(this, 'started-at.txt'), null);
    const flags = ['BLUE_MODE=foreground', 'BLUE_IMPL=v1', `BLUE_RUNNER=${STANDARD_RUNNER}`, 'GREEN_MODE=background', 'GREEN_IMPL=v2', `GREEN_RUNNER=${STANDARD_RUNNER}`, 'RAPID_CROSSCHECK_MODE=off'];
    fs.writeFileSync(path.join(this.configDir, 'feature-flag.env'), `${flags.join('\n')}\n`);
    const proc = spawnSync(path.join(FACADE_HOME, 'bin', 'facade.sh'), ['--run-id', RUN_ID, '--only', 'background', 'JOB001'], {
      cwd: this.workDir, encoding: 'utf8', env: runnerEnv(this, 'blue', false),
    });
    assert.equal(proc.status, 0, proc.stderr);
    assert.equal(fs.readFileSync(path.join(runDir(this, RUN_ID), 'green', 'skipped.txt'), 'utf8'), 'reason=foreground-not-started\n');
    assert.equal(implExecuted(this), false);
  },
);

// ---- 同じ run の再起動で前の実装が動いていれば起動しない ----

Given(literal('runner が消え、SSH 先の記録に pid があって実装は動き続けており、exitcode.txt は無い'), async function () {
  startRemoteImpl(this);
  this.runner.kill('SIGKILL');
  await this.runnerExited;
  assert.ok(groupAlive(this.implPid));
  assert.equal(resultText(this, 'exitcode.txt'), null);
});

When(literal('同じ run_id / role で runner を通常起動する'), async function () {
  await runBlueRunner(this);
});

Then(
  literal(
    '実装は新しく起動されず、runner は待たずに outcome.txt=result-unknown と exitcode.txt=6 を公開し、SSH 先の実装は動き続けて接続先の記録に終了コードを残す',
  ),
  function () {
    assertExit(this, 6);
    assert.equal(resultText(this, 'outcome.txt'), 'result-unknown\n');
    assert.equal(resultText(this, 'exitcode.txt'), '6\n');
    assert.equal(implStarts(this), 1);
    assert.ok(groupAlive(this.implPid));
    letImplFinish(this);
    waitUntil(() => fs.existsSync(remoteRecord(this, 'exitcode')), 'the remote exitcode record');
    assert.equal(fs.readFileSync(remoteRecord(this, 'exitcode'), 'utf8'), '0\n');
  },
);
