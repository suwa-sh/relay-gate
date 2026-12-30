// 速報クロスチェックの UC の step。tier BDD(rapid-crosscheck/features)と UC BDD(features/uc)が、それぞれの feature で register する。
// step の文の読み方は ops/features/steps/support/fact-steps.js(文から事実を 1 つずつ取り出し、読み落としを失敗にする)。
//
// 「worker-01 が claim した後に execute_comparison を実行する」は、実プロセスでは 1 回の起動の中で続けて起こる。そのため:
//   - 依頼が status=CLAIMED, worker_id=worker-01 の前提は、依頼を REQUESTED で置き、worker-01 の `--once` に取り出させる
//   - 取り出しと比較の開始のあいだに起きる変化(中止・ほかの worker)は、取り出しと同じトランザクションで依頼を書き換えるトリガーで起こす
//   - 比較中の中止は、比較ツールの中から依頼を ABORTED にして起こす(中止のコマンドは、まだ無い)
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const c = require('./crosscheck-scene');
const factSteps = require('../../../../ops/features/steps/support/fact-steps');
const pg = require('../../../../facade/features/steps/support/temp-postgres');
const { waitUntil } = require('../../../../facade/features/steps/support/verification');

const RID = '\\d{8}T\\d{6}-JOB\\d{3}-[0-9a-f]{8}';
const LOCAL = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d$/;
const re = (source) => new RegExp(source.replace(/RID/g, RID));
const COLUMNS = {
  parallel_runs: ['parent_run_id', 'job_id', 'parameters', 'status'],
  slot_executions: ['slot', 'status'],
  rapid_runs: ['blue_status', 'green_status', 'blue_completed_at', 'green_completed_at', 'completion_status'],
  rapid_crosscheck_requests: [
    'job_id', 'parameters', 'blue_exit_code', 'green_exit_code', 'status', 'worker_id', 'lease_until', 'requested_at', 'started_at', 'completed_at',
    'exit_code', 'stdout', 'stderr', 'error_summary',
  ],
};
const TABLE = Object.keys(COLUMNS).join('|');

function valueOf(text) {
  if (text === 'NULL') {
    return null;
  }
  return text.replace(/^(["`])([^]*)\1$/, '$2');
}

// ---- 前提: 管理 DB の行 ----

const ROW_TOKEN = new RegExp(`(${TABLE})|(依頼)|run_id=(RID)|(同 run_id)|slot=(\\w+)|(\\w+)=(\`[^\`]*\`|"[^"]*"|[^\\s,、()\`]+)`.replace('RID', RID), 'g');

// 「<表> に run_id=…, <列>=<値>, … の行がある」の並びを読む。列は、その列を持つ表に入れる
function readRows(scene, text) {
  let tables = [];
  let current = [];
  let common = {};
  let started = false;
  let last = '';
  const add = (runId, slot = '') => {
    current = tables.map((name) => c.row(scene, name, runId, {}, name === 'slot_executions' ? slot : ''));
    started = true;
    assign(common);
  };
  const assign = (values) => {
    for (const [name, value] of Object.entries(values)) {
      const owners = tables.map((table, i) => [table, current[i]]).filter(([table]) => COLUMNS[table].includes(name));
      assert.ok(owners.length > 0, `no table has the column ${name}: ${text}`);
      owners.forEach(([, target]) => { target[name] = value; });
    }
  };
  const close = () => {
    if (tables.length > 0 && !started && !tables.includes('slot_executions')) {
      add(scene.run);
    }
  };
  const rest = text.replace(ROW_TOKEN, (token, table, request, runId, same, slot, name, value, offset) => {
    if (table || request) {
      if (text.slice(last, offset) !== ' と ') {
        close();
        tables = [];
        common = {};
        started = false;
      }
      tables.push(table || 'rapid_crosscheck_requests');
      last = offset + token.length;
    } else if (runId || same) {
      scene.run = runId || scene.run;
      if (!tables.includes('slot_executions')) {
        add(scene.run);
      }
    } else if (slot) {
      add(scene.run, slot);
    } else if (started) {
      assign({ [name]: valueOf(value) });
    } else {
      common[name] = valueOf(value);
    }
    return ' ';
  });
  close();
  assert.ok(!/[A-Za-z0-9]{2,}/.test(rest), `the step has rows that were not read: ${rest}`);
  for (const request of scene.rows.rapid_crosscheck_requests.values()) {
    if (/依頼(?: run_id=| ?が status=)/.test(text) && request.status === 'CLAIMED' && request.worker_id === 'worker-01') {
      Object.assign(request, { status: 'REQUESTED', worker_id: null });
    }
  }
}

function tool(scene, values) {
  scene.tool = { ...scene.tool, ...values };
}

function claimed(scene, text) {
  readRows(scene, `依頼 ${text.match(re('run_id=RID(?:, job_id=\\w+)?'))[0]}`);
}

// 比較ツールの中から依頼を中止済みにする
function abortWhileComparing(scene) {
  const sql = `UPDATE rapid_crosscheck_requests SET status = 'ABORTED', completed_at = now() WHERE run_id = '${scene.run}' AND status = 'RUNNING'`;
  tool(scene, { exit: 0, stdout: 'result=OK\n', before: [`psql -X -q -v ON_ERROR_STOP=1 service=${scene.connRef} -c "${sql}" || exit 9`] });
}

const GIVEN = [
  // 設定
  [/\$RELAY_GATE_CONFIG_DIR\/(?=rapid-crosscheck\.env)/, null],
  [/(?:feature-flag\.env に |feature flag 設定に )?RAPID_CROSSCHECK_MODE=(off|background|foreground)/, (s, m) => { s.mode = m[1]; }],
  [/rapid-crosscheck\.env の RAPID_DB_CONN_REF=relaygate-db が指す管理 DB が停止している/, (s) => { s.dbStopped = true; }],
  [/`( {2}RAPID_DB_CONN_REF = "relaygate-db" )` と `(RAPID_COMPARE_COMMAND='[^`']*')` の 2 行だけで\(\/opt\/compare\/stub-ok\.sh は終了コード 0 を返すスタブ\)/, (s, m) => {
    s.envText = `${m[1]}\n${m[2]}\n`;
    s.env.RAPID_COMPARE_COMMAND = '/opt/compare/stub-ok.sh {job_id}';
  }],
  [/rapid-crosscheck\.env に RAPID_DB_CONN_REF の行が無い/, (s) => { s.env.RAPID_DB_CONN_REF = null; }],
  [/rapid-crosscheck\.env が存在しない/, (s) => { s.envMissing = true; }],
  [/RAPID_COMPARE_COMMAND の(?:先頭の語\()?コマンド部分\)?(?:に実行権限が無い|が実行できない\(実行権限なし\))/, (s) => { tool(s, { mode: 0o644 }); }],
  [/RAPID_COMPARE_COMMAND に `\{params\}` を含む/, (s) => { s.env.RAPID_COMPARE_COMMAND = '/opt/compare/compare.sh {job_id} {params}'; }],
  [/RAPID_COMPARE_COMMAND (?:の設定がある|が設定され)/, null],
  [/RAPID_COMPARE_COMMAND=([^`、,]*)/, (s, m) => { s.env.RAPID_COMPARE_COMMAND = m[1]; }],
  [/(RAPID_(?:DB_CONN_REF|LEASE_SEC|POLL_INTERVAL_SEC))=([^\s`、,]+)/, (s, m) => { s.env[m[1]] = m[2]; }],
  [/rapid-crosscheck\.env/, null],
  [/RELAY_GATE_NOW=(\S+Z)/, (s, m) => { s.now = m[1]; }],
  [/\((?:worker はこれをローカル時刻へ変換して now として使う。)?TZ=UTC 前提\)/, null],
  [/引数 `--run-id abc`/, null],

  // 比較ツール
  [/(?:同上で)?比較ツール[^;]*?(?:を返す|返さない|を出す)/, (s, [text]) => {
    if (/^同上で/.test(text)) {
      readRows(s, `依頼 run_id=${s.run}, job_id=JOB001`);
    }
    const quoted = (name) => (text.match(new RegExp(`${name} に \`([^\`]*)\``)) || [null, ''])[1];
    tool(s, {
      exit: Number(text.match(/(?:終了コード | )?(\d+)(?:、| を返)/)[1]),
      stdout: quoted('stdout'), stderr: quoted('stderr'), echoArgs: text.includes('受け取った引数'),
    });
  }],

  // 依頼を取り出したあとの変化
  [re('依頼 (run_id=RID, job_id=\\w+) を worker-01 が claim\\([^)]*\\)した後、比較開始前に abort-rapid-crosscheck で status=ABORTED になっている'), (s, m) => {
    claimed(s, m[1]);
    c.changeOnClaim(s, { status: 'ABORTED' });
  }],
  [re('worker-01 が rapid_crosscheck_requests の (run_id=RID, job_id=\\w+) を claim し、status=CLAIMED, worker_id=worker-01, started_at=NULL である'), (s, m) => {
    claimed(s, m[1]);
  }],
  [/比較開始前に運用者が `abort-rapid-crosscheck\.sh [^`]*` を実行して yes と答え、依頼が status=ABORTED, completed_at 設定済みになった/, (s) => {
    c.changeOnClaim(s, { status: 'ABORTED', completed_at: '2026-08-30T11:45:41' });
  }],
  [re('依頼 (run_id=RID) が status=CLAIMED, worker_id=worker-02 である'), (s, m) => {
    claimed(s, m[1]);
    c.changeOnClaim(s, { worker_id: 'worker-02' });
  }],
  [re('依頼 (run_id=RID) が status=ABORTED\\(worker-01 の比較中に abort-rapid-crosscheck で中止\\)である'), (s, m) => {
    claimed(s, m[1]);
    abortWhileComparing(s);
  }],
  [re('worker-01 が (run_id=RID) を RUNNING にして比較ツールを起動中に、依頼が abort-rapid-crosscheck で ABORTED になっている'), (s, m) => {
    claimed(s, m[1]);
    abortWhileComparing(s);
  }],
  [/管理 DB が INSERT で失敗する/, (s) => { c.failWrites(s, 'rapid_crosscheck_requests', 'INSERT'); }],

  // 行の説明
  [re(`(?:${TABLE}) に(?: ?同 run_id| status=REQUESTED| run_id=(RID)) の行[はが]無い`), (s, m) => { s.missingRun = m[1]; }],
  [re('同 run_id の slot_executions 行は 0 件'), null],
  [re('同 run_id の slot_executions 行が 2 件あり'), (s) => {
    c.row(s, 'slot_executions', s.run, { status: 'SUCCEEDED' }, 'blue');
    c.row(s, 'slot_executions', s.run, { status: 'SUCCEEDED' }, 'green');
  }],
  [/\(rapid_runs \/ rapid_crosscheck_requests の FK 先。job_id \/ parameters の正本\)/, null],
  [/\((?:運用者が abort-green を実行済み|運用者が abort-blue \/ abort-green で中止した run|foreground の blue が完了し facade が中継済み)\)/, null],
  [/\(job_id_charset(?:\([^)]*\))? ?に合わない\)/, null],
  [/運用者が background-rerun で中止した run をリランし、|background-rerun --role rapid-crosscheck が作成した /, null],
  [re('facade/(RID)/green/aborted\\.txt が公開済みである(?:\\(運用者が abort-green を実行済み\\))?'), (s, m) => {
    const dir = path.join(s.artifactRoot, 'facade', m[1], 'green');
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'aborted.txt'), '2026-08-30T11:44:30Z\n');
  }],
  [new RegExp(`^[^]*(?:${TABLE}|依頼)[^]*$`), (s, [text]) => { readRows(s, text); }],
];

// ---- 起動 ----

function placeTool(scene) {
  const file = scene.env.RAPID_COMPARE_COMMAND.split(' ')[0];
  if (!scene.toolPlaced) {
    c.writeTool(scene, path.basename(file), { echoArgs: path.basename(file) === 'echo-args.sh', ...scene.tool });
  }
  scene.toolPlaced = true;
}

// 仕様の例示のコマンド行を起動する(「...」は、前提の run の引数の省略)
function command(scene, line, begin = c.exec) {
  const omitted = `--run-id ${scene.run} --job-id ${scene.run.slice(16, -9)}`;
  const words = [...line.replace('...', omitted).replace(/\.\.\./g, '').matchAll(/"([^"]*)"|(\S+)/g)].map((m) => m[1] || m[2]);
  placeTool(scene);
  return begin(scene, path.basename(words[0]), words.slice(1));
}

const COMMAND = '`((?:/opt/relay-gate/)?rapid-crosscheck-(?:runner|worker|result)\\.sh[^`]*)`';
const WORKER = 'rapid-crosscheck-worker.sh --once --worker-id worker-01';

function sleepsUnder(pid) {
  const children = fs.readFileSync(`/proc/${pid}/task/${pid}/children`, 'utf8').split(' ').filter(Boolean);
  return children.map((child) => {
    try {
      return fs.readFileSync(`/proc/${child}/cmdline`, 'utf8').split('\0').filter(Boolean).join(' ');
    } catch {
      return ''; // 先に終わった
    }
  }).filter((line) => line.startsWith('sleep '));
}

const WHEN = [
  [/blue-completed\(exit_code=0\)と green-completed\(exit_code=0\)を同時に実行する/, (s) => Promise.all(
    ['blue', 'green'].map((role) => command(s, `rapid-crosscheck-runner.sh ${role}-completed ... --exit-code 0`)),
  )],
  [new RegExp(`${COMMAND} と ${COMMAND} を同時に起動する`), (s, m) => Promise.all([command(s, m[1]), command(s, m[2])])],
  [new RegExp(`${COMMAND} を常駐起動する`), (s, m) => {
    s.live = command(s, m[1], c.start);
    waitUntil(() => sleepsUnder(s.live.child.pid).length > 0, 'the worker to wait for the next poll');
  }],
  [new RegExp(COMMAND), (s, m) => command(s, m[1])],
  [/worker-01 が execute_comparison(?:\(run_id\))? を実行(?:し比較ツールが (\d) を返す|する)/, (s, m) => {
    if (m[1]) {
      tool(s, { exit: Number(m[1]) });
    }
    return command(s, WORKER);
  }],
  [/比較ツールが ?(?:終了コード )?0 で終了(?:し worker-01 が結果保存を実行する|する)/, (s) => command(s, WORKER)],
  [/worker-01 が `UPDATE rapid_crosscheck_requests SET status='RUNNING'[^`]*` を実行する/, (s) => command(s, WORKER)],
  [/中止後に走り切った green runner が|後から green の完了通知/, null],
];

// ---- 期待 ----

const quoted = (text) => [...text.matchAll(/`([^`]*)`/g)].map((m) => m[1]);
const request = (s, runId) => c.read(s, 'rapid_crosscheck_requests', runId);

function assertHas(scene, lines, expected) {
  for (const line of expected) {
    assert.ok(lines.includes(line), `${line}\n${c.dump(scene)}`);
  }
}

function assertColumn(scene, row, name, expected) {
  assert.ok(row, `no row for ${name}\n${c.dump(scene)}`);
  const actual = row[name];
  assert.equal(actual === null ? 'NULL' : String(actual), String(expected), `${name}\n${c.dump(scene)}`);
}

function assertRows(scene, table, runId, count) {
  assert.equal(c.table(scene, table).filter((row) => row.run_id === runId).length, count, c.dump(scene));
}

function assertNoFiles(scene) {
  assert.deepEqual(fs.readdirSync(scene.artifactRoot).filter((name) => name !== 'facade'), []);
  assert.ok(!fs.existsSync(path.join(scene.artifactRoot, 'facade', scene.run, 'rapid-crosscheck')));
  assert.equal(c.table(scene, 'rapid_crosscheck_requests').length, scene.rows.rapid_crosscheck_requests.size);
}

const assertNotStarted = (s) => { assert.equal(c.toolCalls(s), 0, c.dump(s)); };
const assertNoConnection = (s) => { assert.equal(s.connectionsMade, 0); };
const CLAIM_LINES = ['run_id=', 'job_id=', 'worker_id=', 'lease_until='];

function assertStatus(scene, status) {
  assert.ok(scene.results.length > 0);
  for (const result of scene.results) {
    assert.equal(result.status, Number(status), c.dump(scene));
  }
}

const COLUMN = '(?:status|worker_id|started_at|exit_code|error_summary)';

const THEN = [
  // 常駐
  [/worker は参照名 `relaygate-db` から解決した接続情報で管理 DB に接続し、依頼の status は `CLAIMED`、lease_until は `(\S+)`\(now \+ 300 秒\)である/, (s, m) => {
    assertColumn(s, request(s), 'lease_until', m[1]);
    c.assertLogged(s, `INFO claimed run_id=${s.run} worker_id=worker-01 lease_until=${m[1]}`);
  }],
  [/依頼が無くなった後の poll 間隔は 10 秒である\(既定の 30 秒ではない\)/, async (s) => {
    assert.deepEqual(sleepsUnder(s.live.child.pid), ['sleep 10']);
    s.live.child.kill('SIGTERM');
    assert.equal((await s.live.done).status, 0, c.dump(s));
  }],
  [/常駐起動時の claim 0 件後の sleep は 10 秒である/, async (s) => {
    const live = command(s, 'rapid-crosscheck-worker.sh --worker-id worker-01', c.start);
    waitUntil(() => sleepsUnder(live.child.pid).length > 0, 'the worker to wait for the next poll');
    assert.deepEqual(sleepsUnder(live.child.pid), ['sleep 10']);
    live.child.kill('SIGTERM');
    assert.equal((await live.done).status, 0, c.dump(s));
  }],
  [/参照名 relaygate-db で管理 DB に接続し|管理 DB 接続参照名 relaygate-db で接続して依頼を claim し|gateway は参照名 `relaygate-db` から解決した接続情報で管理 DB に接続し/, (s) => {
    assert.ok(s.connectionsMade > 0, c.dump(s));
  }],

  // 終了コード
  [/両方の終了コードは 0|両 worker の終了コードは 0/, (s) => {
    assert.equal(s.results.length, 2);
    assertStatus(s, 0);
  }],
  [/(?:(?:worker(?:-01|-02)? ?の|worker-02 は))?終了コード(?:は)? ?(\d)/, (s, m) => { assertStatus(s, m[1]); }],

  // 出力
  [/1 回目の stdout は `([^`]*)`、2 回目の stdout は `([^`]*)`(?: と `([^`]*)`)?/, (s, m) => {
    assertHas(s, s.results[0].lines, [m[1]]);
    assertHas(s, s.results[1].lines, m.slice(2).filter(Boolean));
  }],
  [/stdout (?:は|に) ?claim の 4 行\([^)]*\)に続けて `request_status=(\w+)`(?:\([^)]*\))?、`exit_code=-` が出て/, (s, m) => {
    assert.equal(s.result.lines.length, 6, c.dump(s));
    CLAIM_LINES.forEach((start, i) => assert.ok(s.result.lines[i].startsWith(start), c.dump(s)));
    assert.deepEqual(s.result.lines.slice(4), [`request_status=${m[1]}`, 'exit_code=-']);
  }],
  [/stdout は claim の 4 行に続けて `request_status=ABORTED`、`exit_code=-` が出て、stderr には何も出ない/, (s) => {
    assert.deepEqual(s.result.lines.slice(4), ['request_status=ABORTED', 'exit_code=-'], c.dump(s));
    assert.equal(s.result.stderr, '');
  }],
  [/stderr には何も出ない|stderr は 0 行/, (s) => { assert.equal(s.result.stderr, '', c.dump(s)); }],
  [/stdout は 0 行/, (s) => { assert.equal(s.result.stdout, '', c.dump(s)); }],
  [/stdout は固定 10 行で、((?:`[^`]*`(?: \/ )?)+) の順/, (s, m) => { assert.deepEqual(s.result.lines, quoted(m[1]), c.dump(s)); }],
  [/stdout は固定 10 行で、`([^`]*)` と `([^`]*)` を含む/, (s, m) => {
    assert.equal(s.result.lines.length, 10, c.dump(s));
    assertHas(s, s.result.lines, [m[1], m[2]]);
  }],
  [/stdout の 10 行の後に ?(?:空行 1 行、)?((?:`[^`]*`(?: 行)?、?)+) ?(?:が順に出る|の順で出る)(?:\([^)]*\))?/, (s, m) => {
    assert.deepEqual(s.result.lines.slice(10), ['', ...quoted(m[1])], c.dump(s));
  }],
  [/stdout の lease_until は (\S+?)\(既定の 600 秒\)/, (s, m) => { assertHas(s, s.result.lines, [`lease_until=${m[1]}`]); }],
  [/stderr は `([^`]*)` と `([^`]*)` の 2 行だけで/, (s, m) => { assert.deepEqual(s.result.errors, [m[1], m[2]], c.dump(s)); }],
  [/stderr に (?:`[^`]*`(?: \/ )?)+ で始まる行は無い/, (s, [text]) => {
    for (const start of quoted(text)) {
      assert.ok(!s.result.errors.some((line) => line.startsWith(start)), c.dump(s));
    }
  }],
  [/(stdout|stderr) に ((?:`[^`]*`[、と ]*)+)が出[てる]/, (s, m) => { assertHas(s, m[1] === 'stdout' ? s.result.lines : s.result.errors, quoted(m[2])); }],
  [/実行ログ(?: rapid-crosscheck-runner\.sh\.log)?に "([^"]*)" が残る/, (s, m) => { c.assertLogged(s, m[1]); }],
  [/(?:worker-01 の)?実行ログ(?: rapid-crosscheck-runner\.sh\.log)? ?に `([^`]*)` が残[りる]/, (s, m) => { c.assertLogged(s, m[1]); }],

  // 比較ツール
  [/比較ツールは起動され(?:ず|ない)/, assertNotStarted],
  [/比較ツールは ((?:`[^`]*`、?)+) ?をそれぞれ 1 ?(?:つの)?引数として受け取(?:り|る)(?:\(`\{params\}`[^;]*?渡る\))?/, (s, m) => {
    assert.deepEqual(c.toolArgs(s, 'echo-args.sh'), quoted(m[1]));
  }],
  [/`\/tmp\/pwned` は作られず/, () => { assert.ok(!fs.existsSync('/tmp/pwned')); }],
  [/`\$\(id\)` は(?:展開されない|コマンド置換されずそのままの文字列で渡る)\(argv 配列で起動し eval \/ bash -c \/ sh -c を使わない(?:ため)?\)/, (s) => {
    assert.ok(c.toolArgs(s, 'echo-args.sh').includes('$(id)'));
  }],
  [/依頼の stdout 列は (?:job_id=)?`JOB001`、(?:run_id=)?`([^`]*)`、(?:params=)?`\["--date","2026-08-30"\]`、(?:blue_exit_code=)?`0`、(?:green_exit_code=)?`0` を順に(?:含み|受け取ったことを示す)(?:\([^)]*\))?/, (s, m) => {
    // {params} は 1 項目 1 引数に展開される
    assertColumn(s, request(s), 'stdout', `JOB001\n${m[1]}\n--date\n2026-08-30\n0\n0\n`);
  }],

  // 処理の順
  [/1 トランザクション内で [^;]*COMMIT される/, (s) => {
    const log = pg.serverLog();
    const at = ['FROM rapid_runs WHERE run_id = \'RID\' FOR UPDATE', 'SELECT job_id, status AS run_status FROM parallel_runs WHERE run_id = \'RID\' FOR UPDATE',
      'FROM slot_executions WHERE run_id = \'RID\' AND slot = \'green\' AND status', 'INSERT INTO rapid_crosscheck_requests (run_id, job_id, parameters, blue_exit_code']
      .map((sql) => log.lastIndexOf(sql.replace('RID', s.run)));
    const begin = log.lastIndexOf('statement: BEGIN', at[0]);
    const commit = log.indexOf('statement: COMMIT', at[0]);
    assert.ok(begin >= 0 && at.every((position, i) => position > (i ? at[i - 1] : begin)) && commit > at[3], `${begin} ${at} ${commit}`);
    assert.ok(!log.slice(begin, commit).includes('slot = \'blue\''));
    assert.ok(!/slot_executions WHERE[^\n]*FOR UPDATE/.test(log.slice(begin, commit)));
    assertColumn(s, request(s), 'status', 'REQUESTED');
  }],

  // 速報実行と並行稼働実行の行
  [/rapid_runs(?:\.| の )(blue|green)_status は `?(\w+)`?/, (s, m) => { assertColumn(s, c.read(s, 'rapid_runs'), `${m[1]}_status`, m[2]); }],
  [/(blue|green)_completed_at は(?: ?ローカル ISO 8601(?:\([^)]*\))? の値| ?(\d\S+) のまま)/, (s, m) => {
    const value = c.read(s, 'rapid_runs')[`${m[1]}_completed_at`];
    assert.match(value, LOCAL);
    if (m[2]) {
      assert.equal(value, m[2]);
    }
  }],
  [/green_completed_at が記録される\(完了事実だけを記録する\)|\(完了事実だけを記録する\)/, (s) => { assert.match(c.read(s, 'rapid_runs').green_completed_at, LOCAL); }],
  [/completion_status は `?(\w+)`?/, (s, m) => { assertColumn(s, c.read(s, 'rapid_runs'), 'completion_status', m[1]); }],
  [/(green)_status は (NULL)/, (s, m) => { assertColumn(s, c.read(s, 'rapid_runs'), `${m[1]}_status`, m[2]); }],
  [/\(REQUEST_CREATED にならない\)/, null],
  [re('(?:元の )?(?:run_id=(RID) の parallel_runs|parallel_runs(?: の run_id=(RID))?) (?:の|は) ?status(?:は| は|=)`? ?`?(?:(\\w+)`?|変わらない)(?: のまま)?(?: になり| になる)?(?:\\(COMPLETED への遷移は facade の中継完了が担う\\))?'), (s, m) => {
    const row = c.read(s, 'parallel_runs', m[1] || m[2] || s.run);
    // 前提に書かれていない元の run は、COMPLETED で置いてある(crosscheck-scene.js)
    assertColumn(s, row, 'status', m[3] || 'COMPLETED');
  }],

  // 依頼の行
  [re('`UPDATE rapid_crosscheck_requests SET status=\'RUNNING\'[^`]*` の更新件数は 0|更新件数は 0 件|(?:終端 UPDATE\\(`[^`]*`\\)|RUNNING への UPDATE) ?は 0 [行件]'), (s) => {
    assert.notEqual(request(s).status, 'RUNNING');
  }],
  [re('(?:rapid_crosscheck_requests の run_id=RID の行数は|rapid_crosscheck_requests の行数は) 1'), (s) => { assertRows(s, 'rapid_crosscheck_requests', s.run, 1); }],
  [re('rapid_crosscheck_requests に(?: run_id=(RID) の| ?同 run_id の)?(?: status=REQUESTED, job_id=JOB001 の行が 1 件ある| ?行は無[いく])'), (s, m) => {
    assertRows(s, 'rapid_crosscheck_requests', m[1] || s.run, m[0].includes('1 件') ? 1 : 0);
  }],
  [re('rapid_crosscheck_requests に run_id=(RID)(?:, job_id=JOB001)?, status=REQUESTED(?:, requested_at がローカル ISO 8601\\(タイムゾーン指示子なし\\))? ?の行が(?:ちょうど)? 1 件あ[るり]'), (s, m) => {
    assertRows(s, 'rapid_crosscheck_requests', m[1], 1);
    assertColumn(s, request(s, m[1]), 'status', 'REQUESTED');
    assertColumn(s, request(s, m[1]), 'job_id', 'JOB001');
    assert.match(request(s, m[1]).requested_at, LOCAL);
  }],
  [re('run_id=(RID) の行は無いまま'), (s, m) => { assertRows(s, 'rapid_crosscheck_requests', m[1], 0); }],
  [/その行の parameters は (?:parallel_runs の値 )?`([^`]*)`(?: と同じで)?、blue_exit_code は `0`、green_exit_code は `0` である/, (s, m) => {
    assertColumn(s, request(s), 'parameters', m[1]);
    assertColumn(s, request(s), 'blue_exit_code', 0);
    assertColumn(s, request(s), 'green_exit_code', 0);
  }],
  [/JOB002 の依頼は REQUESTED のまま/, (s) => { assertColumn(s, request(s, '20260830T113500-JOB002-1a2b3c4d'), 'status', 'REQUESTED'); }],
  [/依頼は RUNNING, worker_id=worker-01 のまま/, (s) => {
    assertColumn(s, request(s), 'status', 'RUNNING');
    assertColumn(s, request(s), 'worker_id', 'worker-01');
  }],
  [/依頼の worker_id は worker-01 か worker-02 のどちらか一方/, (s) => {
    const claims = c.log(s, 'rapid-crosscheck-worker.sh').split('\n').filter((line) => line.includes(' INFO claimed '));
    assert.equal(claims.length, 1, c.dump(s));
    assert.ok(claims[0].includes(`worker_id=${request(s).worker_id}`) && ['worker-01', 'worker-02'].includes(request(s).worker_id));
  }],
  [/依頼はいったん REQUESTED に戻された後 `CLAIMED` になり/, (s) => {
    c.assertLogged(s, 'INFO lease expired released count=1');
    assert.ok(c.log(s, 'rapid-crosscheck-worker.sh').includes(` INFO claimed run_id=${s.run} `));
  }],
  [/依頼の status は `CLAIMED`、worker_id は `worker-01` のままで/, (s) => {
    assertColumn(s, request(s), 'status', 'CLAIMED');
    assertColumn(s, request(s), 'worker_id', 'worker-01');
  }],
  // `--once` は取り出した依頼を終わりまで処理する。取り出したことは、実行ログと標準出力の 4 行で見る
  [/依頼の status は `CLAIMED`/, (s) => {
    assert.ok(c.log(s, 'rapid-crosscheck-worker.sh').includes(` INFO claimed run_id=${s.run} `), c.dump(s));
    CLAIM_LINES.forEach((start, i) => assert.ok(s.result.lines[i].startsWith(start), c.dump(s)));
  }],
  [/依頼の lease_until は (\S+?)\(now \+ 300 秒\)/, (s, m) => { assertColumn(s, request(s), 'lease_until', m[1]); }],
  [/依頼は ABORTED のまま exit_code \/ stdout \/ stderr 列は保存されず|依頼の status は `ABORTED` のまま、exit_code \/ stdout \/ stderr 列は保存されない/, (s) => {
    for (const [name, value] of Object.entries({ status: 'ABORTED', exit_code: 'NULL', stdout: 'NULL', stderr: 'NULL' })) {
      assertColumn(s, request(s), name, value);
    }
    assert.equal(c.toolCalls(s), 1);
  }],
  [/依頼の status は `ABORTED` のまま、started_at は NULL のままである/, (s) => {
    assertColumn(s, request(s), 'status', 'ABORTED');
    assertColumn(s, request(s), 'started_at', 'NULL');
  }],
  [/依頼は (status=\w+(?:, \w+=(?:`[^`]*`|\w+))*)(?:, (completed_at) 設定済み)?/, (s, m) => {
    for (const [, name, value] of m[1].matchAll(/(\w+)=(`[^`]*`|\w+)/g)) {
      assertColumn(s, request(s), name, valueOf(value) === null ? 'NULL' : valueOf(value));
    }
    if (m[2]) {
      assert.match(request(s).completed_at, LOCAL);
    }
  }],
  [/started_at と completed_at はローカル ISO 8601\(タイムゾーン指示子なし\)の値/, (s) => {
    assert.match(request(s).started_at, LOCAL);
    assert.match(request(s).completed_at, LOCAL);
  }],
  [/(?:依頼の )?stdout 列は ?(?:比較ツールの標準出力 )?`([^`]*)` ?(?:を(?:そのまま)?含み)?(?:を)?/, (s, m) => { assertColumn(s, request(s), 'stdout', m[1]); }],
  [/stderr 列は `([^`]*)`(?: をそのまま含み)?/, (s, m) => { assertColumn(s, request(s), 'stderr', m[1]); }],
  [/stderr 列は空である\([^)]*\)/, (s) => { assertColumn(s, request(s), 'stderr', ''); }],
  [/error_summary は stderr 先頭行である/, (s) => { assertColumn(s, request(s), 'error_summary', request(s).stderr.split('\n')[0]); }],
  [/error_summary は `([^`]*)`/, (s, m) => { assertColumn(s, request(s), 'error_summary', m[1]); }],
  [new RegExp(`(?:依頼の )?(${COLUMN}|lease_until) は \`?([\\w:-]+)\`?`), (s, m) => { assertColumn(s, request(s), m[1], m[2]); }],
  [/(?:依頼のほかに)?別レコード(?:や|と)成果物ファイルは作られ(?:ない|ず)/, assertNoFiles],
  [re('\\(?facade/RID/rapid-crosscheck/ ディレクトリ(?:と started-at\\.txt)? ?は作られない\\)?'), assertNoFiles],

  [/final_crosscheck_requests は(?:変更され|参照され)ない/, (s) => { assert.deepEqual(c.table(s, 'final_crosscheck_requests'), s.finalBefore); }],
  [/rapid_crosscheck_requests は変更されない/, (s) => { assert.deepEqual(c.table(s, 'rapid_crosscheck_requests'), []); }],
  [/トランザクションは ROLLBACK され/, null],
  [/管理 DB は更新されない|管理 DB へ(?:は|の)接続(?:しない|は行われ(?:ず|ない))/, assertNoConnection],

  // この UC のコマンドは成果物に触らない
  [/業務ジョブのジョブスケジューラ応答は変わらない|green の Runner Result\(exitcode\.txt=`0`\)と ?(?:ジョブスケジューラ応答|green runner の終了コード)は変わらない/, (s) => {
    assert.deepEqual(fs.readdirSync(s.artifactRoot, { recursive: true, withFileTypes: true }).filter((entry) => !entry.isDirectory()), []);
  }],
];

// options: sceneOf(world)、except(text)
function register(cucumber, files, { sceneOf, except }) {
  factSteps.register(cucumber, files.map((file) => ({ file })), {
    tables: { Given: GIVEN, When: WHEN, Then: THEN },
    placeholders: ['none'],
    sceneOf,
    except,
    resultOf: (scene) => scene.result,
  });
}

module.exports = { register, command, readRows, request, assertHas, assertColumn, assertRows, tool, placeTool };
