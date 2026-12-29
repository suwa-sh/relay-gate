// tier BDD(③)の step 定義: execution-spec.json を確定保存する(uc_id=43850d68、tier-facade)。
// feature: facade/features/persist-execution-spec.feature(tier-facade.md「ティア完了条件(BDD)」の転写)。
// S2 test-scaffold が生成した skeleton の step 文言(feature から転写したリテラル)を完全一致の正規表現で受け、S4 で実装した。
// ここに定義するのは、同じディレクトリの既存の step 定義に一致しない文言だけ(既存の step と同じ文言を再定義しない)。
// 再利用する既存の step: 「正しいジョブマップがある」(resolve-execution-target-from-job-map.steps.js)。
// World と Before / After は configure-feature-flags.steps.js のものを使う(ここには置かない)。
// I/O 境界は実体で検証する(一時ディレクトリ・実ファイル・実プロセス):
//   - バッククォートで runner IF の引数を書いた When: 標準の slot runner(facade/runners/standard-runner.sh)を、facade が渡すのと
//     同じ環境変数と runner IF の引数で実プロセスとして起動する。runner は保存に成功すると続けて実装を実行する
//     (UC「実装スクリプトを実行して Runner Result を出力する」)ため、PATH の先頭に ssh のスタブを置き(support/runner-stubs.js)、
//     仕様の例示のホスト名へ実際に接続しない。成果物(execution-spec.json・lock・一時ファイル)・stderr.log・実行ログ・失敗時の終了コードで判定する
//   - 「… runner の保存フェーズを実行する」「保存フェーズを実行する」「… 同時に起動する」: 自作の runner と同じく、別の bash プロセスで
//     共通ライブラリ lib/runner-resolve.sh と lib/runner-spec.sh を source し、標準の slot runner と同じ順(resolve_execution_target →
//     runner_resolve_guard_existing_result → finalize_execution_spec)で関数を呼ぶ。保存の段の終了コードは finalize_execution_spec の
//     戻り値と RUNNER_SPEC_EXIT_CODE で受け取る(関数の名前と受け取り方は CLI 契約 runner IF の standard_runner.runner_spec_library)。
//     成果物と実行ログは Scenario の置き場に書く(1 回だけ実行する)
// Given が要点だけを書いている Scenario は、書かれていない列・ジョブマップを仕様のほかの例示の値で補う(書かれた値は変えない)。
// 鍵ファイルの Given(/home/batch/.ssh/id_green)は、テストから実在の /home に書けないため、Scenario の一時ディレクトリの下の
// home/batch/.ssh/id_green に置いて読み替える(credential_ref の値は仕様の文字列のまま)。
// 残留 lock の経過秒数は、現在時刻を RELAY_GATE_NOW で固定し、lock の mtime をその 120 秒前にして作る(sleep しない)。
// この機能は管理 DB に触らない(RAPID_CROSSCHECK_MODE=off)。リポジトリの中にはファイルを書かない。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const stubs = require('./support/runner-stubs');

const FACADE_HOME = path.resolve(__dirname, '../..');
const STANDARD_RUNNER = path.join(FACADE_HOME, 'runners', 'standard-runner.sh');
const RESOLVE_LIBRARY = path.join(FACADE_HOME, 'lib', 'runner-resolve.sh');
const SPEC_LIBRARY = path.join(FACADE_HOME, 'lib', 'runner-spec.sh');
const RUNNER_SCRIPT_NAME = 'standard-runner.sh';

const RUN_ID = '20260830T113000-JOB001-3f9a1c2e';
const RESTORE_RUN_ID = '20260830T150000-JOB001-9b8c7d6e';
const HEADER_9 = 'job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,credential_ref,map_version';
const HEADER_LOCAL_5 = 'job_id,work_dir,script,fixed_params,hang_detect_limit_minutes';
// 仕様の例示(spec.md「run 開始時に自 slot の節を保存する」・canonical C1)の行
const GREEN_ROW = {
  host: 'host-green-01',
  user: 'batch',
  work_dir: '/var/app/work',
  script: '/opt/app/bin/job001.sh',
  fixed_params: '"[""--mode"",""full""]"',
  hang_detect_limit_minutes: '60',
  credential_ref: 'ssh-key-green',
  map_version: 'map-v3',
};
const BLUE_ROW = {
  host: 'host-blue-01',
  user: 'batch',
  work_dir: '/var/legacy/work',
  script: '/opt/legacy/bin/job001.sh',
  fixed_params: '[]',
  hang_detect_limit_minutes: '0',
  credential_ref: 'ssh-key-blue',
  map_version: 'map-v3',
};
const DEFAULT_ROWS = { blue: BLUE_ROW, green: GREEN_ROW };
const DEFAULT_MODES = { blue: 'foreground', green: 'background' };
// canonical C1 の例示の節
const SLOT_EXAMPLES = {
  blue: {
    mode: 'foreground', host: 'host-blue-01', user: 'batch', script: '/opt/legacy/bin/job001.sh', work_dir: '/var/legacy/work',
    fixed_params: [], hang_detect_limit_minutes: 0, credential_ref: 'ssh-key-blue', map_version: 'map-v3', impl_version: 'blue-2.9.1',
    finalized_at: '2026-08-30T11:30:01Z',
  },
  green: {
    mode: 'background', host: 'host-green-01', user: 'batch', script: '/opt/app/bin/job001.sh', work_dir: '/var/app/work',
    fixed_params: ['--mode', 'full'], hang_detect_limit_minutes: 60, credential_ref: 'ssh-key-green', map_version: 'map-v3',
    impl_version: 'green-1.4.0', finalized_at: '2026-08-30T11:30:00Z',
  },
};
// 鍵ファイルの中身(読み替えた鍵ファイルに書き、execution-spec.json に現れないことを確かめる)
const KEY_BODY = 'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ-relay-gate-test-only';

function literal(text) {
  return new RegExp('^' + text.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&') + '$');
}

// ---- 置き場 ----

function artifactRoot(world) {
  return path.join(world.workDir, 'artifacts');
}

function logDir(world) {
  return path.join(world.workDir, 'logs');
}

function runDir(world, runId) {
  return path.join(artifactRoot(world), 'facade', runId || RUN_ID);
}

function specFile(world, runId) {
  return path.join(runDir(world, runId), 'execution-spec.json');
}

function mapFile(world, role) {
  return path.join(world.configDir, `${role}-job-map.csv`);
}

// slot ジョブマップ(9 列)を書く。overrides は例示の行の値の差し替え
function writeSlotMap(world, role, overrides) {
  const row = { ...DEFAULT_ROWS[role], ...overrides };
  const cells = HEADER_9.split(',').map((column) => (column === 'job_id' ? 'JOB001' : row[column]));
  fs.mkdirSync(world.configDir, { recursive: true });
  fs.writeFileSync(mapFile(world, role), `${HEADER_9}\n${cells.join(',')}\n`);
}

// Given が書いていない role のジョブマップを、例示の行で補う
function ensureSlotMap(world, role) {
  if (!fs.existsSync(mapFile(world, role))) {
    writeSlotMap(world, role, {});
  }
}

// canonical C1 の例示から、指定した節だけを持つ execution-spec.json を書く
function writeSpec(world, roles) {
  const document = {
    schema_version: '1',
    run_id: RUN_ID,
    parent_run_id: null,
    job_id: 'JOB001',
    params: ['20260830'],
    rapid_crosscheck_mode: 'off',
    slots: Object.fromEntries(roles.map((role) => [role, SLOT_EXAMPLES[role]])),
  };
  fs.mkdirSync(runDir(world), { recursive: true });
  fs.writeFileSync(specFile(world), `${JSON.stringify(document, null, 2)}\n`);
  world.initialSpec = document;
}

// facade が runner へ渡すのと同じ環境変数(テストのプロセスの環境は引き継がない)。impl: 自 slot の *_IMPL(null は渡さない)。
// PATH の先頭は ssh のスタブ(保存の後の実行の段が、仕様の例示のホスト名へ実際に接続しないようにする)
function slotEnv(world, role, impl) {
  const env = {
    PATH: stubs.runnerPath(world),
    RELAY_GATE_CONFIG_DIR: world.configDir,
    RELAY_GATE_ARTIFACT_ROOT: artifactRoot(world),
    RELAY_GATE_LOG_DIR: logDir(world),
    RAPID_CROSSCHECK_MODE: 'off',
    BLUE_JOB_MAP_CSV: mapFile(world, 'blue'),
    GREEN_JOB_MAP_CSV: mapFile(world, 'green'),
  };
  if (impl !== null) {
    env[`${role.toUpperCase()}_IMPL`] = impl;
  }
  if (world.clockNow) {
    env.RELAY_GATE_NOW = world.clockNow;
  }
  if (process.env.TMPDIR) {
    env.TMPDIR = process.env.TMPDIR;
  }
  return { ...env, ...(world.slotEnvOverrides || {}) };
}

// ---- 起動 ----

// step 文言のバッククォートの中の runner IF の引数(先頭の <runner> を除く)
function parseInvocation(world, text) {
  const tokens = text.match(/`([^`]+)`/)[1].split(' ').slice(1);
  const args = tokens.map((token) => (token === '<path>' ? specFile(world, RESTORE_RUN_ID) : token));
  return { args, role: args[args.indexOf('--role') + 1], runId: args[args.indexOf('--run-id') + 1] };
}

// 標準の slot runner を実プロセスとして起動する(プロセスの stdout / stderr に出さないことも確かめる)
function runRunner(world, text, impl) {
  const invocation = parseInvocation(world, text);
  const proc = spawnSync(STANDARD_RUNNER, invocation.args, {
    cwd: world.workDir,
    encoding: 'utf8',
    env: slotEnv(world, invocation.role, impl),
  });
  assert.equal(proc.error, undefined, `spawn failed: ${proc.error}`);
  assert.equal(proc.stdout, '', `the runner should not write to stdout\n${proc.stdout}`);
  assert.equal(proc.stderr, '', `the runner should not write to stderr\n${proc.stderr}`);
  world.result = { status: proc.status };
  world.lastRole = invocation.role;
  world.lastRunId = invocation.runId;
}

// 標準の slot runner と同じ順で共通ライブラリの関数を呼ぶ bash の断片(自作の runner の形)。結果を `名前=値` の行で出す
const SAVE_PHASE_SCRIPT = [
  'set -u',
  'source "$1"',
  'source "$2"',
  'shift 2',
  'run_id="$1" job_id="$2" role="$3" mode="$4"',
  'shift 4',
  `if ! resolve_execution_target ${RUNNER_SCRIPT_NAME} "$run_id" "$job_id" "$role" "$@"; then`,
  "  printf 'phase=resolve\\nexit_code=%s\\n' \"$RUNNER_RESOLVE_EXIT_CODE\"",
  '  exit 0',
  'fi',
  'if ! runner_resolve_guard_existing_result "$run_id" "$role"; then',
  "  printf 'phase=guard\\nexit_code=%s\\n' \"$RUNNER_RESOLVE_EXIT_CODE\"",
  '  exit 0',
  'fi',
  'status=0',
  `finalize_execution_spec ${RUNNER_SCRIPT_NAME} "$run_id" "$job_id" "$role" "$mode" "$@" || status=$?`,
  "printf 'phase=save\\nstatus=%s\\nexit_code=%s\\nuri=%s\\n' \"$status\" \"$RUNNER_SPEC_EXIT_CODE\" \"$RUNNER_SPEC_URI\"",
].join('\n');

function saveScriptFile(world) {
  // 断片はファイルにして渡す(`bash -c` は、標準入力がソケットのとき利用者の ~/.bashrc を読むことがある)
  const file = path.join(world.workDir, 'save-phase-call.sh');
  fs.writeFileSync(file, `${SAVE_PHASE_SCRIPT}\n`);
  return file;
}

function saveArgs(world, role) {
  return [saveScriptFile(world), RESOLVE_LIBRARY, SPEC_LIBRARY, RUN_ID, 'JOB001', role, DEFAULT_MODES[role]];
}

function parseSaveOutput(role, proc) {
  assert.equal(proc.status, 0, `the library call should finish\n--- stdout ---\n${proc.stdout}\n--- stderr ---\n${proc.stderr}`);
  assert.equal(proc.stderr, '', `the library should not write to stderr\n${proc.stderr}`);
  const values = { role };
  for (const line of proc.stdout.split('\n').filter((entry) => entry !== '')) {
    const separator = line.indexOf('=');
    values[line.slice(0, separator)] = line.slice(separator + 1);
  }
  return values;
}

// 保存の段を 1 回実行する(共通ライブラリの呼び出し)。終了コードは、保存の段まで進んだときは finalize_execution_spec の結果
function runSavePhase(world, role) {
  ensureSlotMap(world, role);
  const proc = spawnSync('bash', saveArgs(world, role), {
    cwd: world.workDir,
    encoding: 'utf8',
    env: slotEnv(world, role, `${role}-1.0.0`),
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  assert.equal(proc.error, undefined, `spawn failed: ${proc.error}`);
  world.save = parseSaveOutput(role, proc);
  world.lastRole = role;
  world.lastRunId = RUN_ID;
}

// 2 つの role の保存の段を同時に起動し、両方の終わりを待つ
function runSavePhaseConcurrently(world, roles) {
  roles.forEach((role) => ensureSlotMap(world, role));
  return Promise.all(
    roles.map(
      (role) =>
        new Promise((resolve, reject) => {
          const child = spawn('bash', saveArgs(world, role), {
            cwd: world.workDir,
            env: slotEnv(world, role, `${role}-1.0.0`),
            stdio: ['ignore', 'pipe', 'pipe'],
          });
          let stdout = '';
          let stderr = '';
          child.stdout.on('data', (chunk) => {
            stdout += chunk;
          });
          child.stderr.on('data', (chunk) => {
            stderr += chunk;
          });
          child.on('error', reject);
          child.on('close', (status) => resolve(parseSaveOutput(role, { status, stdout, stderr })));
        }),
    ),
  ).then((results) => {
    world.saves = results;
  });
}

// ---- 確かめる ----

function readLog(world) {
  const file = path.join(logDir(world), `${RUNNER_SCRIPT_NAME}.log`);
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '';
}

function dump(world) {
  return `--- result ---\n${JSON.stringify(world.result || world.save || world.saves)}\n--- execution log ---\n${readLog(world)}`;
}

// 実行ログに、行形式 `{script} {run_id} {ローカル日時} {LEVEL} {message}` で LEVEL と message の行がある(prefix=true は前方一致)
function assertLogLine(world, level, message, prefix) {
  const pattern = /^(\S+) (\S+) (\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}) (\S+) (.*)$/;
  const hit = readLog(world)
    .split('\n')
    .map((line) => line.match(pattern))
    .some(
      (match) =>
        match &&
        match[1] === RUNNER_SCRIPT_NAME &&
        match[2] === world.lastRunId &&
        match[4] === level &&
        (prefix ? match[5].startsWith(message) : match[5] === message),
    );
  assert.ok(hit, `execution log should include "${level} ${message}"\n${dump(world)}`);
}

function readSpec(world, runId) {
  const file = specFile(world, runId);
  assert.ok(fs.existsSync(file), `execution-spec.json should exist: ${file}\n${dump(world)}`);
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function slotCount(world, role) {
  const text = fs.readFileSync(specFile(world), 'utf8');
  return (text.match(new RegExp(`"${role}"\\s*:`, 'g')) || []).length;
}

// 保存の段の終了コード 0(finalize_execution_spec が 0 を返し、runner が終える値が無い)
function assertSaved(save) {
  assert.equal(save.phase, 'save', `the save phase should be reached: ${JSON.stringify(save)}`);
  assert.equal(save.status, '0', `finalize_execution_spec should return 0: ${JSON.stringify(save)}`);
  assert.equal(save.exit_code, '', `no exit code should be set: ${JSON.stringify(save)}`);
}

// ---- Given ----

Given(literal('RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB001-3f9a1c2e/ が空である'), function () {
  fs.mkdirSync(runDir(this), { recursive: true });
  assert.deepEqual(fs.readdirSync(runDir(this)), []);
});

Given(literal('RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB001 の行(hang_detect_limit_minutes=60)がある'), function () {
  writeSlotMap(this, 'green', { hang_detect_limit_minutes: '60' });
});

Given(
  literal('RELAY_GATE_CONFIG_DIR/blue-job-map.csv のヘッダーが "job_id,work_dir,script,fixed_params,hang_detect_limit_minutes" で JOB001 の行がある'),
  function () {
    fs.writeFileSync(mapFile(this, 'blue'), `${HEADER_LOCAL_5}\nJOB001,/var/legacy/work,/opt/legacy/bin/job001.sh,[],0\n`);
  },
);

Given(literal('execution-spec.json に slots.blue(host=host-blue-01)だけがある'), function () {
  writeSpec(this, ['blue']);
});

Given(literal('ジョブマップの host を host-green-02 に変更した'), function () {
  writeSlotMap(this, 'green', { host: 'host-green-02', map_version: 'map-v4' });
});

Given(literal('空の run ディレクトリがある'), function () {
  fs.mkdirSync(runDir(this), { recursive: true });
  assert.deepEqual(fs.readdirSync(runDir(this)), []);
});

Given(literal('ジョブマップの credential_ref が ssh-key-green である'), function () {
  writeSlotMap(this, 'green', { credential_ref: 'ssh-key-green' });
});

Given(literal('ジョブマップの credential_ref が /home/batch/.ssh/id_green である(ジョブマップの検証では warn して受理される値)'), function () {
  writeSlotMap(this, 'green', { credential_ref: '/home/batch/.ssh/id_green' });
});

Given(literal('実行環境に SSH 秘密鍵 /home/batch/.ssh/id_green が存在する'), function () {
  const keyFile = path.join(this.workDir, 'home', 'batch', '.ssh', 'id_green');
  fs.mkdirSync(path.dirname(keyFile), { recursive: true });
  fs.writeFileSync(keyFile, `-----BEGIN OPENSSH PRIVATE KEY-----\n${KEY_BODY}\n-----END OPENSSH PRIVATE KEY-----\n`, { mode: 0o600 });
  this.keyFile = keyFile;
});

Given(literal('execution-spec.json が 2026-08-30T11:30:01(TZ=UTC 前提)の更新日時で存在する'), function () {
  const file = specFile(this, RESTORE_RUN_ID);
  fs.mkdirSync(path.join(path.dirname(file), 'green'), { recursive: true });
  fs.writeFileSync(file, `${JSON.stringify({ schema_version: '1', run_id: RESTORE_RUN_ID, slots: { green: SLOT_EXAMPLES.green } })}\n`);
  const mtime = new Date('2026-08-30T11:30:01Z');
  fs.utimesSync(file, mtime, mtime);
  this.restoreSpecMtimeMs = fs.statSync(file).mtimeMs;
});

Given(literal('run ディレクトリに mtime が 120 秒前の execution-spec.lock がある'), function () {
  this.clockNow = '2026-08-30T11:30:00Z';
  const lock = path.join(runDir(this), 'execution-spec.lock');
  fs.mkdirSync(lock, { recursive: true });
  const mtime = new Date(Date.parse(this.clockNow) - 120 * 1000);
  fs.utimesSync(lock, mtime, mtime);
});

Given(literal('facade/<run_id>/ が読み取り専用である'), function () {
  // role ディレクトリは facade が作るもの(Runner Result の置き場)。run ディレクトリそのものを読み取り専用にする
  fs.mkdirSync(path.join(runDir(this), 'green'), { recursive: true });
  fs.chmodSync(runDir(this), 0o555);
  this.readOnlyDir = runDir(this);
});

// ---- When ----

When(
  literal(
    '`<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background -- 20260830` を環境変数 RAPID_CROSSCHECK_MODE=off GREEN_IMPL=green-1.4.0 で保存フェーズまで実行する',
  ),
  function () {
    runRunner(this, '`<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background -- 20260830`', 'green-1.4.0');
  },
);

When(
  literal('`<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground` を環境変数 RAPID_CROSSCHECK_MODE=off BLUE_IMPL=blue-2.9.1 で保存フェーズまで実行する'),
  function () {
    runRunner(this, '`<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role blue --mode foreground`', 'blue-2.9.1');
  },
);

When(
  literal('`<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を GREEN_IMPL 未設定で保存フェーズまで実行する'),
  function () {
    runRunner(this, '`<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background`', null);
  },
);

for (const text of ['green runner の保存フェーズを実行する', '同じ run_id で green runner の保存フェーズを実行する', '保存フェーズを実行する']) {
  When(literal(text), function () {
    try {
      runSavePhase(this, 'green');
    } finally {
      if (this.readOnlyDir) {
        fs.chmodSync(this.readOnlyDir, 0o755);
      }
    }
  });
}

When(literal('blue runner と green runner の保存フェーズを同時に起動する'), function () {
  return runSavePhaseConcurrently(this, ['blue', 'green']);
});

When(
  literal(
    '`<runner> --run-id 20260830T150000-JOB001-9b8c7d6e --job-id JOB001 --role green --mode background --execution-spec <path>` を保存フェーズまで実行する',
  ),
  function () {
    runRunner(
      this,
      '`<runner> --run-id 20260830T150000-JOB001-9b8c7d6e --job-id JOB001 --role green --mode background --execution-spec <path>`',
      null,
    );
  },
);

// ---- Then ----

Then(literal('execution-spec.json が存在し、.tmp と .lock は存在しない'), function () {
  assert.ok(fs.statSync(specFile(this)).isFile(), `execution-spec.json should be a file\n${dump(this)}`);
  assert.equal(fs.existsSync(`${specFile(this)}.tmp`), false, 'execution-spec.json.tmp should not remain');
  assert.equal(fs.existsSync(path.join(runDir(this), 'execution-spec.lock')), false, 'execution-spec.lock should not remain');
});

Then(
  literal('JSON の run_id は "20260830T113000-JOB001-3f9a1c2e"、parent_run_id は null、params は ["20260830"]、rapid_crosscheck_mode は "off" である'),
  function () {
    const spec = readSpec(this);
    assert.equal(spec.run_id, RUN_ID);
    assert.equal(spec.parent_run_id, null);
    assert.deepEqual(spec.params, ['20260830']);
    assert.equal(spec.rapid_crosscheck_mode, 'off');
  },
);

Then(
  literal('slots.green.mode は "background"、slots.green.hang_detect_limit_minutes は 60、slots.green.impl_version は "green-1.4.0" であり、slots.blue は無い'),
  function () {
    const spec = readSpec(this);
    assert.equal(spec.slots.green.mode, 'background');
    assert.equal(spec.slots.green.hang_detect_limit_minutes, 60);
    assert.equal(spec.slots.green.impl_version, 'green-1.4.0');
    assert.equal(Object.prototype.hasOwnProperty.call(spec.slots, 'blue'), false, 'slots.blue should not exist');
  },
);

Then(
  literal('slots.blue.host / user / credential_ref / map_version は JSON の null であり、slots.blue.impl_version は "blue-2.9.1" である'),
  function () {
    const blue = readSpec(this).slots.blue;
    assert.ok(blue, `slots.blue should exist\n${dump(this)}`);
    for (const key of ['host', 'user', 'credential_ref', 'map_version']) {
      assert.ok(Object.prototype.hasOwnProperty.call(blue, key), `slots.blue.${key} should exist`);
      assert.equal(blue[key], null, `slots.blue.${key}`);
    }
    assert.equal(blue.impl_version, 'blue-2.9.1');
  },
);

Then(
  literal('終了コード 2 で終了し、stderr.log に "error: option required option=GREEN_IMPL" が含まれ、execution-spec.json に slots.green は無い'),
  function () {
    assert.equal(this.result.status, 2, `exit code\n${dump(this)}`);
    const roleDir = path.join(runDir(this), 'green');
    assert.equal(fs.readFileSync(path.join(roleDir, 'exitcode.txt'), 'utf8'), '2\n');
    const lines = fs.readFileSync(path.join(roleDir, 'stderr.log'), 'utf8').split('\n');
    assert.ok(lines.includes('error: option required option=GREEN_IMPL'), `stderr.log\n${lines.join('\n')}`);
    if (fs.existsSync(specFile(this))) {
      assert.equal(Object.prototype.hasOwnProperty.call(readSpec(this).slots, 'green'), false, 'slots.green should not exist');
    }
  },
);

Then(literal('slots.blue.host は host-blue-01 のままで、slots.green が追加されている'), function () {
  assertSaved(this.save);
  const spec = readSpec(this);
  assert.deepEqual(spec.slots.blue, SLOT_EXAMPLES.blue, 'slots.blue should be unchanged');
  assert.equal(spec.slots.green.host, 'host-green-01');
  assert.equal(spec.slots.green.impl_version, 'green-1.0.0');
});

Then(literal('run_id / job_id / params は変わっていない'), function () {
  const spec = readSpec(this);
  for (const key of ['schema_version', 'run_id', 'parent_run_id', 'job_id', 'params', 'rapid_crosscheck_mode']) {
    assert.deepEqual(spec[key], this.initialSpec[key], key);
  }
});

Then(literal('終了コード 0 で、slots.green.host は host-green-01 のままで slots.green は 1 つだけである'), function () {
  assertSaved(this.save);
  const spec = readSpec(this);
  assert.deepEqual(spec.slots.green, SLOT_EXAMPLES.green, 'slots.green should be unchanged');
  assert.equal(slotCount(this, 'green'), 1, 'slots.green should appear once');
});

Then(literal('実行ログに "INFO execution-spec slot already exists run_id=20260830T113000-JOB001-3f9a1c2e role=green" が出る'), function () {
  assertLogLine(this, 'INFO', 'execution-spec slot already exists run_id=20260830T113000-JOB001-3f9a1c2e role=green');
});

Then(literal('両方が終了コード 0 で終了し、execution-spec.json に slots.blue と slots.green が両方あり lock は残っていない'), function () {
  assert.equal(this.saves.length, 2);
  this.saves.forEach((save) => assertSaved(save));
  const spec = readSpec(this);
  assert.equal(spec.slots.blue.mode, 'foreground');
  assert.equal(spec.slots.green.mode, 'background');
  assert.equal(slotCount(this, 'blue'), 1);
  assert.equal(slotCount(this, 'green'), 1);
  assert.equal(fs.existsSync(path.join(runDir(this), 'execution-spec.lock')), false, 'execution-spec.lock should not remain');
});

Then(literal('slots.green.credential_ref は "ssh-key-green" であり、ファイル全体に "/home/" や "BEGIN" を含む文字列は無い'), function () {
  assertSaved(this.save);
  assert.equal(readSpec(this).slots.green.credential_ref, 'ssh-key-green');
  const text = fs.readFileSync(specFile(this), 'utf8');
  assert.equal(text.includes('/home/'), false, `execution-spec.json should not include /home/\n${text}`);
  assert.equal(text.includes('BEGIN'), false, `execution-spec.json should not include BEGIN\n${text}`);
});

Then(literal('slots.green.credential_ref は "/home/batch/.ssh/id_green" であり、鍵ファイルの内容はファイル全体のどこにも含まれない'), function () {
  assertSaved(this.save);
  assert.equal(readSpec(this).slots.green.credential_ref, '/home/batch/.ssh/id_green');
  const text = fs.readFileSync(specFile(this), 'utf8');
  for (const line of fs.readFileSync(this.keyFile, 'utf8').split('\n').filter((entry) => entry !== '')) {
    assert.equal(text.includes(line), false, `execution-spec.json should not include the key line "${line}"`);
  }
  assert.equal(text.includes(this.keyFile), false, 'execution-spec.json should not include the key file path in the test');
});

Then(literal('execution-spec.json の更新日時は変わらない'), function () {
  assert.equal(fs.statSync(specFile(this, RESTORE_RUN_ID)).mtimeMs, this.restoreSpecMtimeMs, `mtime\n${dump(this)}`);
});

Then(literal('終了コード 0 で保存が完了し、実行ログに "WARN stale execution-spec lock reclaimed run_id=<run_id> age_seconds=120" が出る'), function () {
  assertSaved(this.save);
  assert.ok(readSpec(this).slots.green, 'slots.green should be saved');
  assert.equal(fs.existsSync(path.join(runDir(this), 'execution-spec.lock')), false, 'execution-spec.lock should not remain');
  assertLogLine(this, 'WARN', `stale execution-spec lock reclaimed run_id=${RUN_ID} age_seconds=120`);
});

Then(literal('終了コード 6 で終了し、実行ログに "ERROR execution-spec write failed" が出る'), function () {
  assert.equal(this.save.phase, 'save', `the save phase should be reached: ${JSON.stringify(this.save)}`);
  assert.notEqual(this.save.status, '0');
  assert.equal(this.save.exit_code, '6', `exit code\n${dump(this)}`);
  assertLogLine(this, 'ERROR', 'execution-spec write failed', true);
  assert.equal(fs.readFileSync(path.join(runDir(this), 'green', 'exitcode.txt'), 'utf8'), '6\n');
});

// ---- 2026-12-15 の仕様の反映で追加した Scenario の step ----
// 追加分: 保存前の環境変数の検査(RAPID_CROSSCHECK_MODE の未設定・空・範囲外、*_IMPL との検査の順、自 slot の節がある再起動)4 件と、
// 共通ライブラリ lib/runner-spec.sh の呼び方(CLI 契約 runner IF の standard_runner.runner_spec_library)2 件。
//   - 環境変数の検査の 4 件: 「facade.sh を介さない起動」の終了コードを見るため、どれも標準の slot runner を実プロセスとして起動する
//     (「… runner の保存フェーズを … で実行する」も同じ。保存の段で止まるので、後続の実行の段には届かない)
//   - 呼び方の 2 件: 自作の runner と同じく、別の bash プロセスで共通ライブラリを source して契約の呼び方で関数を呼ぶ。
//     Given は呼び出しの並びを控えるだけで、When が 1 つの bash プロセスで解決 → 二重起動の判定 → 保存の入口を続けて呼ぶ
//     (関数の結果はシェルの変数なので、同じシェルで呼ぶ必要がある)。結果はプロセスの stdout ではなく結果ファイルへ書く
// 次の文言は既存の step 定義(resolve-execution-target-from-job-map.steps.js)に一致するため、ここでは定義しない。
// その step が読む World の値(world.result.status / world.lastInvocation = {runId, role} / world.custom の options_kept・trap_kept・
// stdout・stderr)を、ここの When で揃える:
//   - 「終了コード 2 で終了し、exitcode.txt は "2" の 1 行である」
//   - 「source の前後で set のオプションと EXIT の trap は変わらず、source と関数の呼び出しでプロセスの stdout と stderr には何も出ていない」

const CUSTOM_RUNNER_SCRIPT_NAME = 'my-runner.sh';
const GREEN_RUNNER_ARGS = ['--run-id', RUN_ID, '--job-id', 'JOB001', '--role', 'green', '--mode', 'background'];

// execution-spec.json の今のバイト列を控える(「内容は変わらず」を確かめるため)
function rememberSpecText(world) {
  world.initialSpecText = fs.readFileSync(specFile(world), 'utf8');
}

// 標準の slot runner を green で起動する。env は slotEnv に重ねる値(undefined は渡さない)
function runGreenRunner(world, overrides) {
  ensureSlotMap(world, 'green');
  const env = { ...slotEnv(world, 'green', null), ...overrides };
  for (const key of Object.keys(env)) {
    if (env[key] === undefined) delete env[key];
  }
  const proc = spawnSync(STANDARD_RUNNER, GREEN_RUNNER_ARGS, { cwd: world.workDir, encoding: 'utf8', env });
  assert.equal(proc.error, undefined, `spawn failed: ${proc.error}`);
  assert.equal(proc.stdout, '', `the runner should not write to stdout\n${proc.stdout}`);
  assert.equal(proc.stderr, '', `the runner should not write to stderr\n${proc.stderr}`);
  world.result = { status: proc.status };
  world.lastRole = 'green';
  world.lastRunId = RUN_ID;
  world.lastInvocation = { runId: RUN_ID, role: 'green' };
}

function greenFile(world, name) {
  return path.join(runDir(world), 'green', name);
}

function assertStderrLogIs(world, line) {
  const text = fs.readFileSync(greenFile(world, 'stderr.log'), 'utf8');
  assert.equal(text, `${line}\n`, `stderr.log should be the one line "${line}"\n--- stderr.log ---\n${text}`);
}

function assertExitcodeTwo(world) {
  assert.equal(world.result.status, 2, `exit code\n${dump(world)}`);
  assert.equal(fs.readFileSync(greenFile(world, 'exitcode.txt'), 'utf8'), '2\n', 'exitcode.txt should be "2" in one line');
}

function assertSpecUnchanged(world) {
  assert.equal(fs.readFileSync(specFile(world), 'utf8'), world.initialSpecText, 'execution-spec.json should be unchanged');
}

function assertNoSpec(world) {
  assert.equal(fs.existsSync(specFile(world)), false, `execution-spec.json should not exist\n${dump(world)}`);
}

// 自作の runner の断片。$1 = lib/runner-resolve.sh、$2 = lib/runner-spec.sh、$3 = 結果ファイル。
// EXIT の trap を設定してから解決のライブラリを source し、解決 → 二重起動の判定 → 保存のライブラリの source → 保存の入口の順に呼ぶ。
// 2 回の source のそれぞれの前後で set のオプションと EXIT の trap を比べる(関数を呼んだ後の状態は約束されないため、source だけを比べる)
function customSpecScript(resolveLine, guardLine, finalizeLine) {
  const compare = [
    'after_options="$(set +o)"',
    'after_flags="$-"',
    'after_trap="$(trap -p EXIT)"',
    '{ [ "$before_options" = "$after_options" ] && [ "$before_flags" = "$after_flags" ]; } || options_kept=0',
    '{ [ "$before_trap" = "$after_trap" ] && [ -n "$after_trap" ]; } || trap_kept=0',
  ];
  const remember = ['before_options="$(set +o)"', 'before_flags="$-"', 'before_trap="$(trap -p EXIT)"'];
  return [
    'set -u',
    "trap ': custom runner exit' EXIT",
    'result_file="$3"',
    'options_kept=1',
    'trap_kept=1',
    ...remember,
    'source "$1"',
    ...compare,
    'resolve_status=0',
    `${resolveLine} || resolve_status=$?`,
    'guard_status=0',
    `${guardLine} || guard_status=$?`,
    ...remember,
    'source "$2"',
    ...compare,
    'status=0',
    `${finalizeLine} || status=$?`,
    '{',
    "  printf 'resolve_status=%s\\n' \"$resolve_status\"",
    "  printf 'guard_status=%s\\n' \"$guard_status\"",
    "  printf 'status=%s\\n' \"$status\"",
    "  printf 'exit_code=%s\\n' \"${RUNNER_SPEC_EXIT_CODE-}\"",
    "  printf 'uri=%s\\n' \"${RUNNER_SPEC_URI-}\"",
    "  printf 'options_kept=%s\\n' \"$options_kept\"",
    "  printf 'trap_kept=%s\\n' \"$trap_kept\"",
    '} >"$result_file"',
    'trap - EXIT',
  ].join('\n');
}

// Given が控えた解決・二重起動の判定の呼び出しに続けて、step 文言の保存の入口の呼び出しを 1 つの bash プロセスで実行する
function runCustomSpecRunner(world, finalizeLine) {
  assert.ok(world.customCalls, 'the resolve and guard calls should be given before calling finalize_execution_spec');
  const scriptFile = path.join(world.workDir, CUSTOM_RUNNER_SCRIPT_NAME);
  const resultFile = path.join(world.workDir, 'my-runner.result');
  fs.writeFileSync(scriptFile, `${customSpecScript(world.customCalls.resolve, world.customCalls.guard, finalizeLine)}\n`);
  const env = { ...slotEnv(world, 'green', null), ...world.customEnv };
  for (const key of Object.keys(env)) {
    if (env[key] === undefined) delete env[key];
  }
  const proc = spawnSync('bash', [scriptFile, RESOLVE_LIBRARY, SPEC_LIBRARY, resultFile], {
    cwd: world.workDir,
    encoding: 'utf8',
    env,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  assert.equal(proc.error, undefined, `spawn failed: ${proc.error}`);
  assert.equal(proc.status, 0, `the custom runner should finish\n--- stdout ---\n${proc.stdout}\n--- stderr ---\n${proc.stderr}`);
  const values = {};
  for (const line of fs.readFileSync(resultFile, 'utf8').split('\n').slice(0, -1)) {
    const separator = line.indexOf('=');
    values[line.slice(0, separator)] = line.slice(separator + 1);
  }
  world.custom = { ...values, stdout: proc.stdout, stderr: proc.stderr };
  world.lastRole = 'green';
  world.lastRunId = RUN_ID;
  world.lastInvocation = { runId: RUN_ID, role: 'green' };
  assert.equal(world.custom.resolve_status, '0', `resolve_execution_target should return 0: ${JSON.stringify(world.custom)}`);
  assert.equal(world.custom.guard_status, '0', `runner_resolve_guard_existing_result should return 0: ${JSON.stringify(world.custom)}`);
}

// ---- Given ----

Given(literal('RELAY_GATE_ARTIFACT_ROOT/facade/20260830T113000-JOB001-3f9a1c2e/ が空で、正しいジョブマップがある'), function () {
  fs.mkdirSync(runDir(this), { recursive: true });
  assert.deepEqual(fs.readdirSync(runDir(this)), []);
  writeSlotMap(this, 'green', {});
});

Given(literal('execution-spec.json に slots.blue だけがある(rapid_crosscheck_mode=background)'), function () {
  writeSpec(this, ['blue']);
  const document = { ...this.initialSpec, rapid_crosscheck_mode: 'background' };
  fs.writeFileSync(specFile(this), `${JSON.stringify(document, null, 2)}\n`);
  this.initialSpec = document;
  rememberSpecText(this);
});

Given(literal('execution-spec.json に slots.green(host=host-green-01)があり、green/ に exitcode.txt も aborted.txt もまだ無い'), function () {
  writeSpec(this, ['green']);
  fs.mkdirSync(path.join(runDir(this), 'green'), { recursive: true });
  assert.equal(fs.existsSync(greenFile(this, 'exitcode.txt')), false);
  assert.equal(fs.existsSync(greenFile(this, 'aborted.txt')), false);
  rememberSpecText(this);
});

Given(
  literal(
    'RELAY_GATE_CONFIG_DIR / RELAY_GATE_ARTIFACT_ROOT / RELAY_GATE_LOG_DIR と RAPID_CROSSCHECK_MODE=off GREEN_IMPL=green-1.4.0 を設定し、RELAY_GATE_CONFIG_DIR/green-job-map.csv に JOB001 の行(hang_detect_limit_minutes=60)がある',
  ),
  function () {
    // 置き場の 3 つと RAPID_CROSSCHECK_MODE=off は slotEnv が渡す
    this.customEnv = { GREEN_IMPL: 'green-1.4.0' };
    writeSlotMap(this, 'green', { hang_detect_limit_minutes: '60' });
  },
);

Given(
  literal(
    '自作の runner が EXIT の trap を設定してから lib/runner-resolve.sh を source し、`resolve_execution_target my-runner.sh 20260830T113000-JOB001-3f9a1c2e JOB001 green 20260830` と `runner_resolve_guard_existing_result 20260830T113000-JOB001-3f9a1c2e green` が戻り値 0 を返した',
  ),
  function () {
    // 呼び出しの並びを控える(When が同じ bash プロセスで続けて呼び、戻り値 0 を確かめる)
    this.customCalls = {
      resolve: `resolve_execution_target ${CUSTOM_RUNNER_SCRIPT_NAME} ${RUN_ID} JOB001 green 20260830`,
      guard: `runner_resolve_guard_existing_result ${RUN_ID} green`,
    };
  },
);

Given(literal('自作の runner が解決の入口と二重起動の判定を戻り値 0 で終え、GREEN_IMPL が未設定である'), function () {
  writeSlotMap(this, 'green', {});
  this.customEnv = { GREEN_IMPL: undefined };
  this.customCalls = {
    resolve: `resolve_execution_target ${CUSTOM_RUNNER_SCRIPT_NAME} ${RUN_ID} JOB001 green`,
    guard: `runner_resolve_guard_existing_result ${RUN_ID} green`,
  };
});

// ---- When ----

// Scenario Outline の <状態>(未設定 / 空文字)
When(
  /^`<runner> --run-id 20260830T113000-JOB001-3f9a1c2e --job-id JOB001 --role green --mode background` を GREEN_IMPL=green-1\.4\.0 と RAPID_CROSSCHECK_MODE (未設定|空文字) で保存フェーズまで実行する\(facade\.sh を介さない起動\)$/,
  function (state) {
    runGreenRunner(this, { GREEN_IMPL: 'green-1.4.0', RAPID_CROSSCHECK_MODE: state === '未設定' ? undefined : '' });
  },
);

for (const text of [
  'green runner の保存フェーズを GREEN_IMPL=green-1.4.0 RAPID_CROSSCHECK_MODE=maybe で実行する(facade.sh を介さない起動)',
  '同じ run_id で green runner の保存フェーズを GREEN_IMPL=green-1.4.0 RAPID_CROSSCHECK_MODE=maybe で実行する',
]) {
  When(literal(text), function () {
    runGreenRunner(this, { GREEN_IMPL: 'green-1.4.0', RAPID_CROSSCHECK_MODE: 'maybe' });
  });
}

When(literal('green runner の保存フェーズを GREEN_IMPL と RAPID_CROSSCHECK_MODE の両方が未設定で実行する'), function () {
  runGreenRunner(this, { GREEN_IMPL: undefined, RAPID_CROSSCHECK_MODE: undefined });
});

for (const text of [
  '続けて lib/runner-spec.sh を source し、`finalize_execution_spec my-runner.sh 20260830T113000-JOB001-3f9a1c2e JOB001 green background 20260830` を呼ぶ',
  '`finalize_execution_spec my-runner.sh 20260830T113000-JOB001-3f9a1c2e JOB001 green background` を呼ぶ',
]) {
  When(literal(text), function () {
    runCustomSpecRunner(this, text.match(/`([^`]+)`/)[1]);
  });
}

// ---- Then ----

Then(
  literal('終了コード 2 で終了し、green/ に stdout.log / stderr.log / exitcode.txt が揃い、exitcode.txt は "2" の 1 行である'),
  function () {
    for (const name of ['stdout.log', 'stderr.log', 'exitcode.txt']) {
      assert.ok(fs.existsSync(greenFile(this, name)), `green/${name} should exist\n${dump(this)}`);
    }
    assertExitcodeTwo(this);
  },
);

Then(literal('stderr.log は "error: option required option=RAPID_CROSSCHECK_MODE" の 1 行で、"hint:" で始まる行は無い'), function () {
  assertStderrLogIs(this, 'error: option required option=RAPID_CROSSCHECK_MODE');
});

Then(literal('facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json は存在しない'), function () {
  assertNoSpec(this);
});

Then(literal('stderr.log は "error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe" の 1 行で、"hint:" で始まる行は無い'), function () {
  assertStderrLogIs(this, 'error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe');
});

Then(literal('execution-spec.json の内容は変わらず、slots.green は無い'), function () {
  assertSpecUnchanged(this);
  assert.equal(Object.prototype.hasOwnProperty.call(readSpec(this).slots, 'green'), false, 'slots.green should not exist');
});

Then(
  literal('終了コード 2 で終了し、stderr.log は "error: option required option=GREEN_IMPL" の 1 行で、"RAPID_CROSSCHECK_MODE" を含む行は無い'),
  function () {
    assert.equal(this.result.status, 2, `exit code\n${dump(this)}`);
    assertStderrLogIs(this, 'error: option required option=GREEN_IMPL');
  },
);

Then(literal('exitcode.txt は "2" の 1 行で、facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json は存在しない'), function () {
  assertExitcodeTwo(this);
  assertNoSpec(this);
});

Then(literal('終了コード 2 で終了し、stderr.log は "error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe" の 1 行である'), function () {
  assertExitcodeTwo(this);
  assertStderrLogIs(this, 'error: invalid value env=RAPID_CROSSCHECK_MODE value=maybe');
});

Then(literal('execution-spec.json の内容は変わらず、実行ログに "execution-spec slot already exists" は出ない'), function () {
  assertSpecUnchanged(this);
  assert.equal(readLog(this).includes('execution-spec slot already exists'), false, `execution log\n${readLog(this)}`);
});

Then(
  literal('戻り値は 0 で、RUNNER_SPEC_URI は <RELAY_GATE_ARTIFACT_ROOT>/facade/20260830T113000-JOB001-3f9a1c2e/execution-spec.json である'),
  function () {
    assert.equal(this.custom.status, '0', `finalize_execution_spec should return 0: ${JSON.stringify(this.custom)}`);
    assert.equal(this.custom.uri, specFile(this));
  },
);

Then(
  literal(
    'そのファイルの slots.green.mode は "background"、slots.green.hang_detect_limit_minutes は 60、params は ["20260830"] である(source しても EXECUTION_TARGET_* は消えていない)',
  ),
  function () {
    const spec = readSpec(this);
    assert.equal(spec.slots.green.mode, 'background');
    // 解決の結果(EXECUTION_TARGET_*)がジョブマップの値のまま保存されている = source で消えていない
    assert.equal(spec.slots.green.hang_detect_limit_minutes, 60);
    assert.equal(spec.slots.green.host, GREEN_ROW.host);
    assert.equal(spec.slots.green.script, GREEN_ROW.script);
    assert.deepEqual(spec.params, ['20260830']);
  },
);

Then(literal('戻り値は 0 以外で、RUNNER_SPEC_EXIT_CODE は 2 である'), function () {
  assert.notEqual(this.custom.status, '0', `finalize_execution_spec should not return 0: ${JSON.stringify(this.custom)}`);
  assert.equal(this.custom.exit_code, '2', `RUNNER_SPEC_EXIT_CODE: ${JSON.stringify(this.custom)}`);
});

Then(literal('green/exitcode.txt は "2" の 1 行で(関数が Runner Result を揃え済み)、execution-spec.json は存在しない'), function () {
  assert.equal(fs.readFileSync(greenFile(this, 'exitcode.txt'), 'utf8'), '2\n');
  assertNoSpec(this);
});

// ---- foreground の runner は実際の速報クロスチェックのモードを保存する ----

Given(literal('環境変数 RAPID_CROSSCHECK_MODE=off と RELAY_GATE_RECORD_CROSSCHECK_MODE=background が渡されている'), function () {
  this.slotEnvOverrides = { RAPID_CROSSCHECK_MODE: 'off', RELAY_GATE_RECORD_CROSSCHECK_MODE: 'background' };
});

When(literal('foreground の runner が execution-spec.json を新しく作る'), function () {
  ensureSlotMap(this, 'blue');
  runRunner(this, `\`<runner> --run-id ${RUN_ID} --job-id JOB001 --role blue --mode foreground\``, 'v1');
});

Then(literal('rapid_crosscheck_mode は "background" である'), function () {
  assert.equal(readSpec(this).rapid_crosscheck_mode, 'background', dump(this));
});
