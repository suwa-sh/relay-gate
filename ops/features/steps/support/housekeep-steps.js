// 古い記録の削除(housekeep.sh)の 2 つの UC の step。tier BDD(ops/features)と UC BDD(features/uc)が、それぞれの feature で register する。
// step の文の読み方は fact-steps.js。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const h = require('./housekeep-scene');
const anomaly = require('./anomaly-scene');
const factSteps = require('./fact-steps');
const pg = require('../../../../facade/features/steps/support/temp-postgres');

const RUN = '20260830T110000-JOB001-3f9a1c2e';
const KEPT = '20260830T130000-JOB002-9a8b7c6d';
const FINAL = '20260829T210000-final-7b2c9e1f';
const OLD = '2026-08-30T11:20:00';
const RID = '\\d{8}T\\d{6}-JOB\\d{3}-[0-9a-f]{8}';
const FID = '\\d{8}T\\d{6}-final-[0-9a-f]{8}';
const AT = '\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\d';
const CONF = '\\$RELAY_GATE_CONFIG_DIR/';
const re = (source) => new RegExp(source.replace(/RID/g, RID).replace(/FID/g, FID).replace(/\bAT\b/g, AT).replace(/CONF/g, CONF));

function specMode(scene, runId, mode, roles) {
  Object.assign(h.dirOf(scene, runId).spec, { mode, roles: Object.fromEntries(roles.map((role) => [role, role === 'blue' ? 'foreground' : 'background'])) });
}

// 起動対象のすべての slot が終わった、成果物だけの実行
function artifactOnly(scene, runId, mode, at) {
  h.finished(scene, runId, at, { rows: false, mode });
}

function leftover(scene, runId) {
  anomaly.write(h.pendingPath(scene, `${runId}/blue/exitcode.txt`), '0\n');
}

// foreground が途中で消えた実行。running.lock だけが残る
function vanished(scene, held) {
  h.finished(scene, RUN, OLD);
  const { dir, rows } = scene.runs[RUN];
  delete dir.files['blue/exitcode.txt'];
  dir.emptyRoles = ['blue'];
  dir.lock = { at: OLD, held };
  rows.parallel = ['RUNNING', null];
  rows.slots.blue = ['foreground', 'RUNNING', null];
  rows.request = null;
  h.mark(scene, `${RUN}.foreground.run-vanished`);
}

const GIVEN = [
  [/RELAY_GATE_NOW=2026-11-28T12:00:00Z で TZ=UTC である/, null],

  // 設定
  [/feature flag 設定に RAPID_CROSSCHECK_MODE=off と "LEGACY_FLAG=1" と "FINAL_CROSSCHECK_MODE=on" があり/, (s) => {
    s.mode = 'off';
    s.flagExtra = ['LEGACY_FLAG=1', 'FINAL_CROSSCHECK_MODE=on'];
  }],
  [/RAPID_CROSSCHECK_MODE=(off|background|foreground)/, (s, m) => { s.mode = m[1]; }],
  [/HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep が接続できない参照名である/, (s) => {
    s.connRef = 'HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep';
    s.dbStopped = true;
  }],
  [/HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep(?: がある|があり| があり)?/, (s) => { s.connRef = 'HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep'; }],
  [/HOUSEKEEP_DB_CONN_REF(?: の行)?が ?無[いく]/, (s) => { s.connRef = null; }],
  [/HOUSEKEEP_DB_CONN_REF(?: の行)? が無[いく]/, (s) => { s.connRef = null; }],
  [/`(HOUSEKEEP_DB_CONN_REF=(?:<SP>)*)` の行がある(?:\(<SP> は半角空白 1 個に置き換えて書き込む\))?/, (s, m) => { s.connRef = m[1].replace(/<SP>/g, ' '); }],
  [/\(<SP> は半角空白 1 個に置き換えて書き込む\)/, null],
  [/HOUSEKEEP_RETENTION_DAYS が無[いく]/, (s) => { s.retention = null; }],
  [/`(HOUSEKEEP_RETENTION_DAYS=[^`]*)` の行があり/, (s, m) => { s.retention = m[1]; }],
  [/(HOUSEKEEP_RETENTION_DAYS=\d+) (?:があり|だけがあり)/, (s, m) => { s.retention = m[1]; }],
  [/housekeep\.env に RETENTION=30 の行がある/, (s) => { s.envExtra.push('RETENTION=30'); }],
  [re('CONFhousekeep\\.env が無い'), (s) => { s.noEnvFile = true; }],
  [re('CONFfinal-crosscheck\\.env が 無い である'), (s) => { s.finalEnv = null; }],
  [re('CONFfinal-crosscheck\\.env が `([^`]*)` の行(?:だけ)?を持つ である'), (s, m) => { s.finalEnv = [m[1]]; }],
  [re('CONFfinal-crosscheck\\.env が ある\\(読み取り権限が無い\\) である'), (s) => { s.finalEnv = 'unreadable'; }],
  [re('CONFfinal-crosscheck\\.env が読み取り権限の無いファイルである'), (s) => { s.finalEnv = 'unreadable'; }],
  [re('CONFfinal-crosscheck\\.env の 1 行目が (\\S+)、2 行目が (\\S+) で、FINAL_DB_CONN_REF の行が無い'), (s, m) => { s.finalEnv = [m[1], m[2]]; }],
  [re('CONFfinal-crosscheck\\.env に `([^`]*)` と `([^`]*)` の行がある'), (s, m) => { s.finalEnv = [m[1], m[2]]; }],
  [/final-crosscheck\.env に (FINAL_DB_CONN_REF=relay_gate_final) があり/, (s, m) => { s.finalEnv = [m[1]]; }],
  [re('(?:CONF)?final-crosscheck\\.env (?:は|が)無[いく]\\((?:確報クロスチェック worker の設定が無い設置|[^)A-Za-z]*(?:DB)?[^)A-Za-z]*)\\)'), (s) => { s.finalEnv = null; }],
  [/final-crosscheck\.env が無[いく]/, (s) => { s.finalEnv = null; }],
  [/\(管理 DB を一切使わない設置\)|管理 DB を使わず|削除対象が無い|成果物の移動と削除は失敗しない|構築済みの管理 DB である/, null],
  [/RELAY_GATE_ARTIFACT_ROOT=\/var\/relay-gate が通常のファイルである/, (s) => {
    fs.rmSync(s.artifactRoot, { recursive: true });
    fs.writeFileSync(s.artifactRoot, '');
  }],
  [/HOUSEKEEP_DB_CONN_REF=relay_gate_housekeep が housekeep_del の接続を指す|が housekeep_del の接続を指す/, (s) => {
    h.finished(s, RUN, OLD);
    h.recordDeleteRole(s);
  }],

  // 管理 DB の行がある実行
  [re('削除対象の単位 (RID)\\(run 1 件\\)と、completed_at=(AT) の SUCCEEDED の確報比較依頼 (FID) があり、保持日数以内の単位が 1 件ある'), (s, m) => {
    h.finished(s, m[1], OLD);
    h.addFinal(s, m[3], 'SUCCEEDED', m[2]);
    h.finished(s, KEPT, '2026-08-30T13:10:00');
  }],
  [re('削除対象の単位 (RID) と (RID) があり、前者の管理 DB の削除がエラーになる'), (s, m) => {
    h.finished(s, m[1], OLD);
    h.finished(s, m[2], OLD);
    h.failDelete(s, m[1]);
  }],
  [re('削除対象の run (RID) に hang-detector-notified/(\\S+) があり、hang-detector-notified/management-db もある'), (s, m) => {
    h.finished(s, m[1], OLD);
    h.mark(s, m[2]);
    h.mark(s, 'management-db');
  }],
  [/housekeep\.sh が単位 1 件と確報比較依頼 1 件を削除して終了コード 0 で終わった直後である/, (s) => {
    h.finished(s, RUN, OLD);
    h.addFinal(s, FINAL, 'SUCCEEDED', '2026-08-29T22:00:00');
    h.housekeep(s);
    assert.match(s.result.stdout, /deleted_run_units=1\ndeleted_runs=1\ndeleted_final_crosscheck_requests=1\n/, h.dump(s));
    s.after = [h.snapshot(s), h.dumpDatabase(s)];
  }],
  [re('前回の housekeep\\.sh が facade/(RID)/ を housekeep-pending/RID/ へ移したあとで異常終了し、管理 DB に run_id=RID の行が残っている'), (s, m) => {
    h.finished(s, m[1], OLD);
    s.runs[m[1]].dir = null;
    leftover(s, m[1]);
  }],
  [re('前回の housekeep\\.sh が facade/(RID)/ と印を削除したあと管理 DB の行の削除に失敗し、管理 DB に同じ run_id の行が残っている'), (s, m) => {
    h.finished(s, m[1], OLD);
    s.runs[m[1]].dir = null;
  }],
  [re('facade/(RID)/ も hang-detector-notified/RID\\.\\* も無く\\([^)]*\\)、管理 DB に run_id=RID の parallel_runs\\(COMPLETED\\)・slot_executions\\(SUCCEEDED\\)・rapid_crosscheck_requests\\(SUCCEEDED\\)の行が残り、completed_at の最大が (AT) である'), (s, m) => {
    h.finished(s, m[1], m[2]);
    s.runs[m[1]].dir = null;
  }],
  [re('管理 DB の run_id=(RID) の行がすべて終端し completed_at の最大が (AT) で、facade/RID/execution-spec\\.json が JSON として解析できず、green/ ディレクトリが無い'), (s, m) => {
    h.finished(s, m[1], m[2]);
    const { dir } = s.runs[m[1]];
    dir.spec = '{';
    delete dir.files['green/exitcode.txt'];
  }],
  [re('管理 DB に run_id=(RID) の parallel_runs / slot_executions / rapid_runs / rapid_crosscheck_requests の行があり、すべて終端して completed_at の最大が (AT) で、facade/RID/execution-spec\\.json の rapid_crosscheck_mode が (\\w+) である'), (s, m) => {
    h.finished(s, m[1], m[2], { mode: m[3] });
  }],
  [re('run_id=(RID) の parallel_runs / slot_executions\\(blue, green\\)/ rapid_runs / rapid_crosscheck_requests / monitor_records\\(green\\)の行があり、すべて終端して completed_at の最大が (AT) である'), (s, m) => {
    h.finished(s, m[1], m[2]);
    s.runs[m[1]].rows.monitor = true;
  }],
  [re('run_id=(RID)、その子 (RID)、孫 (RID) がすべて終端し、completed_at の最大が (AT) である'), (s, m) => {
    h.finished(s, m[1], OLD);
    h.finished(s, m[2], OLD, { parent: m[1] });
    h.finished(s, m[3], m[4], { parent: m[2] });
  }],
  [re('run_id=(RID) と、その parent_run_id を持つ run_id=(RID) がすべて終端し、親子全体の completed_at の最大が (AT) である'), (s, m) => {
    h.finished(s, m[1], OLD);
    h.finished(s, m[2], m[3], { parent: m[1] });
  }],
  [re('background-rerun\\.sh --role green で作られた run_id=(RID) の parallel_runs\\.parent_run_id と execution-spec\\.json の parent_run_id が (RID) で、completed_at の最大が (AT) である'), (s, m) => {
    h.finished(s, m[1], m[3], { parent: m[2] });
  }],
  [re('background-rerun\\.sh --role rapid-crosscheck で作られた run_id=(RID) は成果物ディレクトリを持たず、parallel_runs\\(parent_run_id=(RID)\\)が (\\w+)、rapid_crosscheck_requests が (\\w+) である'), (s, m) => {
    rapidRerun(s, m[1], m[2], m[3], m[4]);
  }],
  [re('前のシナリオと同じ親子で、run_id=(RID) の parallel_runs が (\\w+)、rapid_crosscheck_requests が (\\w+) である'), (s, m) => {
    h.finished(s, RUN, OLD);
    rapidRerun(s, m[1], RUN, m[2], m[3]);
  }],
  [re('親子全体の completed_at の最大が (AT) である'), (s, m) => {
    const { rows } = s.runs[s.last];
    rows.parallel[1] = m[1];
    rows.request[1] = m[1];
  }],
  [re('run_id=(RID) の parallel_runs が COMPLETED\\(completed_at=(AT)\\)、slot_executions の blue\\(foreground\\)が SUCCEEDED\\(completed_at=AT\\)で、green\\(background\\)が RUNNING である'), (s, m) => {
    h.finished(s, m[1], m[2]);
    unfinishedGreen(s, m[1]);
  }],
  [re('run_id=(RID) の green/exitcode\\.txt はあるが slot_executions の green が RUNNING のままである'), (s, m) => {
    h.finished(s, m[1], '2026-06-01T10:30:00');
    Object.assign(s.runs[m[1]].rows, { request: null });
    s.runs[m[1]].rows.slots.green = ['background', 'RUNNING', null];
  }],
  [re('run_id=(RID) の parallel_runs が COMPLETED、slot_executions がすべて SUCCEEDED で completed_at の最大が (AT) である'), (s, m) => { h.finished(s, m[1], m[2]); }],
  [/rapid_crosscheck_requests の status が (\w+) である/, (s, m) => { s.runs[s.last].rows.request = [m[1], null]; }],
  [re('run_id=(RID) の parallel_runs\\.requested_at が (AT)、completed_at が (AT)、slot_executions の blue の completed_at が (AT)、green の completed_at が (AT) で、すべて終端している'), (s, m) => {
    h.finished(s, m[1], m[3]);
    const { dir, rows } = s.runs[m[1]];
    rows.requested = m[2];
    rows.slots.blue[2] = m[4];
    rows.slots.green[2] = m[5];
    dir.files['green/exitcode.txt'] = m[5];
  }],
  [re('run_id=(RID) は parallel_runs が COMPLETED、slot_executions の blue / green が SUCCEEDED、rapid_crosscheck_requests が SUCCEEDED で、completed_at の最大が (AT) である'), (s, m) => {
    h.finished(s, m[1], m[2]);
  }],
  [re('run_id=(RID) ?(?:は parallel_runs / slot_executions / rapid_crosscheck_requests の行が|は同じく|が)すべて終端し、? ?completed_at の最大が (AT) である'), (s, m) => { h.finished(s, m[1], m[2]); }],
  [re('run_id=(RID) がすべて終端している'), (s, m) => { h.finished(s, m[1], OLD); }],
  [re('管理 DB に run_id=(RID) の行が無い'), (s, m) => { assert.equal((s.runs[m[1]] || {}).rows || null, null); }],
  [re('facade/(RID)/ がすべて終了して保持日数を過ぎている'), (s, m) => { h.finished(s, m[1], OLD); }],
  [re('run_id=(RID) の行の削除中に管理 DB がエラーを返す'), (s, m) => {
    h.finished(s, m[1], OLD);
    h.failDelete(s, m[1]);
  }],
  [re('判定のあと管理 DB の削除の前に、background-rerun\\.sh --role rapid-crosscheck が parent_run_id=(RID) の run_id=(RID) を作った'), (s, m) => {
    // 判定が済んだ後の、置き場への rename の直前に、別の接続から行を足す
    h.finished(s, m[1], OLD);
    const db = h.database(s);
    const sql = `INSERT INTO parallel_runs (run_id, parent_run_id, job_id, parameters, execution_spec_uri, status, requested_at)
      VALUES ('${m[2]}', '${m[1]}', 'JOB001', '[]', '', 'RUNNING', '2026-11-28T12:00:00') ON CONFLICT DO NOTHING`;
    h.stubMove(s, `psql -X -q -h '${db.host}' -p '${db.port}' -U '${db.user}' -d '${db.dbname}' <<'SQL'\n${sql};\nSQL`);
    s.rerun = m[2];
  }],

  // 成果物だけの実行
  [re('facade/(RID)/ の foreground は exitcode\\.txt が 6、outcome\\.txt が result-unknown で、aborted\\.txt が無く、更新から保持日数を過ぎている'), (s, m) => {
    artifactOnly(s, m[1], 'off', OLD);
    const { dir } = s.runs[m[1]];
    dir.files['blue/outcome.txt'] = OLD;
    Object.assign(dir.text, { 'blue/exitcode.txt': '6\n', 'blue/outcome.txt': 'result-unknown\n' });
    h.mark(s, `${m[1]}.foreground.result-unknown`);
  }],
  [/foreground に exitcode\.txt も aborted\.txt も無く、管理 DB の foreground の slot_executions と parallel_runs は RUNNING のままで、running\.lock は更新から保持日数を過ぎていて (外れている|保持されている)/, (s, m) => {
    vanished(s, m[1] === '保持されている');
  }],
  [re('facade/(RID)/ と facade/(RID)/ の execution-spec\\.json の rapid_crosscheck_mode がどちらも off、parent_run_id がどちらも (RID) で、facade/RID/ は無い'), (s, m) => {
    for (const runId of [m[1], m[2]]) {
      artifactOnly(s, runId, 'off', OLD);
      s.runs[runId].dir.spec.parent = m[3];
    }
  }],
  [re('aaaa0001 は終了ファイルの最大更新時刻が (AT)、aaaa0002 は green/ に終了ファイルが無い'), (s, m) => {
    const [first, second] = Object.values(s.runs);
    first.dir.files = { 'blue/exitcode.txt': m[1], 'green/exitcode.txt': m[1] };
    delete second.dir.files['green/exitcode.txt'];
    second.dir.emptyRoles = ['green'];
  }],
  [re('facade/(RID)/execution-spec\\.json が `\\{` だけの内容である'), (s, m) => { h.dirOf(s, m[1]).spec = '{'; }],
  [re('facade/(RID)/ が execution-spec\\.json が無い である'), (s, m) => { h.dirOf(s, m[1]).spec = null; }],
  [re('facade/(RID)/ が execution-spec\\.json の rapid_crosscheck_mode が off で、slots に green があり green/ が無い である'), (s, m) => { specMode(s, m[1], 'off', ['green']); }],
  [re('facade/(RID)/execution-spec\\.json の rapid_crosscheck_mode が (\\w+) で、起動対象のすべての slot が終了し、終了ファイルの最も遅い更新時刻が (AT) である(?:\\(cutoff より前でも B-08 で残る\\))?'), (s, m) => {
    artifactOnly(s, m[1], m[2], m[3]);
  }],
  [re('facade/(RID)/\\(execution-spec\\.json の rapid_crosscheck_mode が off\\)が削除対象'), (s, m) => { artifactOnly(s, m[1], 'off', OLD); }],
  [re('facade/(RID)/(?:execution-spec\\.json| の execution-spec\\.json) の rapid_crosscheck_mode が (\\w+) で、slots に blue と green があ[りる]'), (s, m) => { specMode(s, m[1], m[2], ['blue', 'green']); }],
  [re('facade/(RID)/execution-spec\\.json の rapid_crosscheck_mode が (\\w+) で、slots に green (?:だけがあり\\(blue は mode=off\\)、blue/ ディレクトリが無い|があり)'), (s, m) => { specMode(s, m[1], m[2], ['green']); }],
  [re('facade/(RID)/execution-spec\\.json に rapid_crosscheck_mode のキーが無く、slots に green があり'), (s, m) => { specMode(s, m[1], undefined, ['green']); }],
  [re('(blue|green)/(exitcode|aborted)\\.txt の更新時刻が (AT)'), (s, m) => { h.dirOf(s, s.last).files[`${m[1]}/${m[2]}.txt`] = m[3]; }],
  [/blue\/exitcode\.txt はあるが green\/ に exitcode\.txt も aborted\.txt も無い/, (s) => {
    const dir = h.dirOf(s, s.last);
    dir.files['blue/exitcode.txt'] = '2026-03-01T10:05:00';
    dir.emptyRoles = ['green'];
  }],
  [/green\/ ディレクトリが無い/, null],
  [re('facade/ に tmp-work/ と RID\\.tmp/ がある'), (s) => {
    s.directories = ['tmp-work', `${RUN}.tmp`].map((name) => path.join(s.artifactRoot, 'facade', name));
    s.directories.forEach((directory) => fs.mkdirSync(directory, { recursive: true }));
  }],

  // 確報比較依頼
  [re('(?:管理 DB の )?final_crosscheck_requests に final_crosscheck_id=(FID)\\((\\w+)、completed_at=(AT)\\)(?:と (FID)\\((\\w+)、completed_at=(AT)\\))?がある'), (s, m) => {
    h.addFinal(s, m[1], m[2], m[3]);
    if (m[4]) {
      h.addFinal(s, m[4], m[5], m[6]);
    }
  }],
  [re('final_crosscheck_requests に final_crosscheck_id=(FID)\\(status=(\\w+)、requested_at=AT、completed_at=NULL\\)がある'), (s, m) => { h.addFinal(s, m[1], m[2], null); }],
  [/管理 DB に接続する設定/, null],

  // 印と置き場
  [re('hang-detector-notified/(\\S+?) があり、facade/RID/ が無い'), (s, m) => { h.mark(s, m[1]); }],
  [/^(?:.* )?前回の実行の残りとして housekeep-pending\/ の直下に (\S+?)、(\S+?)\/、(\S+?)\/ がこの順に作られている/, (s, m) => {
    anomaly.write(h.pendingPath(s, m[1]), 'NOTIFIED\n');
    leftover(s, m[2]);
    leftover(s, m[3]);
  }],
  [/3 つのエントリの削除がどれも権限不足で失敗する/, (s) => {
    h.lock(s, h.pendingPath(s), 0o555);
    fs.readdirSync(h.pendingPath(s)).filter((name) => !name.startsWith('notified-')).forEach((name) => h.lock(s, h.pendingPath(s, `${name}/blue`), 0o555));
  }],
  [re('前回の実行の残りとして housekeep-pending/(RID)/ と housekeep-pending/(notified-\\S+) がある'), (s, m) => {
    leftover(s, m[1]);
    anomaly.write(h.pendingPath(s, m[2]), 'NOTIFIED\n');
    s.pendingNames = [m[1], m[2]];
  }],
  [re('前回の実行の残りとして housekeep-pending/(RID)/ がある'), (s, m) => { leftover(s, m[1]); }],
  [re('housekeep-pending/(RID)/ が削除できずに残り、facade/RID/ が削除対象である'), (s, m) => {
    leftover(s, m[1]);
    h.lock(s, h.pendingPath(s, `${m[1]}/blue`), 0o555);
    h.finished(s, m[1], OLD);
  }],
  [re('housekeep-pending/(RID)/blue/ の削除が権限不足で失敗する'), (s, m) => {
    h.finished(s, m[1], OLD);
    const blue = path.join(anomaly.runDir(s, m[1]), 'blue');
    fs.mkdirSync(blue, { recursive: true });
    fs.writeFileSync(path.join(blue, 'exitcode.txt'), '0\n');
    h.lock(s, blue, 0o555);
  }],
  [/hang-detector-notified\/(\S+) がある/, (s, m) => { h.mark(s, m[1]); }],
  [/housekeep-pending\/ への rename を記録する/, (s) => { h.stubMove(s, `printf '%s → %s\\n' "\${@: -2:1}" "\${@: -1}" >>'${s.root}/moves'`); }],

  // 前後の言い回し
  [/housekeep\.env/, null],
];

function rapidRerun(scene, runId, parent, parallel, request) {
  const at = (status) => (['COMPLETED', 'ABORTED', 'SUCCEEDED', 'FAILED'].includes(status) ? OLD : null);
  Object.assign(h.rowsOf(scene, runId), { parent, parallel: [parallel, at(parallel)], request: [request, at(request)], rapidRun: false });
}

function unfinishedGreen(scene, runId) {
  const { dir, rows } = scene.runs[runId];
  delete dir.files['green/exitcode.txt'];
  dir.emptyRoles = ['green'];
  rows.slots.green = ['background', 'RUNNING', null];
  rows.request = null;
}

const WHEN = [
  [re('`?housekeep\\.sh`? が単位 RID (?:を削除する|の parallel_runs を DELETE する)'), (s) => { run(s, []); }],
  [/`?housekeep\.sh --verbose`? を実行する/, (s) => { run(s, ['--verbose']); }],
  [/(?:同じ状態のまま )?`?housekeep\.sh`? を(?:もう一度)?実行する/, (s) => { run(s, []); }],
];

function run(scene, args) {
  scene.connectionsBefore = h.connections(scene).length;
  scene.pendingBefore = fs.existsSync(h.pendingPath(scene)) ? fs.readdirSync(h.pendingPath(scene)) : [];
  h.housekeep(scene, args);
}

// ---- 結果 ----

function assertDirectory(scene, target, present) {
  assert.equal(fs.existsSync(target), present, `${target}\n${h.dump(scene)}`);
}

function assertRows(scene, runId, present) {
  const counts = h.rowCounts(scene, runId);
  if (present) {
    assert.deepEqual(counts, scene.runs[runId].counts, h.dump(scene));
    assert.ok(counts.some((line) => !line.endsWith('|0')), `the step expects rows that never existed: ${runId}`);
  } else {
    assert.ok(counts.every((line) => line.endsWith('|0')), `${counts.join('\n')}\n${h.dump(scene)}`);
  }
}

const allRuns = (scene) => Object.keys(scene.runs).filter((runId) => runId !== KEPT);
const directoryOf = (scene, runId, present) => assertDirectory(scene, anomaly.runDir(scene, runId), present);

// 残る・無くなる対象(文の中の書き方 → 確かめ方)
const SUBJECTS = [
  ['両方の run の成果物ディレクトリと管理 DB の行', (s, m, present) => allRuns(s).forEach((runId) => {
    directoryOf(s, runId, present);
    assertRows(s, runId, present);
  })],
  ['両方の run の管理 DB の行', (s, m, present) => allRuns(s).forEach((runId) => assertRows(s, runId, present))],
  ['両方のディレクトリ', (s, m, present) => (s.directories || allRuns(s).map((runId) => anomaly.runDir(s, runId))).forEach((d) => assertDirectory(s, d, present))],
  ['facade/(RID)/', (s, m, present) => {
    s.last = m[1];
    directoryOf(s, m[1], present);
  }],
  ['(?:管理 DB の )?run_id=(RID) の(?:管理 DB の)?行', (s, m, present) => assertRows(s, m[1], present)],
  ['(FID) の行', (s, m, present) => assert.equal(h.finalExists(s, m[1]), present, h.dump(s))],
  ['housekeep-pending/(RID)/', (s, m, present) => assertDirectory(s, h.pendingPath(s, m[1]), present)],
  ['hang-detector-notified/([\\w.-]+)', (s, m, present) => assertDirectory(s, h.markPath(s, m[1]), present)],
  ['(RID) の成果物', (s, m, present) => {
    s.last = m[1];
    directoryOf(s, m[1], present);
  }],
  ['成果物ディレクトリ', (s, m, present) => directoryOf(s, s.last, present)],
  ['管理 DB の行', (s, m, present) => assertRows(s, s.last, present)],
].map(([source, check]) => [source.replace(/RID/g, RID).replace(/FID/g, FID), check]);
const ANY = `(?:${SUBJECTS.map(([source]) => source.replace(/\((?!\?)/g, '(?:')).join('|')})`;

function assertSubjects(scene, [, list, state]) {
  const present = state.includes('残');
  let rest = list;
  while (rest) {
    const found = SUBJECTS.map(([source, check]) => [rest.match(new RegExp(`^${source}`)), check]).find(([m]) => m);
    assert.ok(found, `unknown subject: ${rest}`);
    found[1](scene, found[0], present);
    rest = rest.slice(found[0][0].length).replace(/^ ?と ?/, '');
  }
}

const expand = (line) => line.replace(/\$RELAY_GATE_CONFIG_DIR/g, '/etc/relay-gate').replace(/\$RELAY_GATE_ARTIFACT_ROOT/g, '/var/relay-gate');

function assertLines(scene, list) {
  for (const [, line] of list.matchAll(/"([^"]*)"/g)) {
    assert.ok(scene.result.lines.includes(expand(line)), `${line}\n${h.dump(scene)}`);
  }
}

function assertNoStart(scene, list) {
  for (const [, start] of list.matchAll(/"([^"]*)"/g)) {
    assert.ok(!scene.result.lines.some((line) => line.startsWith(start)), `${start}\n${h.dump(scene)}`);
  }
}

const notConnected = (s) => assert.equal(h.connections(s).length, s.connectionsBefore, h.dump(s));

const THEN = [
  [/外部キー違反でロールバックし、/, null],
  [/(?:次の|次に) ?housekeep\.sh --verbose では/, (s) => {
    assertRows(s, RUN, true);
    s.runs[s.rerun] = { counts: h.rowCounts(s, s.rerun) };
    h.housekeep(s, ['--verbose']);
  }],
  [/終了コード (\d)/, (s, m) => { assert.equal(s.result.status, Number(m[1]), h.dump(s)); }],

  // 標準出力
  [/stdout が次の 8 行である/, (s, m, rows) => { assert.deepEqual(s.result.stdoutLines, rows, h.dump(s)); }],
  [/stdout は 0 行/, (s) => { assert.equal(s.result.stdout, '', h.dump(s)); }],
  [/stdout の 1 行目が (\S+?)、2 行目が (\S+) である/, (s, m) => { assert.deepEqual(s.result.stdoutLines.slice(0, 2), [m[1], m[2]], h.dump(s)); }],
  [/stdout に ((?:\w+=\S+(?: と | \/ )?)+) が出[るて]/, (s, m) => {
    assert.equal(s.result.stdoutLines.length, 8, h.dump(s));
    m[1].split(/ と | \/ /).forEach((line) => assert.ok(s.result.stdoutLines.includes(line), `${line}\n${h.dump(s)}`));
  }],
  [/\(作られた順やディレクトリの列挙順によらない\)/, null],

  // 標準エラー
  [/stderr に "info: unit kept ([^"]*)" が 1 行だけ出る/, (s, m) => {
    assert.deepEqual(s.result.lines.filter((line) => line.startsWith('info: unit kept')), [`info: unit kept ${m[1]}`], h.dump(s));
  }],
  [/stderr に ("warn: management db is not configured[^"]*") が 1 行だけ出[るて]/, (s, m) => {
    assertLines(s, m[1]);
    assert.equal(s.result.lines.filter((line) => line.includes('management db is not configured')).length, 1, h.dump(s));
  }],
  [/stderr の error 行は ("[^"]*") の 1 行だけである(?:\([^)]*\))?/, (s, m) => {
    assertLines(s, m[1]);
    assert.equal(s.result.lines.filter((line) => line.startsWith('error:')).length, 1, h.dump(s));
  }],
  [/stderr は ("[^"]*"(?: と "[^"]*")*) の (\d) 行だけ(?:である|で)/, (s, m) => {
    assertLines(s, m[1]);
    assert.equal(s.result.lines.length, Number(m[2]), h.dump(s));
  }],
  [/stderr の "([^"]*)" で始まる行は次の 3 行で、この順に出る/, (s, m, rows) => {
    assert.deepEqual(s.result.lines.filter((line) => line.startsWith(m[1])), rows.map(expand), h.dump(s));
  }],
  [/stderr に error: 行も ("[^"]*") で始まる行も出ない(?:\([^)]*\))?/, (s, m) => { assertNoStart(s, `"error:" ${m[1]}`); }],
  [/stderr に "([^"]*)" を含む行と ("[^"]*") で始まる行は出ない/, (s, m) => {
    assert.ok(!s.result.stderr.includes(m[1]), h.dump(s));
    assertNoStart(s, m[2]);
  }],
  [/(?:stderr に )?((?:"[^"]*"(?: \/ )?)+) で始まる行は出(?:ない|ず)/, (s, m) => { assertNoStart(s, m[1]); }],
  [/"([^"]*)" を含む行は出ない/, (s, m) => { assert.ok(!s.result.stderr.includes(m[1]), h.dump(s)); }],
  [/stdout・stderr・housekeep\.sh\.log のどれにも "([^"]*)" と "([^"]*)" は出ない/, (s, m) => {
    const all = `${s.result.stdout}${s.result.stderr}${h.log(s)}`;
    assert.ok(!all.includes(m[1]) && !all.includes(m[2]), all);
  }],
  [/housekeep\.sh\.log に "([^"]*)" を含む行が 3 行ある/, (s, m) => {
    assert.equal(h.log(s).split('\n').filter((line) => line.includes(m[1])).length, 3, h.log(s));
  }],
  [/stderr に両方の名前を含む行は出ない/, (s) => { s.directories.forEach((d) => assert.ok(!s.result.stderr.includes(path.basename(d)), h.dump(s))); }],
  [/(?:stderr に )?("(?:error|warn|info|hint): [^"]*"(?: と "[^"]*")*) が出[るて]/, (s, m) => { assertLines(s, m[1]); }],

  // 残ったもの・無くなったもの
  [/^housekeep-pending\/(\S+)\/ は (残る|無くなる)$/, (s, m) => { assertDirectory(s, h.pendingPath(s, m[1]), m[2] === '残る'); }],
  [re('housekeep-pending/ の 2 つのエントリは残る'), (s) => { s.pendingNames.forEach((name) => assertDirectory(s, h.pendingPath(s, name), true)); }],
  [/housekeep-pending\/ が空になり/, (s) => { assert.deepEqual(fs.readdirSync(h.pendingPath(s)), []); }],
  [/housekeep-pending\/(?:RID)?\S* ?(?:の中身)?と facade\/ の中身は変わらない/, (s) => {
    assert.deepEqual(fs.existsSync(h.pendingPath(s)) ? fs.readdirSync(h.pendingPath(s)) : [], s.pendingBefore);
    Object.keys(s.runs).forEach((runId) => directoryOf(s, runId, true));
  }],
  [re('(?:管理 DB の )?parallel_runs / slot_executions / rapid_runs / rapid_crosscheck_requests / monitor_records に run_id=(RID) の行が無い'), (s, m) => { assertRows(s, m[1], false); }],
  [/3 件の parallel_runs 行が無く/, (s) => { assert.equal(allRuns(s).length, 3); allRuns(s).forEach((runId) => assertRows(s, runId, false)); }],
  [re('管理 DB の run_id=(RID) の行はすべて残る\\(ロールバック\\)'), (s, m) => { assertRows(s, m[1], true); }],
  [re('管理 DB に run_id=(RID) の行が無い'), (s, m) => { assertRows(s, m[1], false); }],
  [/何も削除しない/, (s) => { assert.ok(fs.statSync(s.artifactRoot).isFile()); }],
  [/run ディレクトリと、hang-detector-notified\/ のその run の印が無くなる/, (s) => {
    directoryOf(s, s.last, false);
    assert.deepEqual(fs.readdirSync(h.markPath(s, '')), []);
  }],
  [/その実行の成果物・管理 DB の行・印は すべて(無くなる|残る)/, (s, m) => {
    const present = m[1] === '残る';
    directoryOf(s, RUN, present);
    assertRows(s, RUN, present);
    assert.equal(fs.readdirSync(h.markPath(s, '')).length, present ? 1 : 0);
  }],
  [/前者は無くなり、management-db は残る/, (s) => { assert.deepEqual(fs.readdirSync(h.markPath(s, '')), ['management-db']); }],
  [/成果物ルートと管理 DB の内容は 1 回目の実行の後と同じである/, (s) => { assert.deepEqual([h.snapshot(s), h.dumpDatabase(s)], s.after); }],
  [/rename の記録は (.*) の順である/, (s, m) => {
    const moves = fs.readFileSync(path.join(s.root, 'moves'), 'utf8').split(`${s.artifactRoot}/`).join('').split('\n').slice(0, -1);
    assert.deepEqual(moves, m[1].split('、'));
  }],
  [/DELETE を発行したセッションのロールは housekeep_del である/, (s) => {
    assert.deepEqual(pg.query(h.database(s), 'SELECT DISTINCT role FROM delete_roles'), ['housekeep_del']);
  }],
  [new RegExp(`(${ANY}(?: ?と ?${ANY})*) ?(?:は|が) ?(残る|残り|無くなる|無い|無く)`), assertSubjects],
  [/管理 DB には接続(?:しない|せず)/, notConnected],
];

function register(cucumber, featureFiles, { sceneOf, except }) {
  factSteps.register(cucumber, featureFiles, {
    tables: { Given: GIVEN, When: WHEN, Then: THEN },
    placeholders: ['value', 'status', 'conn_ref_line', 'mode', 'state', 'warn', 'final_env', 'code', 'line', 'pending', 'ロック', '結果'],
    sceneOf,
    except,
    resultOf: (scene) => scene.result,
  });
}

module.exports = { register, RUN, OLD, FINAL };
