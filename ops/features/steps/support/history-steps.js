// 参照系のコマンドの 2 つの UC(「リラン結果を parent_run_id で追跡する」「hang_detect_limit_minutes をジョブごとに調整する」)の step の本体。
// tier BDD と UC BDD が共有する。管理 DB の行を置いて、run-lineage.sh / hang-detect-trend.sh を実プロセスとして起動する。
// 文から「事実」を 1 つずつ取り出して適用する(読み残しがあれば失敗。support/fact-steps.js)。
'use strict';
const assert = require('node:assert/strict');
const facts = require('./fact-steps');
const a = require('./abort-scene');
const limitMap = require('../../../../facade/features/steps/support/limit-map');

const R1 = '20260830T124500-JOB001-7b2d9e01';
const R2 = '20260830T130000-JOB001-a1b2c3d4';
const NOW = '2026-08-30T00:00:00Z';

// abort-scene.js の scene を、行を自分で作る形にする
function extend(scene) {
  return Object.assign(scene, { history: true, runs: [], slotRows: [], requests: [], monitors: [], now: NOW, seed });
}

const literal = (value) => (value === undefined || value === null || value === '-' ? 'NULL' : `'${value}'`);
const jobOf = (runId) => runId.slice(16, -9);

function seed(scene) {
  scene.db = require('../../../../facade/features/steps/support/temp-postgres').createDatabase();
  const statements = scene.runs.map((run) => `INSERT INTO parallel_runs (run_id, parent_run_id, job_id, parameters, execution_spec_uri, status, requested_at, completed_at)
    VALUES ('${run.run_id}', ${literal(run.parent_run_id)}, '${jobOf(run.run_id)}', '[]', '', '${run.status || 'COMPLETED'}', '${run.requested_at || '2026-08-30T11:30:00'}', ${literal(run.completed_at || '2026-08-30T15:00:00')})`);
  statements.push(...scene.slotRows.map((id) => `INSERT INTO slot_executions (run_id, slot, mode, artifact_dir, status, started_at) VALUES ('${id}', 'green', 'background', '', 'RUNNING', '2026-08-30T12:45:00')`));
  statements.push(...scene.requests.map((id) => `INSERT INTO rapid_crosscheck_requests (run_id, job_id, parameters, blue_exit_code, green_exit_code, status, requested_at) VALUES ('${id}', 'JOB001', '[]', 0, 0, 'REQUESTED', '2026-08-30T13:00:00')`));
  statements.push(...scene.monitors.map((m, index) => `INSERT INTO monitor_records (run_id, role, target_type, job_id, monitor_status, started_at, elapsed_minutes, hang_detect_limit_minutes, hang_suspected_at, alerted_at, elapsed_minutes_at_alert, judged_at)
    VALUES ('${m.run_id || `20260829T02000${index}-${m.job_id}-0000000${index}`}', '${m.role || 'green'}', 'background_slot', '${m.job_id || 'JOB001'}', '${m.monitor_status || 'COMPLETED'}', '2026-08-01T02:00:00', 90, ${m.hang_detect_limit_minutes || 60},
      ${literal(m.hang_suspected_at)}, ${literal(m.alerted_at)}, ${literal(m.elapsed_minutes_at_alert)}, '${m.judged_at || '2026-08-29T02:50:00'}')`));
  if (statements.length > 0) {
    a.query(scene, statements.join(';\n'));
  }
}

const run = (scene, id, parent, values = {}) => scene.runs.push({ run_id: id, parent_run_id: parent, ...values });

function threeRuns(scene) {
  run(scene, a.RUN_ID, null, { status: 'ABORTED', requested_at: '2026-08-30T11:30:00', completed_at: '2026-08-30T12:40:00' });
  run(scene, R1, a.RUN_ID, { status: 'ABORTED', requested_at: '2026-08-30T12:45:00', completed_at: '2026-08-30T13:50:00' });
  run(scene, '20260830T140000-JOB001-c4d5e6f7', R1, { requested_at: '2026-08-30T14:00:00', completed_at: '2026-08-30T15:10:00' });
}

const alerted = (minutes, day) => ({ job_id: 'JOB001', elapsed_minutes_at_alert: minutes, hang_suspected_at: `2026-08-${day}T03:15:00`, alerted_at: `2026-08-${day}T03:15:00`, judged_at: `2026-08-${day}T03:30:00` });

function threeRecords(scene) {
  scene.monitors.push(alerted(75, '01'), { ...alerted(82, '15'), alerted_at: '2026-08-15T03:22:00', judged_at: '2026-08-15T03:40:00' }, { job_id: 'JOB001' });
}

// 表の行を、列名 → 値の形で返す
function tableRows(table) {
  const [header, ...rows] = table.raw();
  return rows.map((cells) => Object.fromEntries(cells.map((cell, i) => [header[i], cell])));
}

function limits(scene) {
  scene.limitMap = scene.limitMap || limitMap.create(scene.root, { configDir: scene.configDir });
  return scene.limitMap;
}

const GIVEN = [
  [/\(日時はローカル時刻、指示子なし。TZ=UTC 前提\)|\(judged_at はローカル時刻。TZ=UTC 前提\)|\(ローカル時刻。TZ=UTC 前提\)|\(TZ=UTC 前提\)|judged_at\(ローカル時刻。TZ=UTC 前提\)はすべて既定の集計期間\(実行時刻の 3 ヶ月前以降\)に含まれる/],
  // 系譜
  [/parallel_runs に次の 3 行がある/, (scene, m, rows, table) => tableRows(table).forEach((row) => scene.runs.push(row))],
  [/slot_executions に 2 つのリラン run_id の slot=green の行がある\([^)]*\)/, (scene) => scene.slotRows.push(...scene.runs.filter((row) => row.parent_run_id !== '-').map((row) => row.run_id))],
  [/上記 3 行の parallel_runs がある/, threeRuns],
  [/parallel_runs に run_id=(\S+?)\(parent_run_id NULL\)と、それを親に持つ run_id=(\S+) がある/, (scene, m) => { run(scene, m[1], null); run(scene, m[2], m[1]); }],
  [/parallel_runs に run_id=(\S+) parent_run_id=(\S+) があり slot_executions に同 run_id の行が無く rapid_crosscheck_requests に同 run_id の行がある/, (scene, m) => {
    run(scene, m[2], null);
    run(scene, m[1], m[2]);
    scene.requests.push(m[1]);
  }],
  [/parallel_runs に元の実行 R0 と、R0 を親に持つ R1\(requested_at=(\S+), slot_executions green\)と R2\(requested_at=(\S+), rapid_crosscheck_requests のみ\)がある/, (scene, m) => {
    run(scene, a.RUN_ID, null);
    run(scene, R2, a.RUN_ID, { requested_at: m[2] });
    run(scene, R1, a.RUN_ID, { requested_at: m[1] });
    scene.slotRows.push(R1);
    scene.requests.push(R2);
  }],
  [/系譜に 5 run がある/, (scene) => {
    const ids = [0, 1, 2, 3, 4].map((n) => `20260830T1${n}0000-JOB001-0000000${n}`);
    ids.forEach((id, i) => run(scene, id, ids[i - 1]));
    scene.latest = ids.at(-1);
  }],
  // 傾向
  [/管理 DB に monitor_records が 3 件ある/, (scene, m, rows, table) => tableRows(table).forEach((row) => scene.monitors.push(row))],
  [/各行の monitor_records\.job_id が JOB001 であり/, (scene) => scene.monitors.forEach((row) => { row.job_id = 'JOB001'; })],
  [/「警告傾向を参照して上限を調整する」と同じ monitor_records 3 件がある/, threeRecords],
  [/monitor_records に JOB001 × green の COMPLETED 行が 3 件\(うち alerted_at 非 NULL が 2 件、elapsed_minutes_at_alert=75, 82\)ある/, threeRecords],
  [/monitor_records に JOB002 × green の行が 5 件あり hang_suspected_at がすべて NULL である/, (scene) => scene.monitors.push(...Array.from({ length: 5 }, () => ({ job_id: 'JOB002' })))],
  [/monitor_records に JOB001 × green の行が judged_at=(\S+) \/ (\S+) \/ (\S+?)(?: ;)? の 3 件ある/, (scene, m) => m.slice(1).forEach((at) => scene.monitors.push({ job_id: 'JOB001', judged_at: at }))],
  [/blue が foreground\(hang_detect_limit_minutes=0\)で monitor_records に run_id=(\S+) role=blue monitor_status=NOT_MONITORED がある/, (scene, m) =>
    scene.monitors.push({ run_id: m[1], role: 'blue', job_id: 'JOB001', monitor_status: 'NOT_MONITORED' })],
  // ジョブマップと業務ジョブ
  [/運用者が green slot ジョブマップ \S+ の JOB001 行の hang_detect_limit_minutes を 60 から (\d+) へ調整した\([^)]*\)/, (scene, m) => limitMap.edit(limits(scene), 'green', m[1])],
  [/ジョブマップのヘッダーは (\S+) である/, (scene, m) => assert.equal(limits(scene).header, m[1])],
  [/run_id=(\S+) の execution-spec\.json に green の hang_detect_limit_minutes=60 が記録されている/, (scene, m) => limitMap.putSpec(limits(scene), m[1], 60)],
  [/green slot ジョブマップの JOB001 行の hang_detect_limit_minutes を (\d+) に変更した/, (scene, m) => limitMap.edit(limits(scene), 'green', m[1])],
  // 設定
  [/RELAY_GATE_NOW=(\S+Z)/, (scene, m) => { [, scene.now] = m; }],
  [/で管理 DB の接続設定が無い/],
  [/RAPID_CROSSCHECK_MODE=(background|off)/, (scene, m) => { scene.mode = m[1]; }],
];

async function when(scene, [text]) {
  const [, name, rest] = text.match(/`([a-z-]+\.sh)([^`]*)`/);
  const args = rest.replace('{最新の run_id}', scene.latest).replace('R0 の run_id', a.RUN_ID).split(' ').filter((arg) => arg.length > 0);
  if (name === 'validate-config.sh') {
    scene.abort = limitMap.validate(limits(scene));
  } else if (name === 'relay-gate.sh') {
    limitMap.launch(limits(scene), name, { env: { TZ: 'UTC', RELAY_GATE_NOW: scene.now } });
  } else {
    await a.run(scene, name, args);
  }
}

const WHEN = [[/^.*`(?:run-lineage|hang-detect-trend|validate-config|relay-gate)\.sh[^`]*`.*$/, when]];

const data = (scene) => scene.abort.lines.slice(1).map((text) => text.split('\t'));

const THEN = [
  [/\(`?--since`? は[^)]*\)|\(judged_at >= since を変換なしで比較する\)|\(データ行 0 行\)|\(終了コード 0。列は無視される\)/],
  [/stdout に次の TSV が出る/, (scene, m, rows, table) => assert.deepEqual(scene.abort.lines, table.raw().map((cells) => cells.join('\t')), a.dump(scene))],
  [/`(hang-detect-trend\.sh [^`]+)` では `([^`]+)` が出る/, async (scene, m) => {
    await when(scene, [`\`${m[1]}\``]);
    assert.equal(scene.abort.status, 0);
    assert.deepEqual(scene.abort.lines.slice(1), [m[2]], a.dump(scene));
  }],
  [/`(hang-detect-trend\.sh [^`]+)` は(?= ?終了コード 2)/, (scene, m) => {
    assert.equal(scene.abort.status, 0);
    return when(scene, [`\`${m[1]}\``]);
  }],
  // ジョブマップの検証と業務ジョブ
  [/運用者は green slot ジョブマップ\(CSV\)の JOB001 行の hang_detect_limit_minutes を 82 を基準に (\d+) へ編集する/, (scene, m) => limitMap.edit(limits(scene), 'green', m[1])],
  [/`validate-config\.sh --job-map \S+` が終了コード 0 で stdout に `map_path: [^`]+` \/ `rows=` \/ `map_version=`\([^)]*\)の 3 行を出す/, (scene) => {
    limitMap.validate(limits(scene));
    limitMap.assertValid(limits(scene));
  }],
  [/stdout に `map_path: [^`]+` \/ `rows=` \/ `map_version=` の 3 行が出て、stderr に `(warn: unknown column)` は出ない/, (scene, m) => {
    limitMap.assertValid(limits(scene));
    assert.ok(!scene.abort.stderr.includes(m[1]));
  }],
  [/ジョブマップの必須列・任意列に調整日時・調整根拠の列は無く、ジョブマップに `(adjusted_at)` 列を追加して同コマンドを再実行すると stderr に `([^`]+)` が出る/, (scene, m) => {
    limitMap.addColumn(limits(scene), m[1]);
    const result = limitMap.validate(limits(scene));
    assert.equal(result.status, 0);
    assert.equal(result.stderr.trimEnd(), m[2]);
  }],
  [/発行された run_id\(\{新 run_id\}\)は `([^`]+)` に一致し、facade\/\{新 run_id\}\/execution-spec\.json の green の hang_detect_limit_minutes は (\d+) である/, (scene, m) => {
    assert.match(limits(scene).runId, new RegExp(m[1]));
    assert.equal(limitMap.limitOf(limits(scene), limits(scene).runId), Number(m[2]));
  }],
  [/facade\/(\S+)\/execution-spec\.json の green の hang_detect_limit_minutes は (\d+) のままである/, (scene, m) => assert.equal(limitMap.limitOf(limits(scene), m[1]), Number(m[2]))],
  // 行
  [/1 行目の depth が 1、2 行目の depth が 0 である/, (scene) => assert.deepEqual(data(scene).map(([depth]) => depth), ['1', '0'])],
  [/(\d) 行目の run_id が (\S+?)(?:、| である)/, (scene, m) => assert.equal(data(scene)[m[1] - 1][1], m[2])],
  [/(\d) 行目が (\d{8}T\S+) である/, (scene, m) => assert.equal(data(scene)[m[1] - 1][1], m[2])],
  [/stdout の 1 行目のデータ行の role 列が rapid-crosscheck である/, (scene) => assert.equal(data(scene)[0][4], 'rapid-crosscheck')],
  [/depth 1 の行が requested_at 昇順で R1\(role=green\)、R2\(role=rapid-crosscheck\)の順に出る/, (scene) =>
    assert.deepEqual(data(scene).filter(([depth]) => depth === '1').map((cells) => [cells[1], cells[4]]), [[R1, 'green'], [R2, 'rapid-crosscheck']])],
  [/stdout のデータ行は (\d) 行/, (scene, m) => assert.equal(data(scene).length, Number(m[1]), a.dump(scene))],
  [/stdout はヘッダー行のみ/, (scene) => assert.equal(scene.abort.lines.length, 1, a.dump(scene))],
  [/データ行の run_count は (\d) である/, (scene, m) => assert.deepEqual(data(scene).map((cells) => cells[2]), [m[1]])],
  [/、judged_at >= 2026-08-10T00:00:00 の 2 件だけが集計され、データ行は `([^`]+)` である/, (scene, m) => assert.deepEqual(scene.abort.lines.slice(1), [m[1]], a.dump(scene))],
  [/stdout の (\d) 行目が `([^`]+)` である/, (scene, m) => assert.equal(scene.abort.lines[m[1] - 1], m[2], a.dump(scene))],
  [/stderr に `([^`]+)` が出る/, (scene, m) => assert.ok(scene.abort.errors.includes(m[1]), a.dump(scene))],
  [/終了コード (\d)/, (scene, m) => assert.equal(scene.abort.status, Number(m[1]), a.dump(scene))],
];

function register(cucumber, featureFiles, { sceneOf, except }) {
  facts.register(cucumber, featureFiles.map((file) => ({ file })), {
    tables: { Given: GIVEN, When: WHEN, Then: THEN },
    placeholders: ['none'],
    sceneOf,
    except,
    resultOf: (scene) => scene.abort,
  });
}

module.exports = { register, extend };
