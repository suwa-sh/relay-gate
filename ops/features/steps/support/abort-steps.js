// 中止の 2 つの UC(「現在状態を確認して停止確認に応答する」「実行を ABORTED へ遷移させる」)の step の本体。tier BDD と UC BDD が共有する。
// 1 つの step に複数の前提・期待が並ぶため、文から「事実」を 1 つずつ取り出して適用する(読み残しがあれば失敗。support/fact-steps.js)。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const facts = require('./fact-steps');
const a = require('./abort-scene');

const STARTED = { 'started-at.txt': `${a.STARTED_AT}\n` };
const OPERATOR = os.userInfo().username;

function setRun(scene, id) {
  if (id.includes('-final-')) {
    scene.final = scene.final || { id };
    scene.final.id = id;
  } else {
    scene.runId = id;
  }
}

// ---- Given ----

const ID = '\\d{8}T\\d{6}-[A-Za-z0-9]+-[0-9a-f]{8}';
const NOTES = [
  /\((?:日時はローカル時刻。)?TZ=UTC 前提\)/, /\(管理 DB 側だけ先に終端していた\)/, /\(両系完了前\)/, /\(GREEN_MODE=off で起動された run\)|\(BLUE_MODE=off で起動された run\)/,
  /\(dispatcher が中止直前に作成した競合ケース。?[^)]*\)/, /\(foreground の blue の中継が完了済み\)|\(foreground 中継が完了済みの通常 run\)/,
  /である\(成果物再確認の後に[^)]*\)/, /\(background-rerun が RUNNING 更新前に落ちた\)/, /\(前回の abort-green\.sh が管理 DB 更新で 6 終了した\)/, /テスト専用環境変数/,
];

const GIVEN = [
  ...NOTES.map((note) => [note]),
  [/`background-rerun\.sh --role rapid-crosscheck` で作成された/],
  [new RegExp(`facade/(${ID})/?`), (scene, m) => setRun(scene, m[1])],
  [new RegExp(`(?:run_id|final_crosscheck_id)=(${ID})`), (scene, m) => setRun(scene, m[1])],
  // 表示と応答の間に起きること
  [/現在状態の表示後・応答入力の前に worker が同行を SUCCEEDED に終端した/, (scene) => {
    scene.command = { name: 'abort-rapid-crosscheck.sh', args: ['--run-id', scene.runId] };
    scene.beforeAnswer = () => a.query(scene, `UPDATE rapid_crosscheck_requests SET status = 'SUCCEEDED', completed_at = '2026-08-30T12:30:00' WHERE run_id = '${scene.runId}'`);
  }],
  [/現在状態の表示時点では green\/ に started-at\.txt だけがあった/, (scene) => a.slot(scene, 'green', { files: STARTED })],
  [/現在状態の表示後、応答入力の前に runner が green\/exitcode\.txt\(中身 0\)を公開した/, (scene) => {
    scene.command = { name: 'abort-green.sh', args: ['--run-id', scene.runId] };
    scene.beforeAnswer = () => {
      process.kill(-scene.processes.green, 'SIGKILL');
      fs.writeFileSync(path.join(a.roleDir(scene, 'green'), 'exitcode.txt'), '0\n');
      a.query(scene, `UPDATE slot_executions SET status = 'SUCCEEDED', completed_at = now() WHERE run_id = '${scene.runId}'`);
    };
  }],
  // 設定
  [/RAPID_CROSSCHECK_MODE=(background|off)/, (scene, m) => { scene.mode = m[1]; }],
  [/RELAY_GATE_NOW=(\S+Z) が設定されている/, (scene, m) => { [, scene.now] = m; }],
  [/final-crosscheck\.env に FINAL_DB_CONN_REF が設定され/],
  [/final-crosscheck\.env が存在しない/, (scene) => { scene.finalEnv = null; }],
  [/final-crosscheck\.env に `(FINAL_DB_CONN_REF=)` の行だけがある/, (scene, m) => { scene.finalEnv = [m[1]]; }],
  [/final-crosscheck\.env の 1 行目が (\S+?)、2 行目が (\S+) である/, (scene, m) => { scene.finalEnv = [m[1], m[2]]; }],
  [/管理 DB が接続を拒否する/, (scene) => { scene.dbStopped = true; }],
  // 成果物
  [/execution-spec\.json が存在しない/],
  [/job_id が JOB001/],
  [/execution-spec\.json/],
  [/slots\.(blue|green) 節が無い/, (scene, m) => { scene.withRun = true; delete scene.slots[m[1]]; }],
  [/slots\.(blue|green)\.mode が (background|foreground)/, (scene, m) => a.slot(scene, m[1], { mode: m[2] })],
  [/の (blue|green)\((?:foreground|background)\)と (?:blue|green)\((?:foreground|background)\)がどちらも実行中/, (scene) => {
    a.slot(scene, 'blue', { mode: 'foreground', files: STARTED });
    a.slot(scene, 'green', { files: STARTED });
  }],
  [/運用者 ops01 が操作し、green の実装は実行中/, (scene) => a.slot(scene, 'blue', { mode: 'foreground', files: STARTED })],
  [/green が SSH 先で実行中で、接続先に接続できない/, (scene) => {
    a.slot(scene, 'green', { files: STARTED, host: 'host-green-01' });
    require('../../../../facade/features/steps/support/ssh-stub').install(scene.binDir, scene.sshBase, 'refuse');
  }],
  [/runner は消えており、impl-process\.txt の番号は別のホストのもの/, (scene) => {
    Object.assign(scene, { runId: a.RUN_ID, otherHostRole: 'blue' });
    a.slot(scene, 'blue', { files: STARTED, otherHost: true });
  }],
  [/green\/ に started-at\.txt が無い/],
  [/(blue|green)\/started-at\.txt の中身が (\S+Z)/, (scene, m) => a.slot(scene, m[1], { files: { 'started-at.txt': `${m[2]}\n` } })],
  [/(blue|green)\/started-at\.txt があり exitcode\.txt と aborted\.txt は無い/, (scene, m) => a.slot(scene, m[1], { files: STARTED })],
  [/(blue|green)\/ に started-at\.txt と exitcode\.txt\(中身 0\)がある/, (scene, m) => a.slot(scene, m[1], { files: { ...STARTED, 'exitcode.txt': '0\n' } })],
  [/(blue|green)\/ に started-at\.txt と aborted\.txt(?:\(中身 (\S+Z)\))? ?があり(?: exitcode\.txt は無い)?/, (scene, m) =>
    a.slot(scene, m[1], { files: { ...STARTED, 'aborted.txt': `${m[2] || '2026-08-30T12:40:00Z'}\n` } })],
  [/(?:(?:blue|green) slot が RUNNING\()?(blue|green)\/ に started-at\.txt(?:\(2026-08-30T11:30:05Z\))? ?(?:だけが)?あ(?:る|り)(?:・exitcode\.txt なし)?(?:・aborted\.txt なし)?(?:\(exitcode\.txt \/ aborted\.txt なし\))?\)?/,
    (scene, m) => a.slot(scene, m[1], { files: STARTED })],
  [/、exitcode\.txt と aborted\.txt は無い|で、exitcode\.txt と aborted\.txt は無い/],
  // 管理 DB
  [/slot_executions\(run_id, (blue|green)\)\.pid=(\d+)/, (scene, m) => setRow(scene, m[1], { pid: m[2] })],
  [/slot_executions\(run_id, (blue|green)\)(?:\.status| の status)?(?:=| が (?:mode=background status=)?)([A-Z]+)( pid=NULL)?(?: のまま)?/, (scene, m) => setRow(scene, m[1], { status: m[2] })],
  [/slot_executions に +(?:; +)?slot=(blue|green)(?: mode=background)?(?: status=([A-Z]+))?(?: pid=(\d+))?(?: completed_at=(\S+))? が?あ(?:る|り)/, (scene, m) =>
    setRow(scene, m[1], { ...(m[2] ? { status: m[2] } : {}), ...(m[3] ? { pid: m[3] } : {}), ...(m[4] ? { completedAt: m[4] } : {}) })],
  [/parallel_runs(?:\(run_id\)\.status=| の同 run_id の status が | の同 run_id が | の status が )([A-Z]+)/, (scene, m) => { [, scene.runStatus] = m; }],
  [/rapid_runs の同 run_id が completion_status=BOTH_SUCCEEDED/, (scene) => { scene.bothSucceeded = true; }],
  [/両系の完了通知により|その run に/],
  [/rapid_crosscheck_requests に同 run_id の行が無い/],
  [/(?:rapid_crosscheck_requests|速報比較依頼)[^A-Z]*?(?:\(run_id\)\.|に +; +|の |に )(?:job_id=JOB001 )?status=([A-Z]+)(?: worker_id=(\S+))?(?: lease_until=(\S+))?(?: started_at=(\S+))?(?: completed_at=(\S+))?/, (scene, m) => {
    scene.request = { status: m[1], workerId: m[2], leaseUntil: m[3], startedAt: m[4], completedAt: m[5] };
  }],
  [/final_crosscheck_requests に +; +status=([A-Z]+)(?: worker_id=(\S+) lease_until=(\S+) started_at=(\S+))?/, (scene, m) =>
    Object.assign(scene.final, { status: m[1], workerId: m[2], leaseUntil: m[3], startedAt: m[4] })],
  [/の rapid_crosscheck_requests が status=RUNNING/, (scene) => { scene.request = { status: 'RUNNING', workerId: 'worker-01' }; }],
];

function setRow(scene, role, values) {
  scene.rows[role] = { ...scene.rows[role], ...values };
}

// ---- When ----

// 文にあるコマンドを、端末から(応答つき)か、端末なしで起動する
async function when(scene, [text]) {
  const command = text.match(/`(abort-[a-z-]+\.sh)([^`]*)`/);
  if (command) {
    scene.command = { name: command[1], args: command[2].split(' ').filter((arg) => arg.length > 0) };
  }
  const { name, args } = scene.command;
  if (scene.keepConfig) {
    // 本物の実行の run_id は起動のたびに決まる
    args[args.indexOf('--run-id') + 1] = scene.runId;
  }
  const answer = (text.match(/`(yes|no|YES)`/) || text.match(/(yes) を応答する/) || [])[1];
  const options = { answer, beforeAnswer: scene.beforeAnswer };
  if (/stdin を \/dev\/null|stdin をパイプ|引数なし/.test(text)) {
    options.stdin = text.includes('パイプ') ? 'pipe' : 'ignore';
  } else {
    options.tty = !args.includes('--yes');
  }
  if (text.includes('2 プロセス同時に')) {
    a.build(scene);
    await Promise.all([a.run(scene, name, args, options), a.run(scene, name, args, options)]);
    return;
  }
  await a.run(scene, name, args, options);
}

const WHEN = [[/^.*`(?:abort-[a-z-]+\.sh[^`]*|yes)`.*$/, when]];

// ---- Then ----

const all = (pattern, text) => [...text.matchAll(pattern)].map((m) => m[1]);
const line = (text) => text.replace('<final-crosscheck.env のパス>', '/etc/relay-gate/final-crosscheck.env').replace('operator=ops01', `operator=${OPERATOR}`);

function assertStderr(scene, text) {
  assert.ok(scene.abort.stderr.includes(line(text)), `${text}\n${a.dump(scene)}`);
}

function assertLog(scene, pattern, expected = true) {
  const found = a.log(scene).split('\n').some((entry) => entry.includes(line(pattern)));
  assert.equal(found, expected, `${pattern}\n${a.dump(scene)}`);
}

const shown = (value) => (value === null ? 'NULL' : value);

function assertRow(scene, table, role, expected) {
  const row = { slot: () => a.slotRow(scene, role), run: () => a.runRow(scene), request: () => a.requestRow(scene), final: () => a.finalRow(scene) }[table]();
  for (const [name, value] of Object.entries(expected)) {
    if (value !== undefined) {
      assert.equal(shown(row[name]), value, `${table}.${name}\n${a.dump(scene)}`);
    }
  }
}

const roleOf = (scene) => scene.command.name.slice('abort-'.length, -'.sh'.length);

// 依頼の行を、claim(REQUESTED → CLAIMED)か比較の開始(CLAIMED → RUNNING)の条件付き UPDATE で更新し、更新した件数を返す
function workerUpdate(scene, text) {
  const claim = text.includes('worker-02');
  const set = claim ? "status = 'CLAIMED', worker_id = 'worker-02', lease_until = now()" : "status = 'RUNNING', started_at = now()";
  const where = claim ? "status = 'REQUESTED'" : "status = 'CLAIMED' AND worker_id = 'worker-01'";
  return a.query(scene, `UPDATE rapid_crosscheck_requests SET ${set} WHERE run_id = '${scene.runId}' AND ${where} RETURNING 1`).length;
}

const THEN = [
  [/\(started-at\.txt の UTC 値をローカルへ変換。TZ=UTC 前提\)|\(ローカル時刻。TZ=UTC 前提\)|\(契約 config_input_rules\.env_files\)|\(既に中止済み\)|\(併?条件付き UPDATE の更新件数 0\)/],
  [/\(REQUESTED \/ CLAIMED \/ RUNNING のいずれでも省略しない\)|\(REQUESTED \/ CLAIMED の確報比較依頼は[^)]*\)|\(UC「比較ツールで[^)]*\)|\(再確認で aborted\.txt を検出。/],
  [/\(UC「両系成功時に[^)]*」の条件「中止済み run の比較依頼作成除外」\)/],
  // 標準出力
  [/stdout の 1〜8 行目のキーが ([a-z_, ]+) の順で/, (scene, m) => assert.deepEqual(scene.abort.lines.slice(0, 8).map((text) => text.split(/[=:]/)[0]), m[1].split(', '))],
  [/stdout の (\d)〜(\d) 行目が ((?:`[^`]+`(?: \/ )?)+)/, (scene, m) => assert.deepEqual(scene.abort.lines.slice(m[1] - 1, m[2]), all(/`([^`]+)`/g, m[3]), a.dump(scene))],
  [/stdout の ?(?:先頭 (\d) 行|1〜(\d) 行目)が (run_id=.*?)(?= である| で、|であり)/, (scene, m) =>
    assert.deepEqual(scene.abort.lines.slice(0, m[1] || m[2]), m[3].trim().split(' / '), a.dump(scene))],
  [/(?:(stderr|stdout) の )?(\d) 行目が `([^`]+)`/, (scene, m) =>
    assert.equal((m[1] === 'stderr' ? scene.abort.errors : scene.abort.lines)[m[2] - 1], m[3], a.dump(scene))],
  [/stdout の末尾(?: 2 行)?[がは] `([^`]+)` と `([^`]+)`/, (scene, m) => assert.deepEqual(scene.abort.lines.slice(-2), [m[1], m[2]], a.dump(scene))],
  [/stdout の最終行が `([^`]+)`/, (scene, m) => assert.equal(scene.abort.lines.at(-1), m[1])],
  [/stdout の?(?:末尾)?に `([^`]+)`(?: が出て?る?)?/, (scene, m) => assert.ok(scene.abort.lines.slice(-2).includes(m[1]), a.dump(scene))],
  [/stdout は 0 行/, (scene) => assert.equal(scene.abort.stdout, '')],
  [/依頼の状態を示す行は無い|依頼の状態は stdout に出ない/, (scene) => assert.ok(!/request/.test(scene.abort.stdout))],
  // 標準エラー
  [/stderr に `([^`]+)` (?:を含む行)?は出ない/, (scene, m) => assert.ok(!scene.abort.stderr.includes(m[1]), a.dump(scene))],
  [/stderr にプロンプトは出ない/, (scene) => assert.ok(!scene.abort.stderr.includes('[yes/no]'))],
  [/stderr の error 行は `([^`]+)` の 1 行だけで、`([^`]+)` は出ず/, (scene, m) => {
    assert.deepEqual(scene.abort.errors.filter((text) => text.startsWith('error:')), [line(m[1])]);
    assert.ok(!scene.abort.stderr.includes(m[2]));
  }],
  [/stderr に `([^`]+)` で始まる 1 行(?:が出る)?/, (scene, m) => assert.equal(scene.abort.errors.filter((text) => text.startsWith(m[1])).length, 1, a.dump(scene))],
  [/(?:stderr に|^ ;と|と) ?`((?:対象ジョブ|error|warn|info|hint):?[^`]*)`(?: が出[るて])?/, (scene, m) => assertStderr(scene, m[1])],
  [/stderr に/],
  // 終了コードと次の段
  [/他方は終了コード 3[^`]*`\(state changed concurrently\)`\)または終了コード 0\(実行ログに `WARN management db not updated`\)のいずれかで終わる/, (scene) => {
    const others = scene.aborts.filter((result) => result.status === 3 && result.stderr.includes('(state changed concurrently)'));
    const updated = scene.aborts.filter((result) => result.status === 0).length;
    assert.ok(updated === 2 ? a.log(scene).includes('WARN management db not updated') : updated === 1 && others.length === 1, a.dump(scene));
  }],
  [/中止不可(?: ; )?として終了コード 3 で終了する/, (scene) => {
    assert.equal(scene.abort.status, 3, a.dump(scene));
    assertStderr(scene, 'error: run is not abortable');
  }],
  [/(?:後半 UC |UC「実行を ABORTED へ遷移させる」)が/],
  [/UC「実行を ABORTED へ遷移させる」の処理へ進む/, (scene) => {
    assert.equal(scene.abort.status, 0, a.dump(scene));
    assert.equal(a.slotRow(scene, 'green').status, 'ABORTED');
  }],
  [/終了コード (\d)/, (scene, m) => assert.equal(scene.abort.status, Number(m[1]), a.dump(scene))],
  [/管理 DB への接続は行われ(?:ない|ず)/, (scene) => assert.equal(scene.abort.connections, 0, a.dump(scene))],
  // 実行ログ
  [/実行ログ上で aborted\.txt の mv が管理 DB の UPDATE より前に記録されている/, (scene) => {
    const text = a.log(scene);
    assert.ok(text.indexOf('aborted.txt published') >= 0 && text.indexOf('aborted.txt published') < text.indexOf('status changed'), text);
  }],
  [/実行ログ(?: abort-[a-z-]+\.sh\.log)? ?に `rapid request aborted` を含む行(?:は残らず|は残らない|も `WARN` 行も残らない)/, (scene) => {
    assertLog(scene, 'rapid request aborted', false);
    assertLog(scene, ' WARN ', false);
  }],
  [/実行ログに `(status changed [^`]+)` は 1 行だけ残る/, (scene, m) => assert.equal(a.log(scene).split(m[1]).length - 1, 1, a.dump(scene))],
  [/実行ログ(?: abort-[a-z-]+\.sh\.log)? ?に `([^`]+)`(?: を含む(?: INFO)? ?行)? ?が残[るり]/, (scene, m) => assertLog(scene, m[1])],
  [/、依頼の明示中止は abort-rapid-crosscheck\.sh で行う/],
  // 停止
  [/blue と green の実装のプロセスグループが消え、両方の aborted\.txt があり/, (scene) => ['blue', 'green'].forEach((role) => {
    a.assertStopped(scene, role);
    assert.ok(a.roleFile(scene, role, 'aborted.txt'));
  })],
  [/green の実装のプロセスグループは残っておらず/, (scene) => a.assertStopped(scene, 'green')],
  [/blue の実装は動き続けている/, (scene) => assert.ok(a.alive(scene.processes.blue))],
  [/どのプロセスにもシグナルを送らず/, (scene) => assert.ok(a.alive(scene.processes[scene.otherHostRole]))],
  // 成果物
  [/yes 応答直後の成果物再確認で exitcode\.txt を検出し/],
  [/状態は変更されない/, (scene) => {
    assert.deepEqual(a.updates(scene), []);
    assert.equal(a.roleFile(scene, 'green', 'aborted.txt'), null);
  }],
  [new RegExp(`facade/${ID}/`)],
  [/aborted\.txt\.tmp は(?:残っていない|無く)/, (scene) => assert.deepEqual(fs.readdirSync(a.roleDir(scene, roleOf(scene))).filter((name) => name.includes('.tmp')), [])],
  [/(blue|green)\/aborted\.txt (?:が存在し|の)?中身[がは] `([^`]+)` (?:の 1 行|のまま書き直されず|である)/, (scene, m) => assert.equal(a.roleFile(scene, m[1], 'aborted.txt'), `${m[2]}\n`)],
  [/(blue|green)\/aborted\.txt の中身が `([^`]+)` の 1 行/, (scene, m) => assert.equal(a.roleFile(scene, m[1], 'aborted.txt'), `${m[2]}\n`)],
  [/(blue|green)\/aborted\.txt の(?: mtime と)?中身(?:は変わらず| ?と slot_executions の completed_at は変わらない)/, (scene, m) => {
    assert.equal(a.roleFile(scene, m[1], 'aborted.txt'), scene.slots[m[1]].files['aborted.txt']);
    if (m[0].includes('completed_at')) {
      assertRow(scene, 'slot', m[1], { completed_at: '2026-08-30T12:40:00' });
    }
  }],
  [/aborted\.txt は書き直されない/, (scene) => assert.equal(a.roleFile(scene, 'blue', 'aborted.txt'), scene.slots.blue.files['aborted.txt'])],
  [/(?:(blue|green)\/)?aborted\.txt は(?:作成されない|作成されず|無く)/, (scene, m) => assert.equal(a.roleFile(scene, m[1] || roleOf(scene), 'aborted.txt'), null)],
  [/(blue|green)\/aborted\.txt は 1 つだけ存在し/, (scene, m) => assert.deepEqual(fs.readdirSync(a.roleDir(scene, m[1])).filter((name) => name.startsWith('aborted')), ['aborted.txt'])],
  [/(blue|green)\/aborted\.txt (?:が公開され|が作成され|は公開済みのまま残る|は残る)/, (scene, m) => assert.ok(a.roleFile(scene, m[1], 'aborted.txt'), a.dump(scene))],
  [/(blue|green)\/outcome\.txt は stop-unconfirmed/, (scene, m) => assert.equal(a.roleFile(scene, m[1], 'outcome.txt'), 'stop-unconfirmed\n')],
  // 管理 DB の文
  [/発行された SQL が `UPDATE rapid_crosscheck_requests [^`]*` と `UPDATE parallel_runs [^`]*` の順で 1 トランザクションに含まれ、前者の更新件数が 1、後者が 0 で COMMIT されている/, (scene) => {
    const done = a.updates(scene);
    assert.deepEqual(done.map(({ target, changed }) => [target, changed]), [['rapid_crosscheck_requests', 1], ['parallel_runs', 0]]);
    assert.equal(new Set(done.map(({ tx }) => tx)).size, 1);
  }],
  [/slot_executions \/ parallel_runs \/ rapid_crosscheck_requests の UPDATE は 1 つのトランザクションで COMMIT されている/, (scene) => {
    const done = a.updates(scene);
    assert.deepEqual(done.map(({ target, changed }) => [target, changed]), [['slot_executions', 1], ['parallel_runs', 1], ['rapid_crosscheck_requests', 1]]);
    assert.equal(new Set(done.map(({ tx }) => tx)).size, 1);
  }],
  [/slot_executions の UPDATE の更新件数の合計は 1/, (scene) => assert.equal(a.updates(scene).filter(({ target }) => target === 'slot_executions').reduce((sum, { changed }) => sum + changed, 0), 1)],
  [/条件付き UPDATE\(`[^`]+`\)の更新件数が 0 で ROLLBACK され/, (scene) =>
    // 表示の後に worker が終端した 1 回だけ
    assert.deepEqual(a.updates(scene).filter(({ changed }) => changed > 0).map(({ target }) => target), ['rapid_crosscheck_requests'])],
  [/UPDATE は発行され(?:ず|ない)/, (scene) => assert.deepEqual(a.updates(scene), [])],
  [/ ?のまま\(併更新 0 件で COMMIT\)/],
  // その後の worker
  [/(?:その後 )?((?:別 worker )?(?:claim 済み )?worker-0[12] が.*?)を行っても更新件数は 0|(別 worker worker-02 が.*|claim 済み worker-01 が.*) の更新件数は 0/, (scene, m) => {
    assert.equal(workerUpdate(scene, m[1] || m[2]), 0);
  }],
  [/比較ツールは起動され(?:ない|ず)/, (scene) => assertRow(scene, 'request', '', { exit_code: 'NULL' })],
  [/同 run_id の依頼に比較結果\(stdout \/ stderr \/ exit_code\)は保存されない/, (scene) => assertRow(scene, 'request', '', { stdout: 'NULL', stderr: 'NULL', exit_code: 'NULL' })],
  // 完了通知の再送
  [/その後 green の完了通知\(`(rapid-crosscheck-runner\.sh) ([^`]+)`\)を再送しても/, (scene, m) => {
    const command = path.resolve(__dirname, '../../../../rapid-crosscheck/bin', m[1]);
    const args = m[2].replace('/var/relay-gate', scene.artifactRoot).split(' ');
    const proc = spawnSync(command, args, { encoding: 'utf8', env: a.commandEnv(scene) });
    assert.equal(proc.status, 0, proc.stderr);
  }],
  [/対象 slot の slot 実行が ABORTED のため速報比較依頼は再作成されず、rapid_crosscheck_requests の同 run_id の行は ABORTED の 1 件のまま/, (scene) =>
    assert.deepEqual(a.query(scene, 'SELECT status FROM rapid_crosscheck_requests'), ['ABORTED'])],
  // その後のリラン
  [/その後 `(background-rerun\.sh) ([^`]+)` が事前検証\(元状態 ABORTED\)を通過する/, (scene, m) => {
    const command = path.resolve(__dirname, '../../../bin', m[1]);
    // 事前検証より先に見る起動先の設定を足す。起動するのは、すぐに終わるだけのコマンド
    fs.appendFileSync(path.join(scene.configDir, 'feature-flag.env'), ['BLUE_RUNNER', 'GREEN_RUNNER', 'RAPID_CROSSCHECK_RUNNER'].map((key) => `${key}=/bin/true\n`).join(''));
    const proc = spawnSync(command, m[2].split(' '), { encoding: 'utf8', env: a.commandEnv(scene) });
    assert.match(a.log(scene, m[1]), / INFO precheck passed .* status=ABORTED$/m, proc.stderr);
  }],
  // 管理 DB の行
  [/slot_executions の同行と parallel_runs の同 run_id の status が ([A-Z]+)/, (scene, m) => {
    assertRow(scene, 'slot', roleOf(scene), { status: m[1] });
    assertRow(scene, 'run', '', { status: m[1] });
  }],
  [/slot_executions(?:\(run_id, (blue|green)\)\.status=| の同行の status が | の status [はも] | の同行が )([A-Z]+)(?:、completed_at が |, completed_at=)?(\d\S*?:\d\d:\d\d)?/, (scene, m) =>
    assertRow(scene, 'slot', m[1] || roleOf(scene), { status: m[2], completed_at: m[3] })],
  [/parallel_runs(?:\(run_id\)\.status=| の同 run_id の status [がは] | の同 run_id [がは] )([A-Z]+)/, (scene, m) => assertRow(scene, 'run', '', { status: m[1] })],
  [/rapid_crosscheck_requests(?:\(run_id\)\.status(?:=| は )| の同(?:行| run_id )の status [がは] )([A-Z]+)(?:(?: のまま)?(?: ; )?(?:で|、) ?completed_at は (NULL|\S+?:\d\d:\d\d)|(?:、completed_at が |, completed_at=)(\S+?:\d\d:\d\d))?/, (scene, m) =>
    assertRow(scene, 'request', '', { status: m[1], completed_at: m[2] || m[3] })],
  [/final_crosscheck_requests の同行の status が ([A-Z]+)/, (scene, m) => assertRow(scene, 'final', '', { status: m[1] })],
  [/status は ([A-Z]+)(?:、completed_at は (\S+?:\d\d:\d\d))? のまま/, (scene, m) =>
    assertRow(scene, roleOf(scene) === 'final-crosscheck' ? 'final' : 'request', '', { status: m[1], completed_at: m[2] })],
  [/parallel_runs も変わらない/, (scene) => assertRow(scene, 'run', '', { status: scene.runStatus })],
];

function register(cucumber, featureFiles, { sceneOf, except }) {
  facts.register(cucumber, featureFiles.map((file) => ({ file })), {
    tables: { Given: GIVEN, When: WHEN, Then: THEN },
    placeholders: ['status', 'worker_id', 'lease_until', 'started_at', 'worker_check'],
    sceneOf,
    except,
    resultOf: (scene) => scene.abort,
  });
}

module.exports = { register, STARTED, OPERATOR };
