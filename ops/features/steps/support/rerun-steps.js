// リランの 3 つの UC(「リラン対象を検証する」「元の execution-spec.json から復元して新しい run_id で起動する」「速報比較依頼だけを新規作成する」)の
// step の本体。tier BDD と UC BDD が共有する。
// 文から「事実」を 1 つずつ取り出して適用する(読み残しがあれば失敗。support/fact-steps.js)。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const facts = require('./fact-steps');
const a = require('./abort-scene');
const r = require('./rerun-scene');
const { STARTED } = require('./abort-steps');
const c = require('../../../../rapid-crosscheck/features/steps/support/crosscheck-scene');

const ID = '\\d{8}T\\d{6}-[A-Za-z0-9]+-[0-9a-f]{8}';
const NEW_ID = '\\{?新 ?run_id\\}?';
const T_JOB_MAP = 'job_id,work_dir,script,fixed_params,hang_detect_limit_minutes,map_version';

// ---- Given ----

const done = (exitCode) => ({ ...STARTED, 'exitcode.txt': `${exitCode}\n` });
const flag = (scene, key, value) => { scene.flags[key] = value; };

// 仕様の設定ファイルの行だけで feature-flag.env を作る
function onlyFlags(scene, text) {
  const lines = [...text.matchAll(/([A-Z_]+)=([^\s、(]*)/g)].map((m) => `${m[1]}=${m[2]}`);
  scene.mode = lines.find((line) => line.startsWith('RAPID_CROSSCHECK_MODE=')).split('=')[1];
  scene.flagLines = lines;
}

// 依頼だけの run(成果物ディレクトリを持たない)
function requestOnly(scene, runId, request) {
  Object.assign(scene, { runId, noRunDir: true });
  scene.request = request;
}

// R1 の依頼を作り直して R2 を得る
async function recreate(scene) {
  scene.now = '2026-08-30T13:00:00Z';
  scene.request = { status: 'ABORTED' };
  scene.params = ['2026-08-30'];
  await r.rerun(scene, a.RUN_ID, 'rapid-crosscheck');
  assert.equal(scene.abort.status, 0, a.dump(scene));
  scene.names.R2 = r.newRunId(scene);
}

// 比較ツールは、受け取った引数を控えて終わる
function worker(scene) {
  if (!scene.worker) {
    scene.worker = c.create(scene.root, { configDir: scene.configDir, db: scene.db, connRef: scene.connRef });
    scene.worker.seeded = true;
    scene.worker.env.RAPID_DB_CONN_REF = scene.connRef;
    scene.worker.env.RAPID_COMPARE_COMMAND = '/opt/compare/compare.sh {run_id} {job_id} {params} {blue_exit_code} {green_exit_code}';
  }
  return scene.worker;
}

async function runWorker(scene) {
  scene.workerResult = await c.exec(worker(scene), 'rapid-crosscheck-worker.sh', ['--once', '--worker-id', 'worker-01']);
  scene.abort = { ...scene.abort, status: scene.worker.results.at(-1).status };
}

const GIVEN = [
  [/\/etc\/relay-gate\/(?=feature-flag|rapid-crosscheck|missing)|\/var\/relay-gate\/(?=facade)/],
  // 注記
  [/\(feature flag の検証も通る設定の例。[^)]*\)|\(事前検証まで進めば[^)]*\)|\(「\(行なし\)」は何も加えない\)|\(abort-blue\.sh が書いた中止日時 1 行\)|\(中止後に実装が終了した\)/],
  [/事前検証を通過(?:した|する)|、リランの事前検証を通過する|管理 DB が起動している/],
  // 上の Scenario の続き
  [/\{R2\}\(上記シナリオで再作成された新 run_id。`[^`]+` に一致\)は R1 から `--role rapid-crosscheck` で再作成された run であり、facade\/\{R2\}\/execution-spec\.json は存在しない/, async (scene) => {
    await recreate(scene);
    assert.ok(!fs.existsSync(r.runDir(scene, scene.names.R2)));
  }],
  [/R2 の rapid_crosscheck_requests が status=FAILED job_id=JOB001 parameters=\["2026-08-30"\] blue_exit_code=0 green_exit_code=0、parallel_runs\.parent_run_id=\S+/, (scene) =>
    a.query(scene, `UPDATE rapid_crosscheck_requests SET status = 'FAILED' WHERE run_id = '${scene.names.R2}'`)],
  [/上記で run_id=\{新 run_id\}\(R2\)の依頼が REQUESTED で作成された/, recreate],
  [/上記で作成された run_id=\{新 run_id\}\(R2\)の依頼を worker-01 が claim して比較を実行した/, recreate],
  [/source_run_id=(\S+) role=green のリランを 1 回実行し新 run_id R2 を得た\(R2 は完了済み\)/, async (scene, m) => {
    a.slot(scene, 'green', { files: done(1) });
    await r.rerun(scene, m[1], 'green');
    scene.names.R2 = r.newRunId(scene);
    r.finish(scene, scene.names.R2, 'green');
  }],
  // 設定
  [/RELAY_GATE_CONFIG_DIR は末尾に `\/` の無い絶対パスで/],
  [/feature-flag\.env の行は次の 6 行だけである: (.*)$/, (scene, m) => onlyFlags(scene, m[1])],
  [/feature-flag\.env は、?(RAPID_CROSSCHECK_MODE=\S+ と BLUE_RUNNER=\S+) の 2 行に、(\S+|\(行なし\)) を加えた内容である/, (scene, m) =>
    onlyFlags(scene, `${m[1]} ${m[2] === '(行なし)' ? '' : m[2]}`)],
  [/feature-flag\.env は (RAPID_CROSSCHECK_MODE=.*?)(?:\(実体は無い\))? ?の [123] 行(?:だけ)?(?:である)?/, (scene, m) => {
    if (m[1].includes('<スタブ runner>')) {
      scene.stubRunner = true;
    }
    onlyFlags(scene, m[1].replace('<スタブ runner>', r.RUNNER.green));
  }],
  [/feature-flag\.env が存在せず/, (scene) => { scene.flagsMissing = true; }],
  [/feature-flag\.env は (RAPID_CROSSCHECK_MODE=maybe) を持ち、GREEN_RUNNER と RAPID_CROSSCHECK_RUNNER のキーが無い/, (scene, m) => onlyFlags(scene, m[1])],
  [/feature-flag\.env の GREEN_IMPL が変わっていても/],
  [/RAPID_CROSSCHECK_WORKER \/ BLUE_MODE \/ GREEN_MODE \/ BLUE_IMPL \/ GREEN_IMPL のキーは無い/],
  [/BLUE_RUNNER と RAPID_CROSSCHECK_WORKER のキーは無い/, (scene) => { delete scene.flags.BLUE_RUNNER; }],
  [/rapid-crosscheck\.env は存在しない/, (scene) => { scene.rapidEnv = null; }],
  [/rapid-crosscheck\.env は (RAPID_DB_CONN_REF=mgmt-db) を持ち/, (scene, m) => { scene.rapidEnv = [m[1]]; }],
  [/rapid-crosscheck\.env に RAPID_DB_CONN_REF の行は無い/, (scene) => { scene.rapidEnv = ['RAPID_COMPARE_COMMAND=/opt/compare/compare.sh']; }],
  [/background-rerun\.sh と同じディレクトリの relay-gate\.env が LAUNCH_WITH=podman、RELAY_GATE_IMAGE=(\S+?)、JOB_IMAGE=(\S+) で/, (scene, m) => {
    scene.useContainers(scene, { relayGateImage: m[1], jobImage: m[2] });
  }],
  [/GREEN_RUNNER が指すファイルに実行権限が無い/, (scene) => fs.chmodSync(r.sandbox(scene, r.RUNNER.green), 0o644)],
  [/GREEN_RUNNER=(\S+missing-runner\.sh)(?: が指すファイルは存在せず)?/, (scene, m) => { flag(scene, 'GREEN_RUNNER', m[1]); scene.runner = m[1]; }],
  [/missing-runner\.sh は存在しない/],
  [/\/opt\/relay-gate\/runners はディレクトリである/],
  [/(GREEN_RUNNER|RAPID_CROSSCHECK_RUNNER|RAPID_CROSSCHECK_WORKER)=([^\s、]+)/, (scene, m) => flag(scene, m[1], m[2])],
  [/RAPID_CROSSCHECK_MODE=(background|off)/, (scene, m) => { scene.mode = m[1]; }],
  [/RELAY_GATE_NOW=(\S+Z) であ[るり]/, (scene, m) => { [, scene.now] = m; }],
  [/RELAY_GATE_ARTIFACT_ROOT が書き込み不可である/, (scene) => { scene.lockedRoot = true; }],
  [/RELAY_GATE_CONFIG_DIR=\/etc\/relay-gate(?:、RELAY_GATE_ARTIFACT_ROOT=\/var\/relay-gate)? で/],
  // 起動されたら記録を残す runner
  [/RELAY_GATE_CONFIG_DIR のディレクトリに、起動引数と環境変数を記録する実行可能なスタブ green-runner\.sh と、実行可能な rapid-crosscheck-runner\.sh \/ rapid-crosscheck-worker\.sh がある/, (scene) =>
    ['green-runner.sh', 'rapid-crosscheck-runner.sh', 'rapid-crosscheck-worker.sh'].forEach((name) => r.writeRunner(scene, path.join(scene.configDir, name), ['exit 0']))],
  [/作業ディレクトリにするディレクトリ work\(RELAY_GATE_CONFIG_DIR とは別\)に、起動されたら記録を残す別の実行可能な green-runner\.sh がある/, (scene) =>
    r.writeRunner(scene, path.join(scene.root, 'work', 'green-runner.sh'), ['exit 0'])],
  [/スタブ runner は実行可能で、.*終了コード 2 で終了する/, (scene) => r.writeRunner(scene, r.sandbox(scene, r.RUNNER.green), [
    'd="$RELAY_GATE_ARTIFACT_ROOT/facade/$2/green"', 'echo 2026-08-30T12:45:00Z >"$d/started-at.txt"', ': >"$d/stdout.log"', 'echo "stub failed" >"$d/stderr.log"', 'echo 2 >"$d/exitcode.txt"', 'exit 2'])],
  // 元の run の実行設定
  [/元 spec の job_id=JOB001 params=(\S+) slots\.green\.host=(\S+) user=(\S+) work_dir=(\S+) fixed_params=(\S+) hang_detect_limit_minutes=60 map_version=v1 impl_version=v1\.2\.0 である/, (scene, m) => {
    scene.params = JSON.parse(m[1]);
    a.slot(scene, 'green', { files: done(1), spec: { host: m[2], user: m[3], work_dir: m[4], script: '/opt/app/impl.sh', fixed_params: JSON.parse(m[5]) } });
  }],
  [/R1 の execution-spec\.json の green の script が (\S+?)、map_version が v1 である/, (scene, m) => {
    r.writeImpl(scene, m[1]);
    scene.impl = m[1];
    a.slot(scene, 'green', { files: done(1), spec: { host: 'app-host-01', user: 'batch', script: m[1], work_dir: '/opt/app' } });
  }],
  [/R1 の実行後に green slot ジョブマップの JOB001 行の script を (\S+?)、map_version を v2 に変更した/, (scene, m) => {
    r.writeImpl(scene, m[1]);
    fs.mkdirSync(scene.configDir, { recursive: true });
    fs.writeFileSync(path.join(scene.configDir, 'green-job-map.csv'), `${T_JOB_MAP}\nJOB001,/opt/app,${m[1]},[],60,v2\n`);
  }],
  [/execution-spec\.json が存在するが JSON として不正である/, (scene) => { scene.specText = '{"run_id": '; a.slot(scene, 'green', { files: STARTED }); }],
  [/に slots\.(blue|green) 節が無い/, (scene) => { scene.withRun = true; }],
  // 元の run の状態
  [/run_id=\S+\(R1\)の green が background で ABORTED\(green\/aborted\.txt あり\)/, (scene) => a.slot(scene, 'green', { files: { ...STARTED, 'aborted.txt': '2026-08-30T12:40:00Z\n' } })],
  [/run_id=\S+ の green は background で FAILED\(exitcode\.txt あり\)/, (scene) => a.slot(scene, 'green', { files: done(1) })],
  [/R1 の green は exitcode\.txt が 1 で終わっている/, (scene) => a.slot(scene, 'green', { files: done(1) })],
  [new RegExp(`facade/${ID}/(blue|green)/started-at\\.txt が存在しない`)],
  [new RegExp(`facade/(?:${ID}|R1)/(blue|green)/started-at\\.txt が存在し exitcode\\.txt(?: の中身)? ?が (\\d)`), (scene, m) => a.slot(scene, m[1], { files: done(m[2]) })],
  [/(blue|green)(?: の |\.)mode が (background|foreground)/, (scene, m) => a.slot(scene, m[1], { mode: m[2] })],
  [new RegExp(`(?:facade/(?:${ID}|R1)/)?(blue|green)/ に (started-at\\.txt.*?|exitcode\\.txt\\(.*?|aborted\\.txt.*?)(?:がある|(?:だけ)?があり)`), (scene, m) => {
    a.slot(scene, m[1], { files: { ...STARTED,
      ...(m[2].includes('aborted.txt') ? { 'aborted.txt': '2026-08-30T12:40:00Z\n' } : {}),
      ...(m[2].includes('outcome.txt') ? { 'outcome.txt': 'result-unknown\n' } : {}),
      ...(m[2].includes('exitcode.txt') ? { 'exitcode.txt': `${m[2].match(/中身 (\d)/)[1]}\n` } : {}) } });
  }],
  [/、?(?:exitcode\.txt も aborted\.txt も無い|exitcode\.txt は無い|aborted\.txt は無い)/],
  [new RegExp(`facade/(${ID})(?:/execution-spec\\.json| ディレクトリ|/ ディレクトリ)(?: ?[がは])?存在(?:しない|せず)`), (scene) => { scene.noRunDir = true; }],
  // 依頼
  [new RegExp(`rapid_crosscheck_requests に run_id=(${ID}) の行が無い`), (scene) => { scene.noRequest = true; }],
  [new RegExp(`run_id=(${ID}) は \`background-rerun\\.sh --role rapid-crosscheck\` で作られた run で`), (scene, m) => { requestOnly(scene, m[1], null); }],
  [new RegExp(`rapid_crosscheck_requests に run_id=(${ID}) status=([A-Z]+) があ[るり]`), (scene, m) => (m[1] === a.RUN_ID ? Object.assign(scene, { request: { status: m[2] } }) : requestOnly(scene, m[1], { status: m[2] }))],
  [/parallel_runs の同 run_id の parent_run_id が (\S+) である/, (scene, m) => { [, scene.parent] = m; }],
  [/run_id=\S+?\(R1\)の rapid_crosscheck_requests が status=(\S+) job_id=JOB001 parameters=(\S+) blue_exit_code=0 green_exit_code=0、parallel_runs\.job_id=JOB001 である/, (scene, m) => {
    scene.request = { status: m[1] };
    scene.params = JSON.parse(m[2]);
  }],
  [/source_run_id=\S+?\(依頼 ABORTED、job_id=JOB001、parameters=(\S+?)、blue_exit_code=0、green_exit_code=0\)がある/, (scene, m) => {
    scene.request = { status: 'ABORTED' };
    scene.params = JSON.parse(m[1]);
  }],
  [/R1 の rapid_crosscheck_requests が status=FAILED exit_code=6 である/, (scene) => { scene.request = { status: 'FAILED', exitCode: 6 }; }],
  [/source_run_id=\S+ role=green(?:\(|がある| がある)/, (scene) => a.slot(scene, 'green', { files: done(1) })],
  [new RegExp(`facade/${ID}/execution-spec\\.json|execution-spec\\.json が存在する|R1 の execution-spec\\.json の|execution-spec\\.json の|facade/${ID}/|feature-flag\\.env [のは]`)],
  // 管理 DB の不具合
  [/rapid_crosscheck_requests への INSERT が失敗する|管理 DB が rapid_crosscheck_requests への INSERT を拒否する/, (scene) => { scene.refuse = 'rapid_crosscheck_requests'; }],
  [/管理 DB が接続を拒否する/, (scene) => { scene.dbStopped = true; }],
];

// ---- When ----

// 元の run や依頼が Given に無ければ、事前検証を通るものを置く
function complete(scene, role, source) {
  if (role === 'rapid-crosscheck') {
    scene.request = scene.request || (scene.noRequest || scene.mode === 'off' ? null : { status: 'ABORTED' });
    return;
  }
  if (Object.keys(scene.slots).length === 0 && !scene.withRun && !scene.noRunDir && source === a.RUN_ID) {
    a.slot(scene, role || 'green', { files: done(1) });
  }
}

async function when(scene, [text]) {
  if (text.includes('rapid-crosscheck-worker.sh') || text.startsWith('比較ツールが終了し')) {
    await runWorker(scene);
    return;
  }
  const command = text.match(/background-rerun\.sh --source-run-id (\S+?)(?: --role ([a-z-]+))?(?:`| を)/) || [null, a.RUN_ID, text.startsWith('上記') ? 'rapid-crosscheck' : 'green'];
  const source = command[1] === '{R2}' ? scene.names.R2 : command[1];
  const role = command[2];
  complete(scene, role, source);
  if (text.startsWith('work を作業ディレクトリにして')) {
    scene.commandDir = path.join(scene.root, 'work');
  }
  a.build(scene);
  if (scene.parent && !scene.parentSet) {
    scene.parentSet = true;
    a.query(scene, `INSERT INTO parallel_runs (run_id, job_id, parameters, execution_spec_uri, status, requested_at) VALUES ('${scene.parent}', 'JOB001', '[]', '', 'COMPLETED', '2026-08-30T11:30:00');
      UPDATE parallel_runs SET parent_run_id = '${scene.parent}' WHERE run_id = '${scene.runId}'`);
  }
  if (scene.refuse) {
    a.query(scene, `CREATE FUNCTION refuse() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'refused'; END $$;
      CREATE TRIGGER refuse BEFORE INSERT ON ${scene.refuse} FOR EACH ROW EXECUTE FUNCTION refuse()`);
  }
  const document = path.join(r.runDir(scene, source), 'execution-spec.json');
  if (role === 'rapid-crosscheck' && !scene.noRunDir && !scene.names.R2 && !fs.existsSync(document)) {
    // 開いたら止まって戻らない(実行設定を読まないことを確かめる)
    fs.mkdirSync(path.dirname(document), { recursive: true });
    assert.equal(spawnSync('mkfifo', [document]).status, 0);
    scene.fifo = document;
  }
  await r.rerun(scene, source, role);
  if (role === 'rapid-crosscheck' && scene.abort.status === 0 && scene.names.R2) {
    scene.names.R3 = r.newRunId(scene);
  }
}

const WHEN = [[/^.*(?:background-rerun\.sh|rapid-crosscheck-worker\.sh|比較ツールが終了し|リランを実行する|上記を実行する).*$/, when]];

// ---- Then ----

const OPERATOR = os.userInfo().username;
const line = (scene, text) => text.replaceAll('{新 run_id}', () => r.newRunId(scene)).replaceAll('{R2}', scene.names.R2).replaceAll('{run_id}', scene.runId);

function assertStderr(scene, text) {
  assert.ok(scene.abort.errors.some((entry) => entry.startsWith(line(scene, text))), `${text}\n${a.dump(scene)}`);
}

function assertLog(scene, text) {
  const parts = line(scene, text).split(' ... ');
  assert.ok(a.log(scene, 'background-rerun.sh').split('\n').some((entry) => parts.every((part) => entry.includes(part))), `${text}\n${a.dump(scene)}`);
}

const row = (scene, table, runId = r.newRunId(scene), where = '') => a.row(scene, table, `run_id = '${runId}'${where}`);

// `列=値 列=値` の並びを確かめる
function assertColumns(scene, actual, text) {
  assert.ok(actual, `the row does not exist\n${a.dump(scene)}`);
  for (const [, name, value] of text.matchAll(/([a-z_]+)(?: ?= ?| が )(\[[^\]]*\]|\{新 run_id\}|[^\s、(]+)/g)) {
    const found = actual[name] === null ? 'NULL' : String(actual[name]);
    const expected = name === 'pid' && value.startsWith('NULL') ? 'NULL' : line(scene, value);
    assert.equal(found, expected, `${name}\n${a.dump(scene)}`);
  }
}

const runnerCall = (scene, role) => r.onlyCall(scene, role, scene.flagLines || !scene.flags.GREEN_RUNNER.startsWith('./') ? r.RUNNER[role] : path.join(scene.configDir, 'green-runner.sh'));

function assertNoRunner(scene) {
  spawnSync('sleep', ['0.3']);
  assert.deepEqual([...r.calls(scene, r.RUNNER.blue), ...r.calls(scene, r.RUNNER.green)].map(({ args }) => args), []);
}

function assertSuccess(scene) {
  assert.equal(scene.abort.status, 0, a.dump(scene));
}

function assertFailureFiles(scene, role = 'green') {
  const runId = r.newRunId(scene);
  assert.equal(r.spec(scene, runId).run_id, runId);
  assert.match(r.file(scene, runId, role, 'started-at.txt'), /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\n$/);
  assert.equal(r.file(scene, runId, role, 'stdout.log'), '');
  // 成果物の中のパスは、仕様の例示のパスへ戻して比べる
  assert.equal(r.file(scene, runId, role, 'stderr.log').replace(`${path.join(scene.root, 'opt')}/`, '/opt/').replace(scene.configDir, '/etc/relay-gate'), scene.abort.stderr);
  assert.equal(r.file(scene, runId, role, 'exitcode.txt'), '6\n');
}

// 新しい run の実行設定が、書き換えてよいキーのほかは元と同じであること
function assertSameSpec(scene, source = scene.runId) {
  const { run_id: runId, parent_run_id: parent, restored_at: restored, ...rest } = r.spec(scene, r.newRunId(scene));
  const { run_id: sourceId, parent_run_id: ignored, restored_at: before, ...original } = r.spec(scene, source);
  assert.deepEqual(rest, original);
  assert.deepEqual([runId, parent, ignored, before], [r.newRunId(scene), sourceId, null, undefined]);
  assert.match(restored, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
}

function assertLastLines(scene, parent) {
  assertSuccess(scene);
  assert.match(r.newRunId(scene), /^\d{8}T\d{6}-JOB001-[0-9a-f]{8}$/);
  assert.notEqual(r.newRunId(scene), parent);
  assert.deepEqual(scene.abort.lines.slice(-2), [`run_id=${r.newRunId(scene)}`, `parent_run_id=${parent}`]);
}

const lineage = (scene, runId) => a.run(scene, 'run-lineage.sh', ['--run-id', runId]);

const THEN = [
  // 注記
  [/\(確報はジョブスケジューラの正規ジョブで再実行する\)|\(契約 [^)]*\)|\(feature flag の設定の誤りを表す 2 ではない\)|\(2 ではない\)|\(ベストエフォート更新\)|\(他 UC「[^」]*」\)|\(遷移 UC「[^」]*」。[^)]*\)|\(background-rerun\.sh は runner の書いた Runner Result を上書きしない\)|\(runner の実体が無いことを理由にした error 行は出ない\)/],
  // 次の段へ進む(実際に新しい run ができている)
  [/(?:、?(?:元状態 [A-Z]+ として)?事前検証を通過し)?(?:、? ?UC「[^」]+」へ進む|後続処理へ進む)(?:\(新 run の parent_run_id は (\S+) になる\))?/, (scene, m) => {
    assertSuccess(scene);
    assert.ok(scene.abort.stdout.includes(`parent_run_id=${m[1] || scene.runId}\n`), a.dump(scene));
  }],
  [/元状態 (ABORTED|FAILED) として事前検証を通過(?:する|し)/, (scene, m) => {
    assertSuccess(scene);
    assertLog(scene, `INFO precheck passed ... status=${m[1]}`);
  }],
  [/abort-green\.sh で止まったことを確かめて aborted\.txt が残ると、リランできる/, async (scene) => {
    // 1 回目は停止未確認で終わる。運用者が止まったことを確かめて、もう一度 yes と答える
    await a.run(scene, 'abort-green.sh', ['--run-id', scene.runId, '--yes']);
    await a.run(scene, 'abort-green.sh', ['--run-id', scene.runId, '--yes']);
    assert.ok(a.roleFile(scene, 'green', 'aborted.txt'), a.dump(scene));
    await r.rerun(scene, scene.runId, 'green');
    assertSuccess(scene);
  }],
  // 標準出力・標準エラー
  [/abort-green\.sh を案内する hint/, (scene) => assertStderr(scene, 'hint: abort the run with abort-green.sh --run-id')],
  [/stdout の最終 2 行が `run_id=\{新 run_id\}` と `parent_run_id=(\S+?)` であ(?:る|り)/, (scene, m) => assertLastLines(scene, m[1])],
  [/、?\{新 run_id\}(?:\(R2\))? ?は正規表現 `([^`]+)` に一致し(?: (\S+) とは異なる)?/, (scene, m) => assert.match(r.newRunId(scene), new RegExp(m[1]))],
  [/\(\{新 run_id\} は `([^`]+)` に一致\)/, (scene, m) => assert.match(r.newRunId(scene), new RegExp(m[1]))],
  [/、それより前に `(request_status=REQUESTED)` がある/, (scene, m) => assert.ok(scene.abort.lines.indexOf(m[1]) >= 0 && scene.abort.lines.indexOf(m[1]) < scene.abort.lines.length - 2)],
  [/stdout の最終行が `parent_run_id=\{R2\}` であり、最終 2 行目の `run_id=\{R3\}` は `([^`]+)` に一致する/, (scene, m) => {
    assert.equal(scene.abort.lines.at(-1), `parent_run_id=${scene.names.R2}`);
    assert.match(scene.abort.lines.at(-2).replace('run_id=', ''), new RegExp(m[1]));
  }],
  [/(?:stdout の )?(\d) 行目が `([^`]+=)` で始ま(?:る|り)/, (scene, m) => assert.ok(scene.abort.lines[m[1] - 1].startsWith(m[2]), a.dump(scene))],
  [/(?:stdout の )?(\d) 行目が `([a-z_]+=[^`]+)`(?: である)?/, (scene, m) => assert.equal(scene.abort.lines[m[1] - 1], m[2], a.dump(scene))],
  [/stdout は 0 行である\([^)]*\)/, (scene) => assert.equal(scene.abort.stdout, '')],
  [/stderr は 0 行である\([^)]*\)/, (scene) => assert.equal(scene.abort.stderr, '')],
  [/stderr は `([^`]+)` と `([^`]+)` の 2 行だけである\([^)]*\)/, (scene, m) => assert.deepEqual(scene.abort.errors, [m[1], m[2]])],
  [/stderr は `([^`]+)` の 1 行だけである/, (scene, m) => assert.deepEqual(scene.abort.errors, [line(scene, m[1])], a.dump(scene))],
  [/stderr の 1 行目が `([^`]+)`(?: である)?/, (scene, m) => assert.equal(scene.abort.errors[0], m[1], a.dump(scene))],
  [/hint 行は無い/, (scene) => assert.ok(!scene.abort.stderr.includes('hint:'))],
  [/stderr に `([^`]+)` で始まる(?: 1 行が出る?| ?行は出ず)/, (scene, m) => assert.equal(scene.abort.errors.filter((entry) => entry.startsWith(m[1])).length, m[0].endsWith('出ず') ? 0 : 1, a.dump(scene))],
  [/stderr に `([^`]+)` は出ない/, (scene, m) => assert.ok(!scene.abort.stderr.includes(m[1]))],
  [/\(?`([^`]+)`(?: \.\.\.)? は出(?:ない|ず)(?:。[^)]*\)|\))?/, (scene, m) => assert.ok(!scene.abort.stderr.includes(m[1].replace(/ \.\.\..*$/, '')), a.dump(scene))],
  [/(?:stderr に|と) `((?:error|hint): [^`]+?)(?:=\.\.\.)?`(?: が出[るて]?)?/, (scene, m) => assertStderr(scene, m[1])],
  // 終了コード
  [/終了コード(?:は)? (\d)/, (scene, m) => assert.equal(scene.abort.status, Number(m[1]), a.dump(scene))],
  [/background-rerun\.sh はその完了を待たずに終了している/, (scene) => assert.equal(r.file(scene, r.newRunId(scene), 'green', 'exitcode.txt'), null)],
  // 実行ログ
  [/実行ログ(?: background-rerun\.sh\.log)? ?に `([^`]+)` が残(?:る|り)/, (scene, m) => assertLog(scene, m[1])],
  [/実行ログ上で slot_executions INSERT が runner 起動より前に記録されている/, (scene) => {
    const text = a.log(scene, 'background-rerun.sh');
    assert.ok(text.indexOf('table=slot_executions') >= 0 && text.indexOf('table=slot_executions') < text.indexOf('rerun started'), text);
    assertLog(scene, `INFO rerun started operator=${OPERATOR} source_run_id=${scene.runId} role=green new_run_id={新 run_id} pid=`);
  }],
  // 読まない・つながない・作らない
  [/\(?事前検証で slot_executions は読まれない\)?/, (scene) => assert.ok(!/FROM slot_executions/.test(r.psqlLog(scene)), r.psqlLog(scene))],
  [new RegExp(`facade/${ID}/execution-spec\\.json は開かれない`), (scene) => assert.ok(scene.fifo || scene.noRunDir)],
  [/管理 DB (?:への接続は行われ(?:ない|ず)|へ接続せずに)(?:\))?/, (scene) => assert.equal(scene.abort.connections, 0, a.dump(scene))],
  [/新しい run_id は発行されない|\/var\/relay-gate\/facade\/ の下に新しいディレクトリは作られず|新しい成果物ディレクトリは作成されず/, (scene) => assert.deepEqual(r.runIds(scene), scene.before.runs)],
  [/(?:(?:\$BLUE_RUNNER \/ \$GREEN_RUNNER|blue \/ green の runner) は起動されず|runner ?[はも]起動されない)/, assertNoRunner],
  [/background-rerun\.sh の終了直後には facade\/\{新 run_id\}\/ ディレクトリが存在しない/, (scene) => assert.ok(!fs.existsSync(r.runDir(scene, r.newRunId(scene))))],
  // 起動した runner
  [/(?:と異なる run_id R3 が発行され|R2 と異なる run_id R3 が発行され) ?parallel_runs\(R3\)\.parent_run_id=(\S+) である/, (scene, m) => {
    assert.notEqual(r.newRunId(scene), scene.names.R2);
    assert.equal(row(scene, 'parallel_runs').parent_run_id, m[1]);
  }],
  [/green runner のコマンドラインに `--mode background --execution-spec [^`]+` が含まれ `--` 以降の引数は無い/, (scene) => {
    const runId = r.newRunId(scene);
    assert.deepEqual(runnerCall(scene, 'green').args, ['--run-id', runId, '--job-id', 'JOB001', '--role', 'green', '--mode', 'background', '--execution-spec', path.join(r.runDir(scene, runId), 'execution-spec.json')]);
  }],
  [/green runner の環境変数に RELAY_GATE_CONFIG_DIR \/ RELAY_GATE_ARTIFACT_ROOT \/ RELAY_GATE_LOG_DIR \/ RAPID_CROSSCHECK_MODE=background \/ RAPID_CROSSCHECK_RUNNER\([^)]*\)があり、GREEN_IMPL は無い/, (scene) => {
    const { env } = runnerCall(scene, 'green');
    assert.deepEqual([env.RELAY_GATE_CONFIG_DIR, env.RELAY_GATE_ARTIFACT_ROOT, env.RELAY_GATE_LOG_DIR], [scene.configDir, scene.artifactRoot, scene.logDir]);
    assertRunnerEnv(scene, env, 'background');
  }],
  [/green runner の環境変数に RAPID_CROSSCHECK_MODE=off があり RAPID_CROSSCHECK_RUNNER \/ GREEN_IMPL は無く/, (scene) => assertRunnerEnv(scene, runnerCall(scene, 'green').env, 'off')],
  [/green runner に環境変数 RAPID_CROSSCHECK_MODE=off が渡され、RAPID_CROSSCHECK_RUNNER は渡されない/, (scene) => assertRunnerEnv(scene, runnerCall(scene, 'green').env, 'off')],
  [/green runner が `--execution-spec [^`]+ --mode background` 付きで、環境変数 RAPID_CROSSCHECK_MODE=background と RAPID_CROSSCHECK_RUNNER=\S+ を受け取って起動され\(GREEN_IMPL は渡されない\)/, (scene) => {
    const { args, env } = runnerCall(scene, 'green');
    assert.equal(args[args.indexOf('--execution-spec') + 1], path.join(r.runDir(scene, r.newRunId(scene)), 'execution-spec.json'));
    assert.equal(args[args.indexOf('--mode') + 1], 'background');
    assertRunnerEnv(scene, env, 'background');
  }],
  [/(blue|green) runner が(?:新 run の execution-spec\.json で)?起動(?:する|し)/, (scene, m) => {
    runnerCall(scene, m[1]);
    r.waitUntil(() => r.implCalls(scene).length === 1, 'the implementation to start');
  }],
  [/その後 green runner が exitcode\.txt を公開すると parallel_runs の run_id=\{新 run_id\} の status が COMPLETED になる/, (scene) => {
    r.finish(scene, r.newRunId(scene), 'green');
    r.waitUntil(() => row(scene, 'parallel_runs').status === 'COMPLETED', 'the parallel run to complete');
  }],
  [/リモート実行ホストで (\S+) が実行される/, (scene, m) => r.waitUntil(() => r.implCalls(scene, m[1]).length === 1, `${m[1]} to run`)],
  [/RELAY_GATE_CONFIG_DIR のスタブ green-runner\.sh が 1 回起動され、work の green-runner\.sh は起動されていない/, (scene) => {
    runnerCall(scene, 'green');
    assert.equal(r.calls(scene, path.join(scene.root, 'work', 'green-runner.sh')).length, 0);
  }],
  [/スタブが記録した環境変数 RAPID_CROSSCHECK_RUNNER は "<RELAY_GATE_CONFIG_DIR>(\S+)" である/, (scene, m) =>
    assert.equal(runnerCall(scene, 'green').env.RAPID_CROSSCHECK_RUNNER, `${scene.configDir}${m[1]}`)],
  [/スタブ green-runner\.sh が 1 回起動されている/, (scene) => { runnerCall(scene, 'green'); }],
  [/スタブが記録した環境変数に BLUE_RUNNER \/ UNKNOWN_KEY \/ FINAL_POLL_LIMIT_SEC \/ GREEN_JOB_MAP_CSV は無い/, (scene) => {
    const { env } = runnerCall(scene, 'green');
    ['BLUE_RUNNER', 'UNKNOWN_KEY', 'FINAL_POLL_LIMIT_SEC', 'GREEN_JOB_MAP_CSV'].forEach((name) => assert.equal(env[name], undefined));
  }],
  [/スタブ runner の終了後、.*?exitcode\.txt の中身は 2、stderr\.log は "stub failed" の 1 行のままである/, (scene) => {
    const runId = r.newRunId(scene);
    r.waitUntil(() => r.file(scene, runId, 'green', 'exitcode.txt') !== null, 'the stub to finish');
    assert.equal(r.file(scene, runId, 'green', 'exitcode.txt'), '2\n');
    assert.equal(r.file(scene, runId, 'green', 'stderr.log'), 'stub failed\n');
  }],
  // コンテナ
  [/green runner は、業務処理のイメージに relay-gate のイメージを \/opt\/relay-gate へ読み取り専用で重ねたコンテナの中で、新 run の execution-spec\.json を `--execution-spec` に受けて起動している/, (scene) => scene.assertContainer(scene)],
  [/ホストの facade\/\{新 run_id\}\/green\/ に started-at\.txt \/ stdout\.log \/ stderr\.log \/ exitcode\.txt が残り、runner が終わるとコンテナは消えている/, (scene) => {
    const runId = r.newRunId(scene);
    r.finish(scene, runId, 'green');
    ['started-at.txt', 'stdout.log', 'stderr.log', 'exitcode.txt'].forEach((name) => assert.notEqual(r.file(scene, runId, 'green', name), null, name));
    scene.assertContainerGone(scene);
  }],
  // 新しい run の成果物
  [new RegExp(`(?:/var/relay-gate/)?facade/${NEW_ID}/execution-spec\\.json があり、(?:/var/relay-gate/)?facade/${NEW_ID}/green/ に started-at\\.txt.*(?:exitcode\\.txt がある|exitcode\\.txt の中身が 6 である)`), (scene) => assertFailureFiles(scene)],
  [/facade\/\{新 run_id\}\/green\/ に background-rerun の gateway が書いた started-at\.txt .*exitcode\.txt の中身が 6 である/, (scene) => assertFailureFiles(scene)],
  [/facade\/\{新 run_id\}\/execution-spec\.json の run_id が \{新 run_id\}、parent_run_id が \S+ で、run_id \/ parent_run_id \/ restored_at 以外\([^)]*\)が R1 の spec と同一である/, (scene) => assertSameSpec(scene)],
  [/新 spec の job_id=JOB001 params=.*復元日時である\(feature-flag\.env の GREEN_IMPL が変わっていても[^)]*\)/, (scene) => {
    assertSameSpec(scene);
    const { slots, params } = r.spec(scene, r.newRunId(scene));
    assert.deepEqual([params, slots.green.host, slots.green.fixed_params, slots.green.impl_version], [['20260830'], 'app-host-01', ['--mode', 'daily'], 'v1.2.0']);
  }],
  [/新 run の execution-spec\.json の green の script は (\S+?)、map_version は v1 である/, (scene, m) => {
    const { green } = r.spec(scene, r.newRunId(scene)).slots;
    assert.deepEqual([green.script, green.map_version], [m[1], 'v1']);
  }],
  [/新 run の execution-spec\.json の parent_run_id が (\S+) である/, (scene, m) => assert.equal(r.spec(scene, r.newRunId(scene)).parent_run_id, m[1])],
  [/新 run の execution-spec\.json が作成され/, (scene) => assertSameSpec(scene)],
  [/facade\/\{新 run_id\}\/blue\/ に aborted\.txt は無い/, (scene) => assert.equal(r.file(scene, r.newRunId(scene), 'blue', 'aborted.txt'), null)],
  // 管理 DB の行
  [/R1 の rapid_crosscheck_requests は status=FAILED exit_code=6 のままで、新 run_id の依頼が別に 1 件増えている/, (scene) => {
    assertColumns(scene, row(scene, 'rapid_crosscheck_requests', a.RUN_ID), 'status=FAILED exit_code=6');
    assert.equal(a.query(scene, 'SELECT run_id FROM rapid_crosscheck_requests').length, scene.before.requests + 1);
  }],
  [/新 run_id\(R3\)の parallel_runs\.parent_run_id が \{R2\}、rapid_crosscheck_requests の .* が R2\(= R1\)と同じ値、execution_spec_uri が R2\(= R1\)と同じ値である/, (scene) => {
    const { R1, R2, R3 } = scene.names;
    const values = (runId) => {
      const q = row(scene, 'rapid_crosscheck_requests', runId);
      return [q.job_id, q.parameters, q.blue_exit_code, q.green_exit_code, row(scene, 'parallel_runs', runId).execution_spec_uri];
    };
    assert.equal(row(scene, 'parallel_runs', R3).parent_run_id, R2);
    assert.deepEqual([values(R3), values(R2)], [values(R1), values(R1)]);
  }],
  [/`run-lineage\.sh --run-id \{R3\}` の depth が R3=2、R2=1、R1=0 で出る/, async (scene) => {
    const { R1, R2, R3 } = scene.names;
    await lineage(scene, R3);
    assert.deepEqual(scene.abort.lines.slice(1).map((text) => text.split('\t').slice(0, 2)), [['2', R3], ['1', R2], ['0', R1]], a.dump(scene));
  }],
  [/新 run_id で parallel_runs\(([^)]*)\)、rapid_runs\(([^)]*)\)、rapid_crosscheck_requests\(([^)]*)\)が各 1 行ある/, (scene, m) =>
    ['parallel_runs', 'rapid_runs', 'rapid_crosscheck_requests'].forEach((table, i) => assertColumns(scene, row(scene, table), m[i + 1].replaceAll(', ', ' ')))],
  [/(parallel_runs|rapid_runs|rapid_crosscheck_requests|slot_executions) に (run_id=\{新 run_id\} .*?) がある/, (scene, m) => assertColumns(scene, row(scene, m[1]), m[2])],
  [/parallel_runs\(新 run_id\)\.status=RUNNING かつ parent_run_id=(\S+?)、slot_executions\(新 run_id, green\)\.status=RUNNING mode=background で pid が stdout の `pid=` の値と一致する/, (scene, m) => {
    assertColumns(scene, row(scene, 'parallel_runs'), `status=RUNNING parent_run_id=${m[1]}`);
    assertColumns(scene, row(scene, 'slot_executions'), `status=RUNNING mode=background ${scene.abort.lines[2]}`);
  }],
  [/parallel_runs(?: の run_id=\{新 run_id\} は STARTED|\(新 run_id\)\.status=STARTED) のまま(?:である)?/, (scene) => assertColumns(scene, row(scene, 'parallel_runs'), 'status=STARTED')],
  [/slot_executions(?:\(新 run_id, green\) は pid=NULL status=FAILED| の run_id=\{新 run_id\} slot=green の行は pid が NULL で status=FAILED)( で completed_at が設定され)?/, (scene) => {
    assertColumns(scene, row(scene, 'slot_executions'), 'slot=green pid=NULL status=FAILED');
    assert.ok(row(scene, 'slot_executions').completed_at);
  }],
  [/parallel_runs \/ rapid_runs に(?:も)?新 run_id の行(?:が|は)残らない/, (scene) => ['parallel_runs', 'rapid_runs'].forEach((table) => assert.deepEqual(a.query(scene, `SELECT run_id FROM ${table} WHERE run_id <> '${scene.runId}'`), []))],
  // 作り直した依頼を worker が処理する
  [/同依頼が worker-01 により CLAIMED → RUNNING と遷移し、worker が依頼の .* で起動コマンドを置換して比較ツールを起動する/, (scene) => {
    const request = row(scene, 'rapid_crosscheck_requests', scene.names.R2);
    assert.deepEqual([request.worker_id, request.status], ['worker-01', 'SUCCEEDED']);
    assert.ok(request.started_at && c.toolCalls(scene.worker) === 1);
    assert.deepEqual(c.toolArgs(scene.worker, 'compare.sh'), [scene.names.R2, 'JOB001', '2026-08-30', '0', '0']);
  }],
  [/parallel_runs の run_id=\{新 run_id\} の status が RUNNING から COMPLETED になり completed_at が設定される/, (scene) => {
    const run = row(scene, 'parallel_runs', scene.names.R2);
    assert.equal(run.status, 'COMPLETED');
    assert.ok(run.completed_at);
  }],
  [/`run-lineage\.sh --run-id \{新 run_id\}` の run_status 列が COMPLETED で出る/, async (scene) => {
    await lineage(scene, scene.names.R2);
    assert.equal(scene.abort.lines[1].split('\t')[5], 'COMPLETED', a.dump(scene));
  }],
];

function assertRunnerEnv(scene, env, mode) {
  assert.equal(env.RAPID_CROSSCHECK_MODE, mode);
  assert.equal(env.RAPID_CROSSCHECK_RUNNER, mode === 'off' ? undefined : r.sandbox(scene, r.NOTICE));
  assert.equal(env.GREEN_IMPL, undefined);
}

function register(cucumber, featureFiles, { sceneOf, except }) {
  facts.register(cucumber, featureFiles.map((file) => ({ file })), {
    tables: { Given: GIVEN, When: WHEN, Then: THEN },
    placeholders: ['line', 'note'],
    sceneOf,
    except,
    resultOf: (scene) => scene.abort,
  });
}

module.exports = { register, done, recreate, worker, runWorker };
