// ATDD(①)step definition。uc_id=f0147a84 / branch_slug=relay-foreground-slot-result(S7 atdd で実装)。
// 対象は uc-map の atdd_scenarios の 10 件だけ:
//   @atdd_SPEC-001-03-1 / -2 / -3、@atdd_SPEC-002-01-2、@atdd_SPEC-002-02-1 / -2 / -3、@atdd_SPEC-005-05-1、
//   @atdd_SPEC-012-01-1、@atdd_SPEC-012-02-1
// features/atdd/SPEC-*.feature の本文は生成物で、変更しない。
// step 文言は feature から転写したリテラルを正規表現で完全一致させる(先行機能の step ファイルと同じ方式)。
// このファイルが定義するのは、他の機能の step ファイルに定義の無い step だけ(同じ文言を再定義すると ambiguous になる)。
// @atdd_SPEC-002-01-2 の 3 step は select-slot-mode-and-launch-runners.steps.js に定義済みで、ここでは再定義しない(回帰の見張り)。
// World と Before / After は configure-feature-flags.steps.js のもの、後始末(After / AfterAll)は select-slot-mode-and-launch-runners.steps.js のものを使う。
//
// I/O 境界は実体で検証する(補助は features/uc/steps/support/facade-harness.js):
//   - facade/bin/facade.sh を実プロセスとして起動し、ジョブスケジューラが受け取るもの(標準出力・標準エラーの生のバイト列、終了コード)で判定する
//   - slot の実装は一時ディレクトリに置いた実装スクリプトで、配置した標準の slot runner が実行する(facade → 標準の slot runner → 実装スクリプト)
//   - 管理 DB は initdb + pg_ctl の一時 PostgreSQL(参照名は一時の pg_service.conf で結び付ける。認証情報の値は読まない・出さない)
// 受入基準は要点だけを書いているため、書かれていない値(mode・実装・ジョブマップなど)は仕様の例示に沿って補う。
// 読み替え(根拠: docs/impl/latest/f0147a84/issues/20261219_154000_cross-uc-scenarios.md の 4. 5. 6.):
//   - SPEC-002-02-2 / SPEC-005-05-1(速報クロスチェックの失敗): 速報クロスチェックの機能はまだ無い。同 issue の 6. の案 A(オーケストレータの決定)で作る。
//     green を終了コード 1 にして応答が foreground の 3 ファイルと同じことを見たうえで、テストが管理 DB の速報の行を失敗の状態にし
//     (暫定注入・契約確定後に削除。injectRapidFailure / injectRapidComparisonFailure)、もう 1 回実行しても応答が変わらないことを見る
//   - SPEC-002-02-3 の後半「実行日時の履歴はジョブスケジューラが保持する」: 外部の責務で判定できない。前半(応答は 3 チャネルだけで、
//     stdout.log / stderr.log に付け足しが無い)だけを判定する
//   - SPEC-012-01-1「任意のスクリプト」: いま配置ディレクトリにある入口(facade.sh / validate-config.sh / 標準の slot runner)を対象にする
//   - SPEC-012-02-1「ジョブスケジューラの実行履歴」: ジョブスケジューラが持つ情報(ジョブ ID と facade の終了コード)から、
//     同じ run_id の成果物ディレクトリと実行ログの行へたどれることを判定する
// リポジトリの中にはファイルを書かない。書くのは World の root(Scenario ごとの一時ディレクトリ)の中だけ。
'use strict';
const { Given, Then, When } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const h = require('../../uc/steps/support/facade-harness');

const { literal } = h;

const HEADER_LOCAL_5 = 'job_id,work_dir,script,fixed_params,hang_detect_limit_minutes';
const RESULT_FILES = ['stdout.log', 'stderr.log', 'exitcode.txt'];
const SCHEMA_JSON = path.join(h.REPO_ROOT, 'packages/contracts/management-db/schema.json');
const PARALLEL = 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background';
const GREEN_ONLY = 'BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off';
const BLUE_ONLY = 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off';
// 実装が出す内容(slot ごとに違う内容にして、どちらの結果が返ったかを見分ける)
const BLUE_RESULT = { stdout: 'blue: processed 120 rows\n', stderr: 'blue: warn skipped 2 rows\n', code: 3 };
const GREEN_RESULT = { stdout: 'green: processed 120 rows\n', stderr: 'green: warn skipped 1 row\n', code: 0 };

// ---- 前提の組み立て ----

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
  world.flags[`${slot.toUpperCase()}_RUNNER`] = h.deployStandardRunner(world);
  world.rfrImpl = { ...(world.rfrImpl || {}), [slot]: { stdout: Buffer.from(stdout), stderr: Buffer.from(stderr), code } };
}

// feature flag を載せ(前の値は捨てる)、off でない slot に実装を割り当て、検証を通る値を補う。速報クロスチェックが off 以外なら管理 DB を用意する
function defineMode(world, text, impls) {
  world.flags = {};
  h.setFlags(world, text);
  for (const [slot, impl] of Object.entries(impls)) {
    useImpl(world, slot, impl);
  }
  h.supplementFlags(world);
  if (world.flags.RAPID_CROSSCHECK_MODE !== 'off') {
    h.startManagementDb(world);
  }
}

function backgroundSlots(world) {
  return ['blue', 'green'].filter((slot) => world.flags[`${slot.toUpperCase()}_MODE`] === 'background');
}

// ジョブを 1 回実行する(同じ World で複数回実行できる)。background の標準の slot runner の終わりまで待ち、
// ジョブスケジューラが受け取った応答と、その回の run_id を返す
function runJob(world, args = ['JOB001']) {
  const before = new Set(world.runIds || []);
  const runner = h.deployStandardRunner(world);
  for (const slot of backgroundSlots(world)) {
    fs.rmSync(`${runner}.${slot}.status`, { force: true });
  }
  h.runFacade(world, args);
  const fresh = world.runIds.filter((id) => !before.has(id));
  assert.equal(fresh.length, 1, `exactly one new run directory expected: ${fresh}\n${h.dump(world)}`);
  [world.runId] = fresh;
  for (const slot of backgroundSlots(world)) {
    h.waitForFile(`${runner}.${slot}.status`);
  }
  return { args, runId: world.runId, status: world.result.status, stdout: world.resultRaw.stdout, stderr: world.resultRaw.stderr };
}

function roleFile(world, run, slot, name) {
  return path.join(world.artifactRoot, 'facade', run.runId, slot, name);
}

// 応答が、その回の slot の 3 ファイル(stdout.log / stderr.log / exitcode.txt)と同じで、実装が出した内容とも同じ
function assertResponseIsSlotResult(world, run, slot) {
  for (const name of RESULT_FILES) {
    assert.ok(fs.existsSync(roleFile(world, run, slot, name)), `${slot}/${name} should exist\n${h.dump(world)}`);
  }
  assert.deepEqual(run.stdout, fs.readFileSync(roleFile(world, run, slot, 'stdout.log')), `stdout differs from ${slot}/stdout.log\n${h.dump(world)}`);
  assert.deepEqual(run.stderr, fs.readFileSync(roleFile(world, run, slot, 'stderr.log')), `stderr differs from ${slot}/stderr.log\n${h.dump(world)}`);
  assert.equal(String(run.status), fs.readFileSync(roleFile(world, run, slot, 'exitcode.txt'), 'utf8').trim(), `exit code\n${h.dump(world)}`);
  const impl = world.rfrImpl[slot];
  assert.deepEqual(run.stdout, impl.stdout);
  assert.deepEqual(run.stderr, impl.stderr);
  assert.equal(run.status, impl.code);
}

function assertSameResponse(a, b) {
  assert.deepEqual(b.stdout, a.stdout, 'stdout should not change');
  assert.deepEqual(b.stderr, a.stderr, 'stderr should not change');
  assert.equal(b.status, a.status, 'exit code should not change');
}

function psqlLogSize(world) {
  return fs.existsSync(world.psqlLog) ? fs.statSync(world.psqlLog).size : 0;
}

// ---- SPEC-001-03-1 ----

Given(literal('並行稼働モードの設定'), function () {
  defineMode(this, PARALLEL, { blue: BLUE_RESULT, green: GREEN_RESULT });
});

When(literal('ジョブを実行する'), function () {
  this.rfrRun = runJob(this);
});

Then(literal('blue の結果がジョブスケジューラへ返る'), function () {
  // 応答は foreground の blue の 3 ファイル。green(内容も終了コードも違う)の結果は現れない
  assertResponseIsSlotResult(this, this.rfrRun, 'blue');
  assert.notDeepEqual(this.rfrRun.stdout, fs.readFileSync(roleFile(this, this.rfrRun, 'green', 'stdout.log')));
});

// ---- SPEC-001-03-2 ----

Given(literal('新実装の単独本番モードの設定'), function () {
  defineMode(this, GREEN_ONLY, { green: { ...GREEN_RESULT, code: 2 } });
  // 「速報クロスチェックは動作しない」を見るため、配置ディレクトリに、起動を記録する速報の runner / worker を置く(feature flag には書かない)
  this.rfrRapidLog = path.join(this.root, 'rapid-crosscheck.invoked');
  for (const name of ['rapid-crosscheck-runner.sh', 'rapid-crosscheck-worker.sh']) {
    h.writeExecutable(this.sandbox(`${h.SPEC_HOME}/${name}`), `#!/usr/bin/env bash\nprintf "%s\\n" "$0 $*" >>'${this.rfrRapidLog}'\nexit 0\n`);
  }
});

Then(literal('green の結果がジョブスケジューラへ返り、速報クロスチェックは動作しない'), function () {
  assertResponseIsSlotResult(this, this.rfrRun, 'green');
  assert.ok(!fs.existsSync(path.join(this.artifactRoot, 'facade', this.rfrRun.runId, 'blue')), 'blue/ must not be created');
  // 速報クロスチェックは動作しない: 管理 DB に触れず(RDB クライアント CLI が呼ばれていない)、速報の runner / worker も起動されていない
  assert.equal(this.db, undefined);
  assert.ok(!h.psqlCalled(this), 'RDB client must not be called');
  assert.ok(!fs.existsSync(this.rfrRapidLog), 'rapid crosscheck runner / worker must not be started');
});

// ---- SPEC-001-03-3 ----

Given(literal('ジョブスケジューラのジョブ定義を変更しない'), function () {
  // ジョブ定義 = ジョブスケジューラが実行するコマンドの引数。2 つのモードで同じものを使う
  this.jobDefinition = ['JOB001'];
});

When(literal('feature flag だけを変更する'), function () {
  defineMode(this, PARALLEL, { blue: BLUE_RESULT, green: GREEN_RESULT });
  this.rfrParallel = runJob(this, this.jobDefinition);
  // 変えるのは feature-flag.env の mode の行だけ(runner・実装版・ジョブマップ・実装は同じ)
  const before = { ...this.flags };
  h.setFlags(this, GREEN_ONLY);
  this.rfrChangedKeys = Object.keys(this.flags).filter((key) => this.flags[key] !== before[key]);
  this.rfrPsqlLogSize = psqlLogSize(this);
  this.rfrSingle = runJob(this, this.jobDefinition);
});

Then(literal('並行稼働と単独本番を切り替えられる'), function () {
  assert.deepEqual(this.rfrParallel.args, this.rfrSingle.args, 'the job definition must be the same');
  assert.deepEqual(this.rfrChangedKeys.sort(), ['BLUE_MODE', 'GREEN_MODE', 'RAPID_CROSSCHECK_MODE']);
  // 並行稼働: 両 slot が動き、blue の結果が返る
  assertResponseIsSlotResult(this, this.rfrParallel, 'blue');
  assert.ok(fs.existsSync(roleFile(this, this.rfrParallel, 'green', 'exitcode.txt')), 'green should have run in the parallel mode');
  assert.deepEqual(h.dbRows(this, 'SELECT run_id, status FROM parallel_runs'), [`${this.rfrParallel.runId}|COMPLETED`]);
  // 単独本番: green だけが動き、green の結果が返る。管理 DB には触れない
  assertResponseIsSlotResult(this, this.rfrSingle, 'green');
  assert.ok(!fs.existsSync(path.join(this.artifactRoot, 'facade', this.rfrSingle.runId, 'blue')), 'blue/ must not be created in the single mode');
  assert.equal(psqlLogSize(this), this.rfrPsqlLogSize, 'RDB client must not be called in the single mode');
});

// ---- SPEC-002-02-1 ----

Given(literal('foreground slot が終了し 3 ファイルが揃った'), function () {
  // 行末に改行の無い標準出力と、0 でない終了コード(そのまま返ることを見る)
  defineMode(this, BLUE_ONLY, { blue: { stdout: 'line1\nline2', stderr: 'warn: skipped 2 rows\n', code: 7 } });
});

When(literal('facade が応答する'), function () {
  this.rfrRun = runJob(this);
});

Then(literal('stdout.log が標準出力、stderr.log が標準エラー、exitcode.txt の値が終了コードとしてジョブスケジューラへ返る'), function () {
  assertResponseIsSlotResult(this, this.rfrRun, 'blue');
});

// ---- SPEC-002-02-2 ----
// 暫定注入・契約確定後に削除(根拠: docs/impl/latest/f0147a84/issues/20261219_154000_cross-uc-scenarios.md の 6. の案 A)。
// 速報クロスチェックの機能がまだ無いため、テストが管理 DB の速報実行の行を失敗の状態にする: 既にある行を書き換え、これから facade が
// 作る行も作られた時点で失敗の状態にする(テスト用のトリガ)。facade が応答するより前に、その回の行が失敗の状態になっている
function injectRapidFailure(world) {
  h.dbRows(
    world,
    'CREATE FUNCTION test_fail_rapid_run() RETURNS trigger LANGUAGE plpgsql AS' +
      " $$ BEGIN NEW.green_status := 'FAILED'; NEW.green_completed_at := now()::timestamp; NEW.completion_status := 'ANY_FAILED'; RETURN NEW; END $$;" +
      ' CREATE TRIGGER test_fail_rapid_run BEFORE INSERT ON rapid_runs FOR EACH ROW EXECUTE FUNCTION test_fail_rapid_run();' +
      " UPDATE rapid_runs SET green_status = 'FAILED', green_completed_at = now()::timestamp, completion_status = 'ANY_FAILED';",
  );
}

Given(literal('速報クロスチェックが失敗した'), function () {
  // green が終了コード 1(比較が成立しない)。1 回目の応答を控えてから、速報実行の行を失敗の状態にする
  defineMode(this, PARALLEL, { blue: { ...BLUE_RESULT, code: 0 }, green: { ...GREEN_RESULT, code: 1 } });
  this.rfrBaseline = runJob(this);
  assert.equal(fs.readFileSync(roleFile(this, this.rfrBaseline, 'green', 'exitcode.txt'), 'utf8').trim(), '1');
  injectRapidFailure(this);
});

When(literal('foreground の結果を確認する'), function () {
  this.rfrRun = runJob(this);
});

Then(literal('ジョブスケジューラへの応答は変わらない'), function () {
  // 注入が効いている: どちらの回の速報実行の行も失敗の状態
  assert.deepEqual(
    h.dbRows(this, 'SELECT run_id, completion_status FROM rapid_runs ORDER BY run_id'),
    [this.rfrBaseline.runId, this.rfrRun.runId].sort().map((id) => `${id}|ANY_FAILED`),
  );
  // 応答は foreground の 3 ファイルのままで、失敗の状態にする前の回と同じ
  assertResponseIsSlotResult(this, this.rfrBaseline, 'blue');
  assertResponseIsSlotResult(this, this.rfrRun, 'blue');
  assertSameResponse(this.rfrBaseline, this.rfrRun);
});

// ---- SPEC-002-02-3 ----

Given(literal('facade が応答した'), function () {
  defineMode(this, BLUE_ONLY, { blue: BLUE_RESULT });
  this.rfrRun = runJob(this);
});

When(literal('ジョブスケジューラ応答の内容を確認する'), function () {
  // ジョブスケジューラが受け取るのは、プロセスの標準出力・標準エラー・終了コードの 3 つだけ
  this.rfrResponse = { stdout: this.rfrRun.stdout, stderr: this.rfrRun.stderr, status: this.rfrRun.status };
});

Then(literal('標準出力・標準エラー・終了コードだけで応答時刻を持たず、実行日時の履歴はジョブスケジューラが保持する'), function () {
  assert.deepEqual(Object.keys(this.rfrResponse).sort(), ['status', 'stderr', 'stdout']);
  // 標準出力・標準エラーは stdout.log / stderr.log とバイト単位で同じ(時刻などの付け足しが無い)。実装が出した内容そのもの
  assertResponseIsSlotResult(this, this.rfrRun, 'blue');
  // relay-gate が持つ時刻(開始日時の記録・run_id の日時)は応答に現れない
  const startedAt = fs.readFileSync(roleFile(this, this.rfrRun, 'blue', 'started-at.txt'), 'utf8').trim();
  for (const channel of ['stdout', 'stderr']) {
    const text = this.rfrResponse[channel].toString('latin1');
    for (const stamp of [startedAt, this.rfrRun.runId, this.rfrRun.runId.split('-')[0]]) {
      assert.ok(stamp.length > 0 && !text.includes(stamp), `${channel} must not carry a timestamp (${stamp})`);
    }
  }
  // 後半「実行日時の履歴はジョブスケジューラが保持する」は外部の責務で、ここでは判定しない(冒頭コメントの読み替え)
});

// ---- SPEC-005-05-1 ----
// 暫定注入・契約確定後に削除(根拠: docs/impl/latest/f0147a84/issues/20261219_154000_cross-uc-scenarios.md の 6. の案 A)。
// 速報比較の機能がまだ無いため、テストが「比較 NG で FAILED になった速報比較依頼」を管理 DB に作る。これから facade が作る run にも、
// 速報実行の行が作られた時点で、依頼作成済みの状態と FAILED の依頼(比較ツールの終了コード 1)を付ける(テスト用のトリガ)。
// 速報比較依頼の表は、契約の生成物(packages/contracts/management-db/schema.json)の列定義からテストが作る(一時 PostgreSQL の補助が作らない表のため)
function requestsTableDdl() {
  const table = JSON.parse(fs.readFileSync(SCHEMA_JSON, 'utf8')).tables.find((t) => t.name === 'rapid_crosscheck_requests');
  assert.ok(table, 'rapid_crosscheck_requests should be defined in the contract');
  const types = { string: 'text', text: 'text', integer: 'integer', datetime: 'timestamp' };
  const columns = table.columns.map((column) => {
    assert.ok(types[column.type], `unknown column type ${column.type}`);
    const check = Array.isArray(column.enum) ? ` CHECK (${column.name} IN (${column.enum.map((v) => `'${v}'`).join(', ')}))` : '';
    return `${column.name} ${types[column.type]}${column.nullable ? '' : ' NOT NULL'}${check}`;
  });
  return `CREATE TABLE rapid_crosscheck_requests (${columns.join(', ')}, PRIMARY KEY (${table.primary_key.join(', ')}));`;
}

function injectRapidComparisonFailure(world) {
  const insertRequest =
    'INSERT INTO rapid_crosscheck_requests (run_id, job_id, parameters, blue_exit_code, green_exit_code, status, requested_at, started_at, completed_at, exit_code, stdout, stderr)' +
    " SELECT p.run_id, p.job_id, p.parameters, 0, 0, 'FAILED', now()::timestamp, now()::timestamp, now()::timestamp, 1, 'compare: 3 rows differ', '' FROM parallel_runs p";
  const requestCreated = "blue_status = 'SUCCEEDED', green_status = 'SUCCEEDED', completion_status = 'REQUEST_CREATED'";
  h.dbRows(
    world,
    requestsTableDdl() +
      ' CREATE FUNCTION test_fail_rapid_comparison() RETURNS trigger LANGUAGE plpgsql AS' +
      ` $$ BEGIN UPDATE rapid_runs SET ${requestCreated} WHERE run_id = NEW.run_id; ${insertRequest} WHERE p.run_id = NEW.run_id; RETURN NEW; END $$;` +
      ' CREATE TRIGGER test_fail_rapid_comparison AFTER INSERT ON rapid_runs FOR EACH ROW EXECUTE FUNCTION test_fail_rapid_comparison();' +
      ` UPDATE rapid_runs SET ${requestCreated}; ${insertRequest};`,
  );
}

Given(literal('速報比較が比較 NG または FAILED'), function () {
  // 1 回目は green が終了コード 1(比較が成立しない)。応答を控える
  defineMode(this, PARALLEL, { blue: { ...BLUE_RESULT, code: 0 }, green: { ...GREEN_RESULT, code: 1 } });
  this.rfrBaseline = runJob(this);
  // 2 回目は両 slot が成功し、速報比較が比較 NG(依頼は FAILED)になった状態をテストが作る
  useImpl(this, 'green', { ...GREEN_RESULT, code: 0 });
  injectRapidComparisonFailure(this);
});

When(literal('foreground ジョブの結果を確認する'), function () {
  this.rfrRun = runJob(this);
});

Then(literal('ジョブスケジューラへの応答は速報の結果に影響されない'), function () {
  // 注入が効いている: その回の速報比較依頼は FAILED(比較ツールの終了コード 1)で、並行稼働実行は COMPLETED
  assert.deepEqual(h.dbRows(this, `SELECT status, exit_code FROM rapid_crosscheck_requests WHERE run_id = '${this.rfrRun.runId}'`), ['FAILED|1']);
  assert.deepEqual(h.dbRows(this, `SELECT status FROM parallel_runs WHERE run_id = '${this.rfrRun.runId}'`), ['COMPLETED']);
  // 応答は foreground の 3 ファイルのままで、green が失敗した回とも同じ
  assertResponseIsSlotResult(this, this.rfrBaseline, 'blue');
  assertResponseIsSlotResult(this, this.rfrRun, 'blue');
  assertSameResponse(this.rfrBaseline, this.rfrRun);
});

// ---- SPEC-012-01-1 ----
// 「任意のスクリプト」は、いま配置ディレクトリにある入口のスクリプト(冒頭コメントの読み替え)。
// 端末も GUI も無い形(標準入力は閉じ、標準出力・標準エラーはパイプ、TERM / DISPLAY は渡さない)で起動する

function launchHeadless(world, file, args) {
  const env = {
    ...process.env,
    RELAY_GATE_CONFIG_DIR: world.configDir,
    RELAY_GATE_ARTIFACT_ROOT: world.artifactRoot,
    RELAY_GATE_LOG_DIR: world.logDir,
    PATH: h.runnerPath(world),
  };
  for (const key of ['TERM', 'DISPLAY', 'WAYLAND_DISPLAY', 'RELAY_GATE_HOME']) {
    delete env[key];
  }
  const proc = spawnSync(file, args, { cwd: world.root, env, stdio: ['ignore', 'pipe', 'pipe'], timeout: 120000 });
  return { name: `${path.basename(file)} ${args.join(' ')}`.trim(), error: proc.error, signal: proc.signal, status: proc.status, stdout: proc.stdout, stderr: proc.stderr };
}

Given(literal('任意のスクリプトを起動'), function () {
  defineMode(this, BLUE_ONLY, { blue: { ...BLUE_RESULT, code: 0 } });
  h.flushFlags(this);
  this.artifactRoot = path.join(this.root, 'artifacts');
  this.logDir = path.join(this.root, 'logs');
  const bin = path.join(h.FACADE_HOME, 'bin');
  this.rfrLaunches = {
    succeed: [
      launchHeadless(this, path.join(bin, 'facade.sh'), ['JOB001']),
      launchHeadless(this, path.join(bin, 'validate-config.sh'), ['--feature-flag', this.envPath]),
      launchHeadless(this, h.deployStandardRunner(this), ['--help']),
    ],
    fail: [launchHeadless(this, path.join(bin, 'facade.sh'), [])],
  };
});

When(literal('結果を確認する'), function () {
  // 確認に使うのは、プロセスの標準出力・標準エラー・終了コードだけ
  this.rfrJudged = [...this.rfrLaunches.succeed, ...this.rfrLaunches.fail].map((l) => ({
    name: l.name,
    exited: l.error === undefined && l.signal === null && Number.isInteger(l.status),
    status: l.status,
    stdout: l.stdout.toString('utf8'),
    stderr: l.stderr.toString('utf8'),
  }));
});

Then(literal('GUI を必要とせず標準出力・標準エラー・終了コードで判定できる'), function () {
  const [facade, validate, runnerHelp, facadeNoJob] = this.rfrJudged;
  for (const judged of this.rfrJudged) {
    // 端末や GUI を待たずに終わり、出力に端末の制御シーケンスが無い
    assert.ok(judged.exited, `${judged.name} should exit by itself: ${JSON.stringify(judged)}`);
    assert.ok(!/\u001b/.test(judged.stdout + judged.stderr), `${judged.name} must not write terminal control sequences`);
  }
  // 成功は終了コード 0 と標準出力で分かる
  assert.equal(facade.status, 0, JSON.stringify(facade));
  assert.equal(facade.stdout, BLUE_RESULT.stdout);
  assert.equal(facade.stderr, BLUE_RESULT.stderr);
  assert.equal(validate.status, 0, JSON.stringify(validate));
  assert.equal(runnerHelp.status, 0, JSON.stringify(runnerHelp));
  assert.ok(runnerHelp.stdout.includes('runner-if-version=1'), runnerHelp.stdout);
  // 失敗は 0 でない終了コードと標準エラーの error 行で分かる
  assert.equal(facadeNoJob.status, 2, JSON.stringify(facadeNoJob));
  assert.ok(facadeNoJob.stderr.split('\n').includes('error: JOB_ID required'), facadeNoJob.stderr);
});

// ---- SPEC-012-02-1 ----

Given(literal('ジョブが実行された'), function () {
  defineMode(this, BLUE_ONLY, { blue: BLUE_RESULT });
  const run = runJob(this);
  // ジョブスケジューラの実行履歴が持つ情報: 実行したジョブ(ジョブ ID)と終了コード
  this.rfrSchedulerHistory = { jobId: 'JOB001', exitCode: run.status };
});

When(literal('履歴を調べる'), function () {
  const { jobId, exitCode } = this.rfrSchedulerHistory;
  // ジョブ ID から成果物ディレクトリ(run_id にジョブ ID を含む)を探し、終了コードが合う実行を選ぶ
  const runRoot = path.join(this.artifactRoot, 'facade');
  const candidates = fs
    .readdirSync(runRoot)
    .filter((id) => new RegExp(`^[0-9]{8}T[0-9]{6}-${jobId}-[0-9a-f]{8}$`).test(id))
    .filter((id) => fs.readFileSync(path.join(runRoot, id, 'blue', 'exitcode.txt'), 'utf8').trim() === String(exitCode));
  this.rfrTraced = { candidates };
  if (candidates.length === 1) {
    const [runId] = candidates;
    const facadeLog = h.executionLog(this).split('\n').filter((line) => line.startsWith(`facade.sh ${runId} `));
    this.rfrTraced = { candidates, runId, facadeLog, runnerLog: h.standardRunnerLogEntries(this, runId) };
  }
});

Then(literal('ジョブスケジューラの実行履歴と relay-gate の成果物・実行ログで追跡できる'), function () {
  const { candidates, runId, facadeLog, runnerLog } = this.rfrTraced;
  assert.equal(candidates.length, 1, `exactly one run should match the scheduler history: ${candidates}`);
  const { exitCode } = this.rfrSchedulerHistory;
  // 成果物: 同じ run_id のディレクトリに、実行の内容(execution-spec.json)と foreground の結果がある
  const runDir = path.join(this.artifactRoot, 'facade', runId);
  assert.equal(JSON.parse(fs.readFileSync(path.join(runDir, 'execution-spec.json'), 'utf8')).run_id, runId);
  for (const name of ['started-at.txt', ...RESULT_FILES]) {
    assert.ok(fs.existsSync(path.join(runDir, 'blue', name)), `blue/${name} should exist`);
  }
  // 実行ログ: 同じ run_id の行で、起動から中継までをたどれる(終了コードはジョブスケジューラの履歴と同じ)
  const facadeText = facadeLog.join('\n');
  assert.ok(facadeLog.some((line) => line.includes(' slot started slot=blue mode=foreground ')), facadeText);
  assert.ok(facadeLog.some((line) => line.includes(` relay started run_id=${runId} role=blue exit_code=${exitCode} `)), facadeText);
  assert.ok(facadeLog.some((line) => line.includes(` relay finished run_id=${runId} `)), facadeText);
  assert.ok(runnerLog.length > 0, 'the slot runner log should have lines for the same run_id');
});
