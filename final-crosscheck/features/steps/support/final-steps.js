// 確報クロスチェックの 5 つの UC の step。tier BDD(final-crosscheck/features)と UC BDD(features/uc)が、それぞれの feature で register する。
// step の文の読み方は ops/features/steps/support/fact-steps.js(文から事実を 1 つずつ取り出し、読み落としを失敗にする)。
//
//   - 取り出しと比較の開始のあいだに起きる変化(ほかの worker)は、取り出しと同じトランザクションで依頼を書き換えるトリガーで起こす
//   - 比較中の中止は、依頼の行を ABORTED にして起こす(中止のコマンドは、まだ無い)
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const c = require('./final-scene');
const factSteps = require('../../../../ops/features/steps/support/fact-steps');

const LOCAL = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d$/;
const VALUE = '(?:"[^"]*"|[^\\s"、。()/]+)';
const PAIRS = `(?:(?:status|exit_code|stdout|stderr|worker_id|lease_until|started_at|error_summary)=${VALUE} ?)+`;
const COLUMNS = [
  'final_crosscheck_id', 'status', 'worker_id', 'lease_until', 'requested_at', 'started_at', 'completed_at', 'exit_code', 'stdout', 'stderr', 'error_summary',
];
const decode = (text) => text.replace(/^"([^]*)"$/, '$1').replace(/\\n/g, '\n');
const inQuotes = (text) => [...text.matchAll(/"([^"]*)"|`([^`]*)`/g)].map((m) => decode(m[1] || m[2] || ''));
const shown = (text) => text.replace(/\/etc\/relay-gate/g, '$RELAY_GATE_CONFIG_DIR');

function values(text) {
  return Object.fromEntries([...text.matchAll(new RegExp(`(\\w+)=(${VALUE})`, 'g'))].map((m) => [m[1], m[2] === 'NULL' ? null : decode(m[2])]));
}

function request(scene, text) {
  scene.id = c.insert(scene, values(text));
}

// 依頼の例示の識別子を使わない Scenario では、runner が登録した依頼がその依頼になる
function setTool(scene, options, command = null) {
  const file = (command || scene.env.FINAL_COMPARE_COMMAND).split(' ')[0];
  c.writeTool(scene, path.basename(file), options);
  if (command) {
    scene.env.FINAL_COMPARE_COMMAND = command;
  }
}

function setWaiting(scene) {
  c.writeWaitingTool(scene, 'wait.sh');
  scene.env.FINAL_COMPARE_COMMAND = '/opt/compare/wait.sh';
}

const GIVEN = [
  // 実行の途中の状態
  [/`?final-crosscheck-worker\.sh --once --worker-id (final-worker-\d+)`? を起動し、該当行が status=RUNNING になった後に `?abort-final-crosscheck\.sh --run-id (\S+) --yes`? で (?:status=)?ABORTED にする/, async (s, m) => {
    s.live = c.start(s, 'final-crosscheck-worker.sh', ['--once', '--worker-id', m[1]]);
    await c.waitingPid(s);
    assert.equal(c.latest(s).status, 'RUNNING');
    c.update(s, m[2], { status: 'ABORTED', completed_at: '2026-08-30T21:30:00' });
  }],
  [/final-worker-01 が該当依頼を claim した後、[^(]*に回収されている\(usecase 単位で検証する[^]*\)$/, (s) => {
    request(s, '');
    c.changeOnClaim(s, { worker_id: 'final-worker-02' });
  }],

  // runner が登録した依頼の終わり
  [new RegExp(`別プロセスが 3 秒後に(?:、runner が登録した最新の依頼(?:\\([^)]*\\))?を|該当依頼を) ?(${PAIRS})(completed_at=now )?に更新する(?:\\([^)]*\\))?`), (s, m) => {
    s.afterRegister = values(m[1]);
  }],
  [/別プロセスが 3 秒後に、runner が登録した最新の依頼を status=ABORTED\([^)]*\)に更新する/, (s) => { s.afterRegister = { status: 'ABORTED' }; }],
  [new RegExp(`依頼(?: ${c.ID})? ?が (${PAIRS})で (\\w+) になった`), (s, m) => { s.afterRegister = { stdout: '', stderr: '', ...values(m[1]), status: m[2] }; }],
  [/ジョブスケジューラの確報ジョブ定義が final-crosscheck-runner\.sh を業務上の引数なしで起動した/, null],

  // 設定
  [/final-crosscheck\.env の 1 行目が (.+?)、2 行目が (.+?)、3 行目が ([^(]+?)(?:\(相対パス\))? ?である(?:\(\/opt\/compare\/final\.sh は実行可能\))?/, (s, m) => {
    s.envText = `${m[1]}\n${m[2]}\n${m[3]}\n`;
    c.writeTool(s, 'final.sh', {});
  }],
  [/RELAY_GATE_CONFIG_DIR に final-crosscheck\.env が無い/, (s) => { s.envMissing = true; }],
  [/final-crosscheck\.env が存在し FINAL_DB_CONN_REF が設定されている/, (s) => {
    s.env.FINAL_POLL_INTERVAL_SEC = '1';
    s.afterRegister = { status: 'SUCCEEDED', exit_code: 0 };
  }],
  [/final-crosscheck\.env に FINAL_DB_CONN_REF=relaygate-db の行だけがある/, (s) => { s.env.FINAL_COMPARE_COMMAND = null; }],
  [/の 4 行だけで、FINAL_COMPARE_COMMAND の行は無い/, (s) => { s.env.FINAL_COMPARE_COMMAND = null; }],
  [/\(既定は 60 秒 \/ 604800 秒。[^)]*\)/, null],
  [/FINAL_DB_CONN_REF が解決できない接続先を指す/, (s) => { s.dbStopped = true; }],
  [/(FINAL_(?:DB_CONN_REF|POLL_INTERVAL_SEC|POLL_LIMIT_SEC|LEASE_MINUTES))=([\w-]+)/, (s, m) => {
    s.env[m[1]] = m[2];
    // 上限まで待つ Scenario のほかでは、間隔の既定(60 秒)を待たない
    if (m[1] === 'FINAL_POLL_LIMIT_SEC' && !s.env.FINAL_POLL_INTERVAL_SEC && m[2] !== '0') {
      s.env.FINAL_POLL_INTERVAL_SEC = '1';
    }
  }],

  // 比較ツール
  [/FINAL_COMPARE_COMMAND が、?(?:起動後に)?停止シグナルを受けるまで待機するスタブを指す(?:\([^)]*\))?/, setWaiting],
  [/FINAL_COMPARE_COMMAND が `([^`]*)` (?:で|を指し)、\/opt\/compare\/final\.sh は受け取った引数を 1 行 1 引数で stdout に出して終了コード 0 を返す/, (s, m) => {
    setTool(s, { echoArgs: true }, m[1]);
  }],
  [/FINAL_COMPARE_COMMAND が、?起動時の引数を記録して(?:から)?終了コード 0 で終わる比較ツールを指す/, (s) => { setTool(s, {}, '/opt/compare/recorder.sh --full --level 2'); }],
  [/FINAL_COMPARE_COMMAND が ?(?:存在しないパス )?(\/opt\/compare\/missing\.sh)(?:\(存在しない\))?を?(?: を)?指す/, (s, m) => { s.env.FINAL_COMPARE_COMMAND = m[1]; }],
  [/FINAL_COMPARE_COMMAND が "(\/opt\/compare\/final\.sh --full)" で、\/opt\/compare\/final\.sh が存在し実行可能である/, (s, m) => { setTool(s, {}, m[1]); }],
  [/FINAL_COMPARE_COMMAND が "(compare-final\.sh --full)"\(相対パス\)である/, (s, m) => { s.env.FINAL_COMPARE_COMMAND = m[1]; }],
  [/FINAL_COMPARE_COMMAND=(\/opt\/compare\/stub-ok\.sh)/, (s, m) => { setTool(s, {}, m[1]); }],
  [/FINAL_COMPARE_COMMAND が ?(?:(\/opt\/compare\/stub-ok\.sh)\()?終了コード (\d)(?:、stdout ("[^"]*"))?(?:、stderr ("[^"]*"))? ?(?:を返す比較ツールを指す|を返す|\) ?を指す|\)を指す)/, (s, m) => {
    setTool(s, { exit: Number(m[2]), stdout: decode(m[3] || ''), stderr: decode(m[4] || '') }, m[1] || null);
  }],
  [/final-crosscheck\.env/, null],

  // 依頼
  [/rapid_runs \/ rapid_crosscheck_requests \/ parallel_runs の行数がそれぞれ 3 件である/, (s) => { c.insertRapidRows(s, 3); }],
  [/final_crosscheck_requests に REQUESTED の行が無い/, (s) => { assert.deepEqual(c.rows(s), []); }],
  [/status=REQUESTED の行が 2 件\(requested_at=(\S+) と 21:05:00\)ある/, (s, m) => {
    c.insert(s, { final_crosscheck_id: '20260830T210500-final-00000000', requested_at: '2026-08-30T21:05:00' });
    c.insert(s, { requested_at: m[1] });
  }],
  [/status=REQUESTED の行が 1 件だけある|同じ依頼が status=REQUESTED (?:である|で)/, (s) => { request(s, ''); }],
  [/((?:(?:final_crosscheck_id|status|requested_at|exit_code|stdout|stderr|worker_id|lease_until|started_at)=(?:"[^"]*"|\S+) ?)+)(?:の行)?がある(?:\([^)]*\))?/, (s, m) => { request(s, m[1]); }],
  [/final_crosscheck_requests/, null],

  [/RELAY_GATE_NOW=(\S+Z)/, (s, m) => { s.now = m[1]; }],
  [/feature flag ファイルが存在しない/, (s) => { assert.ok(!fs.existsSync(path.join(s.configDir, 'feature-flag.env'))); }],
  [/(?:final-crosscheck-)?worker(?:\.sh)? が(?:稼働していない|停止しており)/, null],
  [/RELAY_GATE_CONFIG_DIR\//, null],
];

// ---- 起動 ----

function command(scene, line) {
  const words = [...line.matchAll(/"([^"]*)"|(\S+)/g)].map((m) => m[1] || m[2]);
  return c.exec(scene, words[0], words.slice(1));
}

// 比較ツールが待つ Scenario では、途中の状態を見てから止める
async function runWorker(scene, args) {
  if (scene.env.FINAL_COMPARE_COMMAND !== '/opt/compare/wait.sh') {
    return c.exec(scene, 'final-crosscheck-worker.sh', args);
  }
  scene.live = c.start(scene, 'final-crosscheck-worker.sh', args);
  return c.waitingPid(scene);
}

async function stopLive(scene) {
  await c.stopTool(scene);
  await scene.live.done;
}

const WHEN = [
  [/`?final-crosscheck-runner\.sh`? の relay_stored_result がこの依頼に対して実行される|relay_stored_result が実行される/, (s) => c.relay(s, s.id)],
  [/(?:ジョブスケジューラが )?`?final-crosscheck-runner\.sh`? を業務上の引数なしで(?:実行して応答を確認する|実行する|起動する)/, (s) => c.exec(s, 'final-crosscheck-runner.sh')],
  [/運用者がジョブスケジューラの実行履歴で確報ジョブの結果を参照する/, (s) => {
    s.env.FINAL_POLL_INTERVAL_SEC = '1';
    return c.exec(s, 'final-crosscheck-runner.sh');
  }],
  [/final-crosscheck-worker\.sh --once --worker-id (\S+) と --worker-id (\S+) を同時に実行する/, (s, m) => Promise.all(
    [m[1], m[2]].map((id) => c.exec(s, 'final-crosscheck-worker.sh', ['--once', '--worker-id', id])),
  )],
  [/`?final-crosscheck-worker\.sh (--once(?: --verbose)?(?: --worker-id (?:"[^"]*"|[\w-]+))?)`? を実行する/, (s, m) => runWorker(
    s, [...m[1].matchAll(/"([^"]*)"|(\S+)/g)].map((word) => word[1] || word[2]),
  )],
  [/`?((?:validate-config|final-crosscheck-runner)\.sh --[^`]*?)`? を実行する/, (s, m) => command(s, m[1])],
  [/final-worker-01 が RUNNING への条件付き UPDATE\(WHERE status='CLAIMED' AND worker_id='final-worker-01'\)を発行する/, (s) => runWorker(s, ['--once', '--worker-id', 'final-worker-01'])],
  [/スタブに停止シグナルを送(?:る|り比較ツールが終了する)/, stopLive],
];

// ---- 期待 ----

function assertStatus(scene, status) {
  assert.ok(scene.results.length > 0);
  for (const result of scene.results) {
    assert.equal(result.status, Number(status), c.dump(scene));
  }
}

function assertRow(scene, expected) {
  const row = c.rows(scene).find((r) => r.final_crosscheck_id === (scene.id || c.latest(scene).final_crosscheck_id));
  assert.ok(row, c.dump(scene));
  for (const [name, value] of Object.entries(expected)) {
    assert.equal(row[name] === null ? null : String(row[name]), value, `${name}\n${c.dump(scene)}`);
  }
  return row;
}

function assertEnded(scene) {
  const row = assertRow(scene, {});
  assert.match(row.started_at, LOCAL);
  assert.match(row.completed_at, LOCAL);
}

const logText = (line) => line.replace(/^\S+ \S+ \S+ /, '');

function registeredId(scene) {
  const id = c.latest(scene).final_crosscheck_id;
  assert.match(id, c.ID_FORM);
  return id;
}

// 実行ログの行(run_id の欄は依頼の識別子。取り出す前は `-`)
function assertLogged(scene, start, least = 1) {
  const text = start.replace('<id>', () => registeredId(scene));
  const found = c.logs(scene).filter((line) => logText(line).includes(text));
  assert.ok(found.length >= least, `${text}\n${c.dump(scene)}`);
  const id = text.match(/final_crosscheck_id=(\S+)/);
  assert.ok(!id || found.every((line) => line.split(' ')[1] === id[1]), c.dump(scene));
}

function assertNotIn(scene, names) {
  for (const name of names) {
    assert.ok(!scene.result.stdout.includes(name) && !scene.result.stderr.includes(name), `${name}\n${c.dump(scene)}`);
  }
}

function assertOutput(scene, stream, lines) {
  const actual = stream === 'stdout' ? scene.result.lines : scene.result.errors;
  for (const line of lines) {
    assert.ok(actual.includes(shown(line)) || scene.result[stream] === line, `${line}\n${c.dump(scene)}`);
  }
}

const assertNoConnection = (s) => { assert.equal(s.result.connections, 0); };
const assertNoRow = (s) => { assert.deepEqual(c.rows(s), s.rowsBefore); };
const assertColumns = (s) => { assert.deepEqual(Object.keys(c.latest(s)).sort(), [...COLUMNS].sort()); };
const outOf = (name) => (name === 'stdout' || name === '標準出力' ? 'stdout' : 'stderr');
// 置いた設定のほかに読めるものが無くても動いたことで、ほかの入力を読まないことを見る
const assertOnlyConfig = (s) => {
  assert.deepEqual(fs.readdirSync(s.configDir), ['final-crosscheck.env']);
  assert.deepEqual(fs.readdirSync(s.artifactRoot, { recursive: true }), ['facade']);
  assert.equal(s.result.status, 0);
};

const THEN = [
  // 比較の途中の状態
  [/スタブが待機している間、requested_at=(\S+) の行だけが (worker_id=\S+ lease_until=\S+) で status は CLAIMED または RUNNING になり、21:05:00 の行は status=REQUESTED のままである/, (s, m) => {
    const [first, second] = c.rows(s);
    assert.equal(first.requested_at, m[1]);
    assert.deepEqual({ ...first, ...values(m[2]) }, first);
    assert.ok(['CLAIMED', 'RUNNING'].includes(first.status));
    assert.equal(second.status, 'REQUESTED');
    assert.equal(second.worker_id, null);
  }],
  [/該当行はいったん REQUESTED に戻された後、/, (s) => { assertLogged(s, 'WARN lease expired requests reset count=1'); }],
  [/スタブが待機している間(?:、該当行)?は (worker_id=\S+ lease_until=\S+) で、? ?status は CLAIMED または RUNNING である(?:\([^)]*\))?/, (s, m) => {
    assert.ok(['CLAIMED', 'RUNNING'].includes(assertRow(s, values(m[1])).status));
  }],
  [/スタブに停止シグナルを送ると/, stopLive],
  [/worker は依頼を終端\(FAILED\)まで保存して/, (s) => { assertRow(s, { status: 'FAILED', exit_code: '143' }); assertEnded(s); }],

  // 出力
  [/(stdout|標準出力)(?:は| は) ("[^"]*")(?: と完全一致(?:する|し)?| である)/, (s, m) => { assert.equal(s.result.stdout, decode(m[2]), c.dump(s)); }],
  [/stdout は ("[^"]*")、stderr は ("[^"]*") と完全一致する/, (s, m) => {
    assert.equal(s.result.stdout, decode(m[1]), c.dump(s));
    assert.equal(s.result.stderr, decode(m[2]), c.dump(s));
  }],
  [/標準エラーは ("[^"]*") と完全一致する/, (s, m) => { assert.equal(s.result.stderr, decode(m[1]), c.dump(s)); }],
  [/stdout と stderr はともに 0 バイト/, (s) => { assert.equal(s.result.stdout + s.result.stderr, '', c.dump(s)); }],
  [/(標準出力|標準エラー)は 0 バイト/, (s, m) => { assert.equal(s.result[outOf(m[1])], '', c.dump(s)); }],
  [/stdout は 0 行/, (s) => { assert.equal(s.result.stdout, '', c.dump(s)); }],
  [/(?:stdout と stderr に |標準出力・標準エラーに )?((?:"[^"]*" ?)+)(?:は含まれない|の文字列を含まない|の文字列は出ない(?:\([^)]*\))?)/, (s, m) => { assertNotIn(s, inQuotes(m[1])); }],
  [/stderr の 1 行目が ("[^"]*") で始まる/, (s, m) => { assert.ok(s.result.errors[0].startsWith(decode(m[1])), c.dump(s)); }],
  [/stderr は次の 5 行がこの順に出る\(契約 config_input_rules\.env_files\)/, (s, m, table) => { assert.deepEqual(s.result.errors, table.map(shown), c.dump(s)); }],
  [/stderr は ((?:(?:`[^`]*`|"[^"]*")(?: と )?)+) の [12] 行だけ(?:で(?:ある)?)?(?:\(info 行と[^)]*\))?/, (s, m) => { assert.deepEqual(s.result.errors, inQuotes(m[1]).map(shown), c.dump(s)); }],
  [/FINAL_POLL_LIMIT_SEC を含む行は出ず/, (s) => { assert.ok(!s.result.stderr.includes('FINAL_POLL_LIMIT_SEC')); }],
  [/stderr に ((?:`[^`]*`(?: \/ )?)+) で始まる行は無い/, (s, m) => {
    assert.ok(!s.result.errors.some((line) => inQuotes(m[1]).some((start) => line.startsWith(start))), c.dump(s));
  }],
  [/stderr に error 行は出ない(?:\([^)]*\))?/, (s) => { assert.equal(s.result.stderr, '', c.dump(s)); }],
  [/stderr に ("[^"]*") で始まる行が出る/, (s, m) => { assert.ok(s.result.errors.some((line) => line.startsWith(decode(m[1]))), c.dump(s)); }],
  [/stderr に "(error: polling limit exceeded)" と "(hint: the request is left unchanged)" が出る/, (s, m) => {
    assert.equal(s.result.errors.length, 2, c.dump(s));
    assert.ok(s.result.errors[0].startsWith(m[1]) && s.result.errors[1].startsWith(m[2]), c.dump(s));
  }],
  [/stderr に "([^"]*<id>[^"]*)" が出る\(<id> は[^)]*\)/, (s, m) => { assertOutput(s, 'stderr', [m[1].replace('<id>', registeredId(s))]); }],
  [/stdout が ((?:"[^"]*"(?: \/ )?)+) の 5 行である/, (s, m) => { assert.deepEqual(s.result.lines, inQuotes(m[1]).map(shown), c.dump(s)); }],
  [/標準出力に "([^"]*)" が含まれる/, (s, m) => { assert.ok(s.result.stdout.includes(m[1]), c.dump(s)); }],
  [/標準エラーに "([^"]*)" が含まれる/, (s, m) => { assert.ok(s.result.stderr.includes(m[1]), c.dump(s)); }],
  [/(stdout|stderr) に ((?:"[^"]*"、?)+) ?が(?:出る|含まれる)/, (s, m) => { assertOutput(s, m[1], inQuotes(m[2])); }],

  // 実行ログ
  [/実行ログに "INFO request registered" と "INFO polling" の行が残る/, (s) => {
    assertLogged(s, 'INFO request registered final_crosscheck_id=<id> status=REQUESTED');
    assertLogged(s, 'INFO polling final_crosscheck_id=<id> status=REQUESTED elapsed_minutes=0');
  }],
  [/runner は 1 秒間隔で status を polling し、[^(]*終了しない\(実行ログに "([^"]*)" が 2 行以上残る\)/, (s, m) => { assertLogged(s, m[1], 2); }],
  [/もう一方の worker の実行ログには "INFO no request to claim" が残り、両方とも/, (s) => {
    assert.equal(s.results.length, 2);
    assert.equal(c.logs(s).filter((line) => logText(line).startsWith('INFO no request to claim worker_id=')).length, 1, c.dump(s));
  }],
  [/(?:final-worker-02 は)?(?:終了コード 0 で )?"(INFO no request to claim)" を実行ログに残す/, (s, m) => { assertStatus(s, 0); assertLogged(s, m[1]); }],
  [/実行ログに "([^"]*)" (?:が残(?:る|り)|を残す)(?:\(<id> は[^]*?(?:例示値|一致する)\))?/, (s, m) => { assertLogged(s, m[1]); }],

  // 終了コード
  [/worker の終了コードは (\d) で/, (s, m) => { assertStatus(s, m[1]); }],
  [/終了コード(?:は|) ?(\d)(?: である| で終了する| で)?/, (s, m) => { assertStatus(s, m[1]); }],

  // 比較ツール
  [/比較ツールは FINAL_COMPARE_COMMAND の文字列と完全一致する引数だけで起動され、ファイルパス(?:\([^)]*\))?は追加されない/, (s) => {
    assert.deepEqual(c.toolArgs(s, 'recorder.sh'), ['--full', '--level', '2']);
  }],
  [/worker は(?:比較実行中に)? final_crosscheck_requests の該当行と final-crosscheck\.env 以外のファイルを開かない/, assertOnlyConfig],
  [/比較ツールは `\/opt\/compare\/final\.sh`、((?:`[^`]*`、?)+) をそれぞれ 1 引数として受け取(?:る|り)[^]*sh -c を使わない\)/, (s, m) => {
    assert.deepEqual(c.toolArgs(s, 'final.sh'), inQuotes(m[1]));
    assertRow(s, { stdout: `${inQuotes(m[1]).join('\n')}\n` });
  }],
  [/更新件数 0 のため比較ツールを起動せず/, (s) => { assert.equal(c.toolCalls(s), 0, c.dump(s)); }],
  [/成果物ディレクトリ\(facade\/<final_crosscheck_id>\/\)は作成されない/, (s) => { assert.deepEqual(fs.readdirSync(s.artifactRoot, { recursive: true }), ['facade']); }],

  // 依頼の行
  [/final_crosscheck_requests に status=REQUESTED の行が (?:1 件登録され|INSERT され)/, (s) => {
    assert.equal(c.rows(s).length, 1);
    assertLogged(s, 'INFO request registered final_crosscheck_id=<id> status=REQUESTED');
  }],
  [/依頼は status=REQUESTED で登録され、feature flag 不在を理由にしたエラーは出ない/, (s) => {
    assertLogged(s, 'INFO request registered final_crosscheck_id=<id> status=REQUESTED');
    assert.ok(!c.dump(s).includes('feature-flag'));
  }],
  [/(?:、?その行に(?:は)? ?)?business_date 列・catalog_version 列(?:は無い|が存在しない|は存在しない)/, assertColumns],
  [/登録された行は [\w /]+ の列だけを持つ/, assertColumns],
  [/final_crosscheck_requests だけが 1 件増える/, (s) => {
    assert.equal(c.rows(s).length, s.rowsBefore.length + 1);
    assert.deepEqual(c.rapidRows(s), s.rapidBefore);
  }],
  [/rapid_runs \/ rapid_crosscheck_requests \/ parallel_runs の行数は 3 件のままである/, (s) => { assert.deepEqual(c.rapidRows(s).slice(0, 3).map((r) => r.length), [3, 3, 3]); }],
  [/final_crosscheck_requests に行は(?:追加|登録)されない/, assertNoRow],
  [/管理 DB へは接続(?:しない|せず)/, assertNoConnection],
  [/該当行の worker_id は final-worker-01 または final-worker-02 のどちらか 1 つである/, (s) => {
    const claims = c.logs(s).filter((line) => logText(line).startsWith('INFO claimed '));
    assert.equal(claims.length, 1, c.dump(s));
    assert.ok(claims[0].includes(`worker_id=${c.latest(s).worker_id} `));
  }],
  [/終端の条件付き UPDATE\(WHERE status='RUNNING'\)は 0 件で/, null],
  [new RegExp(`(?:final_crosscheck_requests の)?(?:該当行|該当依頼|依頼)は (${PAIRS})(?:のまま|になる|になり|である(?:\\([^)]*\\))?)`), (s, m) => { assertRow(s, values(m[1])); }],
  [/started_at と completed_at が設定される/, assertEnded],

  // 運用者の判断
  [/運用者はその日の日次整合性を OK と判断し、[^]*リリース判断の正本にする|運用者は比較 NG として差分の原因調査に進む|運用者は原因を取り除いた後、background-rerun\.sh を使わずジョブスケジューラから確報ジョブを直接再実行する/, null],
  [/追跡は[^]*で行える\(SPEC-012-02\)/, (s) => {
    assertLogged(s, 'INFO request registered final_crosscheck_id=<id> status=REQUESTED');
    assertRow(s, { status: 'FAILED', exit_code: '6' });
  }],
  [/終端到達後|worker は|runner は|final-worker-01 は/, null],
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

module.exports = { register, assertRow, assertColumns, assertLogged, assertNotIn };
