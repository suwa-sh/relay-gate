// 見回り(hang-detector.sh)の 2 つの UC の step。tier BDD(ops/features)と UC BDD(features/uc)が、それぞれの feature で register する。
// 1 つの step に複数の前提・期待が並ぶため、文から「事実」を 1 つずつ取り出して適用する。取り出した残りに英数字の語が
// 残れば失敗にする(読み落とした前提・期待を、合格にしない)。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const p = require('./patrol-scene');
const anomaly = require('./anomaly-scene');

const RUN = '20260830T113000-JOB001-3f9a1c2e';
const RUN2 = '20260830T114000-JOB002-5e6f7a8b';
const RID = '\\d{8}T\\d{6}-JOB\\d{3}-[0-9a-f]{8}';
const UTC = '\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ';
const BASE = '(?:\\$RELAY_GATE_ARTIFACT_ROOT|/var/relay-gate)/';
const re = (source) => new RegExp(source.replace(/RID/g, RID).replace(/UTC/g, UTC).replace(/BASE/g, BASE));

// ---- 文から事実を取り出す ----

function apply(facts, scene, text, ...extra) {
  let rest = text;
  for (const [pattern, action] of facts) {
    for (let m = rest.match(pattern); m; m = rest.match(pattern)) {
      if (action) {
        action(scene, m, ...extra);
      }
      rest = `${rest.slice(0, m.index)} ; ${rest.slice(m.index + m[0].length)}`;
    }
  }
  assert.ok(!/[A-Za-z0-9]{2,}/.test(rest), `the step has parts that no rule covers: ${rest}`);
}

// 印の中身の書き方(`"X" + CR + LF` など)をバイト列にする
function contentOf(text) {
  const parts = [...text.replace(/\([^)]*\)/g, '').matchAll(/"([^"]*)"|\b(CR|LF)\b/g)];
  return parts.map(([, quoted, code]) => (code ? { CR: '\r', LF: '\n' }[code] : quoted)).join('');
}

function files(scene, runId, role, values) {
  p.slot(scene, runId || RUN, role || 'green', { files: values });
}

function exitCode(scene, runId, role, text) {
  files(scene, runId, role, { 'exitcode.txt': text === null ? null : `${text}\n` });
}

function unfinished(scene, runId, role) {
  files(scene, runId, role, { 'exitcode.txt': null, 'aborted.txt': null });
}

function withoutSpec(scene, runId) {
  p.slot(scene, runId, 'green', { spec: false, started: '2026-08-30T11:30:05Z' });
}

function notifyStub(scene, exit) {
  const stub = path.join(scene.root, 'notify.sh');
  fs.writeFileSync(stub, `#!/bin/sh\necho call >>'${scene.root}/notify-calls'\ncat >>'${scene.root}/notify-input'\nexit ${exit}\n`, { mode: 0o755 });
  scene.envExtra.push(`NOTIFY_COMMAND=${stub}`);
}

function readNotify(scene, name) {
  const file = path.join(scene.root, name);
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8').split('\n').slice(0, -1) : [];
}

// foreground の run。receiver / running は true … ロックのファイルがあって外れている、'held' … 保持、false … ファイルが無い
function foreground(scene, runId, { receiver = true, running = true, received = true, blue = {} } = {}) {
  const slot = p.slot(scene, runId, 'blue', { mode: 'foreground', limit: 0, files: { 'exitcode.txt': '0\n', ...blue } });
  slot.mode = 'foreground';
  const run = scene.runs[runId];
  run.files['receiver.lock'] = receiver ? '' : null;
  run.files['running.lock'] = running ? 'blue\n' : null;
  run.files['received.txt'] = received ? '0\n' : null;
  for (const [name, state] of [['receiver.lock', receiver], ['running.lock', running]]) {
    if (state === 'held') {
      const before = scene.beforePatrol;
      scene.beforePatrol = () => {
        if (before) {
          before();
        }
        anomaly.holdLock(scene, path.join(anomaly.runDir(scene, runId), name));
      };
    }
  }
}

const FOREGROUND_STATES = {
  'receiver.lock のファイルがあって外れており、received.txt が無い': { received: false },
  'receiver.lock は保持され、running.lock のファイルがあって外れており、exitcode.txt も aborted.txt も無い': {
    receiver: 'held', received: false, blue: { 'exitcode.txt': null },
  },
  'outcome.txt が result-unknown': { blue: { 'outcome.txt': 'result-unknown\n', 'exitcode.txt': '6\n' } },
  'outcome.txt が stop-unconfirmed': { blue: { 'outcome.txt': 'stop-unconfirmed\n', 'exitcode.txt': '6\n' } },
};

const GIVEN = [
  // 設定
  [/feature flag 設定に/, null],
  [/RAPID_CROSSCHECK_MODE=(off|background|foreground)/, (s, m) => { s.mode = m[1]; }],
  [/と "LEGACY_FLAG=1" と "FINAL_CROSSCHECK_MODE=on"/, (s) => { s.flagExtra = ['LEGACY_FLAG=1', 'FINAL_CROSSCHECK_MODE=on']; }],
  [/(?:RELAY_GATE_CONFIG_DIR=)?(?:\/etc\/relay-gate)?(?: の |\/)?hang-detector\.env の内容が ((?:"[^"]*"(?:、| \/ )?)+) の \d+ 行/, (s, m) => {
    s.envLines = [...m[1].matchAll(/"([^"]*)"/g)].map((line) => line[1]);
  }],
  [/(?:RELAY_GATE_CONFIG_DIR=\/etc\/relay-gate の )?hang-detector\.env に HANG_DB_CONN_REF が無[いく]/, (s) => { s.connRef = false; }],
  [/(?:hang-detector\.env に )?((?:RAPID_HANG_DETECT_LIMIT_MINUTES|HANG_SCAN_WINDOW_HOURS)=\S+) がある/, (s, m) => { s.envExtra.push(m[1]); }],
  [/hang-detector\.env に NOTIFY_COMMAND=<標準入力を記録するスタブ> があり、新たに知らせる異常が 2 件ある/, (s) => {
    notifyStub(s, 0);
    unfinished(s, RUN);
    unfinished(s, RUN2, 'blue');
  }],
  [/hang-detector\.env に NOTIFY_COMMAND=<終了コード 1 のスタブ> があり、新たに知らせる異常がハング疑い 1 件である/, (s) => {
    notifyStub(s, 1);
    unfinished(s, RUN);
  }],
  [/blue\(foreground\)の受け取り手が消えた実行が 1 件あり、hang-detector\.env の NOTIFY_COMMAND は終了コード 1 を返す/, (s) => {
    foreground(s, RUN, { received: false });
    notifyStub(s, 1);
  }],

  // 管理 DB
  [/ハング検知定期ジョブ設定\(hang-detector\.env\)の HANG_DB_CONN_REF=relaygate-db が解決できない接続先を指す/, (s) => { s.dbStopped = true; }],
  [/(?:HANG_DB_CONN_REF=)?(?:relaygate-db|管理 DB) (?:の接続先)?に接続できない|relaygate-db の接続先に接続できない/, (s) => { s.dbStopped = true; }],
  [/HANG_DB_CONN_REF=relaygate-db の接続先に接続できない/, (s) => { s.dbStopped = true; }],
  [/hang-detector\.env の HANG_DB_CONN_REF=relaygate-db である/, null],
  [/relaygate-db に接続でき、(?:monitor_records に該当の行が無い|走査する速報比較依頼が無い)/, null],
  [/管理 DB には接続できるが、monitor_records の SELECT が管理 DB のエラーで失敗する/, (s) => { p.dropTable(s, 'monitor_records'); }],
  [/管理 DB が存在しない/, null],
  [re('monitor_records に run_id=(RID) role=(\\S+) monitor_status=(\\S+)(?: alerted_at=(\\S+))? の行があ[るり]'), (s, m) => {
    p.addMonitorRecord(s, m[1], m[2], m[3], m[4]);
  }],
  [re('monitor_records に (?:run_id=RID role=green|2 つの run) の行が無い|monitor_records に該当行が無く'), null],
  [/green の監視記録は COMPLETED で終端している/, (s) => {
    exitCode(s, RUN, 'green', '0');
    p.addMonitorRecord(s, RUN, 'green', 'COMPLETED');
  }],
  [/印 management-db がある/, (s) => {
    s.mode = 'background';
    p.mark(s, 'management-db', 'NOTIFIED\n');
  }],

  // 印と置き場
  [re('(?:BASE)?hang-detector-notified/(RID\\.\\w+) がディレクトリ'), (s, m) => { fs.mkdirSync(p.markPath(s, m[1]), { recursive: true }); }],
  [re('(?:BASE)?hang-detector-notified/(RID)\\.blue と hang-detector-notified/RID\\.green の内容がどちらも空'), (s, m) => {
    p.mark(s, `${m[1]}.blue`, '');
    p.mark(s, `${m[1]}.green`, '');
  }],
  [re('(?:BASE)?hang-detector-notified/(RID\\.\\w+) の内容が ?(?:空|0 バイト\\(空のファイル\\))'), (s, m) => { p.mark(s, m[1], ''); }],
  [re('(?:BASE)?hang-detector-notified/(RID\\.\\w+) の(?:中身|内容)が ("[^"]*"(?:\\([^)]*\\)| \\+ (?:CR|LF|"[^"]*"))*(?:\\([^)]*\\))?)'), (s, m) => {
    p.mark(s, m[1], contentOf(m[2]));
  }],
  [re('hang-detector-notified/ に (RID\\.green\\.tmp)\\(中身 "HANG_SUSPECTED_NOTIFIED"\\)だけがあり'), (s, m) => { p.mark(s, m[1], 'HANG_SUSPECTED_NOTIFIED'); }],
  [re('BASEhang-detector-notified/(RID\\.\\w+) は hang-detector\\.sh のプロセスユーザーが読めない\\([^)]*\\)'), (s, m) => {
    p.mark(s, m[1], 'COMPLETED\n');
    p.lock(s, p.markPath(s, m[1]), 0o000);
  }],
  [re('(?:BASE)?hang-detector-notified/(?:RID\\.green| に RID の印)? が無[いく]|(?:BASE)?hang-detector-notified/ に RID の印が無[いく]'), null],
  [/置き場に書き込めない/, (s) => { p.lock(s, path.dirname(p.markPath(s, 'x')), 0o555); }],
  [re('BASEhang-detector-notified/ が hang-detector\\.sh のプロセスユーザーから読めない'), (s) => { p.lock(s, path.dirname(p.markPath(s, 'x')), 0o000); }],
  [re('BASEfacade/ が hang-detector\\.sh のプロセスユーザーから列挙できない'), (s) => { p.lock(s, path.join(s.artifactRoot, 'facade'), 0o000); }],
  [/\$RELAY_GATE_ARTIFACT_ROOT に hang-detector\.sh のプロセスユーザーの検索権限が無い/, (s) => { p.lock(s, s.artifactRoot, 0o600); }],
  [/RELAY_GATE_ARTIFACT_ROOT=\/var\/relay-gate が通常のファイル/, (s) => {
    fs.rmSync(s.artifactRoot, { recursive: true });
    fs.writeFileSync(s.artifactRoot, '');
  }],
  [re('BASEhang-detector-notified/ と BASEhousekeep-pending/(RID)/green/started-at\\.txt がある'), (s, m) => {
    fs.mkdirSync(path.dirname(p.markPath(s, 'x')), { recursive: true });
    anomaly.write(path.join(s.artifactRoot, 'housekeep-pending', m[1], 'green/started-at.txt'), '2026-08-01T02:00:05Z\n');
  }],

  // run
  [/走査する run が 1 つも無い/, null],
  [re('BASEfacade/ 直下に (RID)\\(green/started-at\\.txt と execution-spec\\.json あり\\)、(RID\\.tmp)、work と名付けたディレクトリ'), (s, m) => {
    unfinished(s, m[1]);
    for (const name of [m[2], 'work']) {
      anomaly.write(path.join(s.artifactRoot, 'facade', name, 'green/started-at.txt'), '2026-08-30T11:30:05Z\n');
    }
  }],
  [re('(?:と、)?(?:facade/)?(RID)/? ?に(?:は)? green/started-at\\.txt(?:\\(中身 UTC\\))? ?があり execution-spec\\.json が無[いく]'), (s, m) => { withoutSpec(s, m[1]); }],
  [re('facade/(RID)/(?:green/started-at\\.txt があり execution-spec\\.json が無い|execution-spec\\.json が無く green/started-at\\.txt がある)'), (s, m) => {
    withoutSpec(s, m[1]);
  }],
  [re('(?:と、)?facade/(RID)/ には green/started-at\\.txt があり execution-spec\\.json が無[いく]'), (s, m) => { withoutSpec(s, m[1]); }],
  [re('facade/(RID)/green/started-at\\.txt (?:の中身)?が (UTC) で exitcode\\.txt が無[いく](?:\\((exitcode\\.txt\\.tmp) は存在する\\))?'), (s, m) => {
    p.slot(s, m[1], 'green', { started: m[2], files: m[3] ? { [m[3]]: '0\n' } : {} });
  }],
  [re('facade/(RID)/(?: の green は |green/)started-at\\.txt が (UTC) で exitcode\\.txt も aborted\\.txt も無[いく](?:\\(上限 60 分\\))?'), (s, m) => {
    p.slot(s, m[1], 'green', { started: m[2] });
  }],
  [re('(?:成果物 )?(?:facade/(RID)/)?execution-spec\\.json に job_id=JOB\\d+ slots\\.green\\.mode=background slots\\.green\\.hang_detect_limit_minutes=60 があ[るり]'), (s, m) => {
    p.slot(s, m[1] || Object.keys(s.runs)[0] || RUN, 'green');
  }],
  [re('(RID) の blue と green\\(どちらも background、上限 60 分、started-at\\.txt が UTC\\)がともに exitcode\\.txt も aborted\\.txt も無く'), (s, m) => {
    unfinished(s, m[1], 'green');
    unfinished(s, m[1], 'blue');
  }],
  [re('(RID) の green と (RID) の blue に exitcode\\.txt も aborted\\.txt も無く'), (s, m) => {
    unfinished(s, m[1]);
    unfinished(s, m[2], 'blue');
  }],
  [re('(RID) の blue は background で started-at\\.txt が UTC、blue/exitcode\\.txt の中身が 0 である'), (s, m) => { exitCode(s, m[1], 'blue', '0'); }],
  [re('(RID) の (blue|green)/exitcode\\.txt の中身が (\\d+)'), (s, m) => { exitCode(s, m[1], m[2], m[3]); }],
  [re('(?:RAPID_CROSSCHECK_MODE=\\w+ で、)?(?:(RID) の )?green に exitcode\\.txt が無(?:いままで(?:ある)?|[いく])'), (s, m) => { unfinished(s, m[1]); }],
  [/green に exitcode\.txt も aborted\.txt も無[いく]/, (s) => { unfinished(s); }],
  [/green\/started-at\.txt の中身が "yesterday" である/, (s) => { files(s, RUN, 'green', { 'started-at.txt': 'yesterday\n' }); }],
  [re('green/started-at\\.txt (?:の中身)?が UTC(?:、|(?= で))'), (s) => { files(s, RUN, 'green', {}); }],
  [/green\/exitcode\.txt は無く green\/aborted\.txt があり|green\/exitcode\.txt が無く green\/aborted\.txt ?(?:\(中身 [^)]*\))?があ[るり]/, (s) => {
    files(s, RUN, 'green', { 'aborted.txt': '2026-08-30T12:40:00Z\n', 'exitcode.txt': null });
  }],
  [/green\/exitcode\.txt が無く green\/aborted\.txt\.tmp だけがあり/, (s) => { files(s, RUN, 'green', { 'aborted.txt.tmp': '2026-08-30T12:40:00Z\n' }); }],
  [/green\/aborted\.txt があり、その後に実装が終了して/, (s) => { files(s, RUN, 'green', { 'aborted.txt': '2026-08-30T12:40:00Z\n' }); }],
  [/(?:同じ run の |その後 )?green\/exitcode\.txt の中身が (?:"(\w+)"|(\d+))(?: になり| になった| である)?/, (s, m) => { exitCode(s, RUN, 'green', m[1] || m[2]); }],
  [/同じ run の green\/exitcode\.txt が無く|exitcode\.txt が無く、/, (s) => { unfinished(s); }],
  [/同じ run で/, (s) => { unfinished(s); }],
  [re('(?:(?:facade/)?(RID)/? の )?green の判定が (?:HANG_SUSPECTED|MONITORING)(?:\\([^)]*\\))?(?: である| になる成果物がある)?'), (s, m) => {
    unfinished(s, m[1]);
    if (m[0].includes('MONITORING')) {
      s.now = '2026-08-30T12:00:00Z';
    }
  }],
  [/前のシナリオの後、判定が引き続き HANG_SUSPECTED である/, (s) => {
    unfinished(s);
    p.patrol(s);
  }],
  [re('BASEfacade/RID/ 配下の全パスと各ファイルの内容を控えてある\\([^)]*\\)'), (s) => {
    const before = s.beforePatrol;
    s.beforePatrol = () => {
      if (before) {
        before();
      }
      s.kept = runFiles(s);
    };
  }],

  // foreground と検証側
  [re('facade/(RID)/ の foreground が (.+) である'), (s, m) => {
    assert.ok(FOREGROUND_STATES[m[2]], m[2]);
    foreground(s, m[1], FOREGROUND_STATES[m[2]]);
  }],
  [re('facade/(RID)/ の foreground は exitcode\\.txt が 0 で、receiver\\.lock も running\\.lock も received\\.txt も無い'), (s, m) => {
    foreground(s, m[1], { receiver: false, running: false, received: false });
  }],
  [/foreground の started-at\.txt から FOREGROUND_START_LIMIT_SEC \+ 300 秒を過ぎ、green\/skipped\.txt が (.+) である/, (s, m) => {
    foreground(s, RUN);
    p.slot(s, RUN, 'green', { files: { 'started-at.txt': null, 'skipped.txt': m[1].startsWith('無い') ? null : `${m[1]}\n` } });
  }],
  [/green\(background\)の outcome\.txt が stop-unconfirmed、exitcode\.txt が 6 である/, (s) => {
    files(s, RUN, 'green', { 'outcome.txt': 'stop-unconfirmed\n', 'exitcode.txt': '6\n' });
  }],
  [/blue\(foreground\)が途中で消えており、印が無い|その後 foreground の blue が途中で消え、running\.lock が外れ、exitcode\.txt も aborted\.txt も無い/, (s) => {
    foreground(s, RUN, { blue: { 'exitcode.txt': null } });
  }],
  [/起動スクリプトが作った run ディレクトリに received\.txt があり、どの role にも started-at\.txt が無く、running\.lock は外れている/, (s) => {
    foreground(s, RUN, { blue: { 'exitcode.txt': null, 'started-at.txt': null } });
  }],

  [re('RELAY_GATE_NOW=(UTC)(?:\\([^)]*\\))?'), (s, m) => { s.now = m[1]; }],
  [/\((?:run は走査の窓の内側|上限以内)\)/, null],
];

function runFiles(scene) {
  const found = {};
  const walk = (dir) => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const file = path.join(dir, entry.name);
      found[file] = entry.isDirectory() ? null : fs.readFileSync(file, 'utf8');
      if (entry.isDirectory()) {
        walk(file);
      }
    }
  };
  walk(path.join(scene.artifactRoot, 'facade'));
  return found;
}

const WHEN = [
  [/置き場に書き込めるようになり/, (s) => { p.unlock(s); }],
  [/管理 DB が回復し/, (s) => { s.dbStopped = false; }],
  [/hang-detector\.env の HANG_SCAN_WINDOW_HOURS が既定の 72 のまま/, null],
  [re('RELAY_GATE_NOW=(UTC)(?:\\([^)]*\\))? ?で'), (s, m) => { s.now = m[1]; }],
  [/管理 DB につながる回の `hang-detector\.sh` を実行し、次に管理 DB を止めてもう一度実行する/, (s) => {
    p.patrol(s);
    s.markAfterFirst = p.readMark(s, 'management-db');
    s.dbStopped = true;
    p.patrol(s);
  }],
  [/2 回目の見回りとしてジョブスケジューラが hang-detector\.sh を起動する/, (s) => { p.patrol(s); }],
  [/`?hang-detector\.sh( --\w+)?`? を ?(2 回)?(?:再)?(?:起動|実行)する/, (s, m) => {
    for (let i = 0; i < (m[2] ? 2 : 1); i += 1) {
      p.patrol(s, m[1] ? [m[1].trim()] : []);
    }
  }],
];

// ---- 期待 ----

const starts = (scene, start) => scene.patrol.lines.filter((line) => line.startsWith(start));

function shown(text) {
  return text.replace(/\$RELAY_GATE_ARTIFACT_ROOT/g, '/var/relay-gate');
}

function assertLines(scene, expected) {
  assert.deepEqual(scene.patrol.lines, expected.map(shown), p.dump(scene));
}

function assertAlerts(scene, kinds) {
  assert.deepEqual(scene.patrol.alerts.map((line) => line.match(/kind=(\S+)/)[1]), kinds, p.dump(scene));
}

function assertNoLine(scene, ...prefixes) {
  for (const prefix of prefixes) {
    assert.deepEqual(starts(scene, prefix), [], p.dump(scene));
  }
}

function assertJudgement(scene, runId, role, judgement, rest = '') {
  const lines = p.log(scene).split('\n').concat(scene.patrol.lines).filter((line) => line.includes(`judged run_id=${runId} role=${role} `));
  assert.ok(lines.length > 0 && lines[lines.length - 1].includes(`judgement=${judgement}${rest}`), `${judgement}\n${p.log(scene)}\n${p.dump(scene)}`);
}

// 詳しい出力でないと残らない判定(COMPLETED)は、同じ状態をもう一度見て確かめる(印も結果も変わらない)
function assertCompleted(scene, runId = RUN) {
  const { status } = scene.patrol;
  p.patrol(scene, ['--verbose']);
  assert.equal(scene.patrol.status, status);
  assertJudgement(scene, runId, 'green', 'COMPLETED');
}

function assertNoTmp(scene) {
  assert.deepEqual(p.markNames(scene).filter((name) => name.endsWith('.tmp')), []);
}

// 引用した行の並びを取り出す
const QUOTED = /"([^"]*)"/g;
const quoted = (text) => [...text.matchAll(QUOTED)].map((m) => m[1]);

const THEN = [
  // 行の並びの全体
  [/stderr は次の 3 行(?:で、|が)この順に出る(?:\([^)]*\))?/, (s, m, table) => { assertLines(s, table); }],
  [/stderr の "alert:" で始まる行は次の 2 行で、この順に出る/, (s, m, table) => { assert.deepEqual(s.patrol.alerts, table, p.dump(s)); }],
  [/stderr は "([^"]*)" と、?"([^"]*)" で始まる 1 行の 2 行がこの順に出る|stderr は "([^"]*)" で始まる行と、"([^"]*)" で始まる行がこの順に出る/, (s, m) => {
    const [first, second] = m.slice(1).filter((x) => x !== undefined);
    assert.equal(s.patrol.lines.length, 2, p.dump(s));
    assert.ok(s.patrol.lines[0].startsWith(first) && s.patrol.lines[1].startsWith(second), p.dump(s));
  }],
  [/stderr は "([^"]*path: )\.\.\." と "([^"]*path: )\.\.\." の 2 行がこの順に出て/, (s, m) => {
    assert.deepEqual(s.patrol.lines.map((line) => line.replace(/path: .*/, 'path: ')), [m[1], m[2]], p.dump(s));
  }],
  [/stderr は ("[^"]*"(?:(?: と | \/ )"[^"]*")*) の \d 行(?:だけである|だけで|で|がこの順に出て|がこの順に出る)/, (s, m) => { assertLines(s, quoted(m[1])); }],
  [/stderr は 0 行である/, (s) => { assertLines(s, []); }],
  [/stdout は 0 行/, null],

  // alert 行
  [/kind=management-db-unavailable と、JOB001 の green の kind=hang-suspected の 2 行で、どちらも level=warning である/, (s) => {
    assertAlerts(s, ['management-db-unavailable', 'hang-suspected']);
    assert.match(s.patrol.alerts[1], new RegExp(`level=warning .*run_id=${RUN} role=green`));
    assert.match(s.patrol.alerts[0], /level=warning/);
  }],
  [/stderr の "alert:" で始まる行は(?: kind=management-db-unavailable の 1 行だけで|、)/, (s, m) => {
    if (m[0].includes('だけ')) {
      assertAlerts(s, ['management-db-unavailable']);
    }
  }],
  [/stderr に kind=management-db-unavailable の "alert:" 行が 1 行出て、ファイルで分かる異常の判定は続き/, (s) => {
    assertAlerts(s, ['management-db-unavailable']);
    assert.match(p.log(s), /INFO scan finished targets=/);
  }],
  [/stderr に "warn: execution-spec missing" と "info: judged" で始まる行、kind=management-db-unavailable と kind=hang-suspected の "alert:" 行が出る/, (s) => {
    assert.ok(starts(s, 'warn: execution-spec missing').length === 1 && starts(s, 'info: judged').length === 1, p.dump(s));
    assertAlerts(s, ['management-db-unavailable', 'hang-suspected']);
  }],
  [/1 回目だけ "([^"]*)" で始まり "([^"]*)" で終わる行が 1 行出る/, (s, m) => {
    const found = s.patrols.slice(-2).map((r) => r.alerts.filter((line) => line.startsWith(m[1]) && line.endsWith(m[2])).length);
    assert.deepEqual(found, [1, 0], p.dump(s));
  }],
  [/1 回目だけ kind=run-vanished の行が出て、hang-detector-notified\/<run_id>\.foreground\.run-vanished の内容は "NOTIFIED" \+ LF である/, (s) => {
    assert.deepEqual(s.patrols.map((r) => r.alerts.filter((line) => line.includes('kind=run-vanished')).length), [1, 0], p.dump(s));
    assert.equal(p.readMark(s, `${RUN}.foreground.run-vanished`), 'NOTIFIED\n');
  }],
  [/1 回目に印 management-db は消え、2 回目に kind=management-db-unavailable の行が 1 行出る/, (s) => {
    assert.equal(s.markAfterFirst, null);
    assertAlerts(s, ['management-db-unavailable']);
  }],
  [/kind=verification-not-started の alert 行は (\d) 行である/, (s, m) => {
    assertAlerts(s, Array(Number(m[1])).fill('verification-not-started'));
  }],
  [/kind=run-vanished の行は出ない/, (s) => { assertAlerts(s, []); }],
  [/印が無いものとして扱い/, null],
  [/stderr に "([^"]*)" で始まる行が 1 行出(?:て|る)/, (s, m) => { assert.equal(starts(s, m[1]).length, 1, p.dump(s)); }],
  [/stderr に "([^"]*)" で始まる行が出(?:て|る)(?:\([^)]*\))?/, (s, m) => { assert.ok(starts(s, m[1]).length > 0, p.dump(s)); }],
  [/stderr に ("[^"]*"(?: \/ "[^"]*")*) で始まる行は(?: 1 行も)?出(?:ない|ず)(?:\([^)]*\))?/, (s, m) => { assertNoLine(s, ...quoted(m[1])); }],
  [/(?:、|だけで、)((?:"[^"]*"(?: \/ )?)+) で始まる行は出(?:ない|ず)/, (s, m) => { assertNoLine(s, ...quoted(m[1])); }],
  [/stderr に "([^"]*)" と "([^"]*)" が出る/, (s, m) => { assert.ok(s.patrol.lines.includes(m[1]) && s.patrol.lines.includes(m[2]), p.dump(s)); }],
  [/stderr に "([^"]*)" が出て、続けて "([^"]*)" が出て/, (s, m) => {
    const index = s.patrol.lines.indexOf(m[1]);
    assert.ok(index >= 0 && s.patrol.lines[index + 1] === m[2], p.dump(s));
  }],
  [/stderr に "([^"]*)" を含む行が出(?:て|る)/, (s, m) => { assert.ok(s.patrol.lines.some((line) => line.includes(m[1])), p.dump(s)); }],
  [/stderr に "([^"]*)" (?:が(?: 1 行|再び)?出(?:て|る)|を出し)/, (s, m) => {
    assert.equal(s.patrol.lines.filter((line) => line === shown(m[1])).length, 1, p.dump(s));
  }],
  [/(?:通知済みのため )?alert 行は出ず/, (s) => { assertAlerts(s, []); }],
  [/stderr の "info: judged" で始まる行は run_id=(\S+) の行だけである/, (s, m) => {
    const judged = starts(s, 'info: judged');
    assert.ok(judged.length > 0 && judged.every((line) => line.includes(`run_id=${m[1]} `)), p.dump(s));
  }],
  [/(\S+?\.tmp)・work・hang-detector-notified・housekeep-pending・(\S+) について warn 行も info 行も出ない/, (s, m) => {
    for (const name of [m[1], 'work', 'housekeep-pending', m[2]]) {
      assert.ok(!s.patrol.stderr.includes(name), p.dump(s));
    }
  }],

  // 判定と実行ログ
  [re('run_id=(RID) role=green の判定は (\\w+)、elapsed_minutes=(\\d+)、hang_detect_limit_minutes=(\\d+) である'), (s, m) => {
    assertJudgement(s, m[1], 'green', m[2], ` elapsed_minutes=${m[3]} limit_minutes=${m[4]}`);
  }],
  [/判定は (\w+)、elapsed_minutes=(\d+)、hang_detect_limit_minutes=(\d+) で/, (s, m) => {
    assertJudgement(s, RUN, 'green', m[1], ` elapsed_minutes=${m[2]} limit_minutes=${m[3]}`);
  }],
  [/管理 DB への接続は行われず、green の判定は成果物ファイルだけから MONITORING elapsed_minutes=29 になる/, (s) => {
    assertJudgement(s, RUN, 'green', 'MONITORING', ' elapsed_minutes=29');
    assertNoDb(s);
  }],
  [/管理 DB に接続せず、green の判定は成果物ファイルだけから COMPLETED\(中止済み\)になり/, (s) => {
    assertCompleted(s);
    assertNoDb(s);
  }],
  [/管理 DB には接続しない/, (s) => { assertNoDb(s); }],
  [/slot 実行の状態は FAILED と導出され/, null],
  [/判定は (EXEC_ERROR|HANG_SUSPECTED) で(?:ある|\([^)]*\))?/, (s, m) => { assertJudgement(s, RUN, 'green', m[1]); }],
  [/実行ログに "([^"]*)" (?:が残る|が残り|を残し)/, (s, m) => { assert.ok(p.log(s).split('\n').some((line) => line.endsWith(` ${m[1]}`)), p.log(s)); }],
  [/実行ログに "([^"]*)" を含む行が残る/, (s, m) => { assert.ok(p.log(s).includes(m[1]), p.log(s)); }],
  [/この role は判定せず/, (s) => { assert.ok(!p.log(s).includes('judged run_id'), p.log(s)); }],
  [/他の ?(?:対象|run) ?の判定は継続(?:し、ほかに新たな異常が無ければ|する)/, (s) => { assert.match(p.log(s), /INFO scan finished targets=/); }],
  [/この run の判定・alert 行・監視記録は無い/, (s) => {
    assertAlerts(s, []);
    assert.ok(!p.log(s).includes('judged run_id'), p.log(s));
  }],
  [/走査は行われない/, (s) => {
    assert.ok(!fs.existsSync(path.join(s.artifactRoot, 'hang-detector-last-run.txt')));
    assert.ok(!p.log(s).includes('scan'), p.log(s));
  }],
  // off では管理 DB につながない(assertNoDb)
  [/monitor_records に該当 run_id の行は作られない/, (s) => { assertNoDb(s); }],
  [/slot_executions は SELECT されない\([^)]*\)/, (s) => {
    // 表が無くても、同じ判定で終わる
    p.dropTable(s, 'slot_executions');
    assertCompleted(s);
    assertAlerts(s, []);
  }],
  [/monitor_records の該当行は monitor_status=(\S+) alerted_at=(\S+) のままである/, (s, m) => {
    assert.deepEqual(p.monitorRecords(s, RUN), [`green|${m[1]}|${m[2]}`]);
  }],

  // 印
  [re('BASEhang-detector-notified/ が作られ、(RID\\.green) の中身は "(\\w+)" \\+ LF で、RID\\.green\\.tmp は残っていない'), (s, m) => {
    assert.equal(p.readMark(s, m[1]), `${m[2]}\n`);
    assertNoTmp(s);
  }],
  [re('(RID\\.green) の中身は "(\\w+)" \\+ LF に、(RID\\.blue) の中身は "(\\w+)" \\+ LF に書き直され'), (s, m) => {
    assert.equal(p.readMark(s, m[1]), `${m[2]}\n`);
    assert.equal(p.readMark(s, m[3]), `${m[4]}\n`);
  }],
  [re('BASEhang-detector-notified/(RID\\.green) (?:があり、中身は|の中身は) "(\\w+)" \\+ LF (?:の 1 行)?である'), (s, m) => {
    assert.equal(p.readMark(s, m[1]), `${m[2]}\n`);
  }],
  [/印の中身は "(\w+)" \+ LF (?:になり|になる|のままである)/, (s, m) => { assert.equal(p.readMark(s, `${RUN}.green`), `${m[1]}\n`); }],
  [/印の中身は "(\w+)"\(LF なし\)のまま変わらない/, (s, m) => { assert.equal(p.readMark(s, `${RUN}.green`), m[1]); }],
  [/印の内容は変わらない(?:\([^)]*\))?/, (s) => { assert.deepEqual(marks(s), s.marksBefore); }],
  [re('hang-detector-notified/(RID\\.green) は作られず'), (s, m) => { assert.equal(p.readMark(s, m[1]), null); }],
  [re('(RID\\.green) はディレクトリのままで中に新しいファイルは作られず'), (s, m) => { assert.deepEqual(fs.readdirSync(p.markPath(s, m[1])), []); }],
  [re('(?:(?:BASE)?hang-detector-notified/ に )?"\\.tmp" で終わるファイルは残っていない'), (s) => { assertNoTmp(s); }],
  [re('facade/RID/ 配下のパスの集合と各ファイルの内容は控えと一致する\\([^)]*\\)'), (s) => { assert.deepEqual(runFiles(s), s.kept); }],

  // 通知コマンド
  [/通知コマンドは 1 回起動され、その標準入力に同じ alert 行が渡る/, (s) => {
    assert.equal(readNotify(s, 'notify-calls').length, 1);
    assert.deepEqual(readNotify(s, 'notify-input').map((line) => line), s.patrol.alerts);
  }],
  [/スタブは 1 回だけ起動され、標準入力に "alert:" で始まる 2 行がある/, (s) => {
    assert.equal(readNotify(s, 'notify-calls').length, 1);
    assert.deepEqual(readNotify(s, 'notify-input'), s.patrols[0].alerts);
    assert.equal(s.patrols[0].alerts.length, 2);
  }],

  // 続けて見る
  [/5 分後にもう一度起動すると、管理 DB が停止したままでも "alert:" で始まる行は出ない/, (s) => {
    s.now = '2026-08-30T12:50:00Z';
    p.patrol(s);
    assertAlerts(s, []);
  }],
  [/終了コード (\d) で終了し、list-anomalies\.sh の出力に (\d) 件が載る/, (s, m) => {
    assert.equal(s.patrol.status, Number(m[1]));
    assert.equal(anomaly.list(s).rows.length, Number(m[2]), anomaly.dump(s));
  }],
  [/hang-detector\.env に BACKGROUND_ALERT_EXIT_CODE=3 がある環境で同じことを行うと、終了コード 3 で終了する/, (s) => {
    fs.rmSync(path.dirname(p.markPath(s, 'x')), { recursive: true });
    s.envExtra.push('BACKGROUND_ALERT_EXIT_CODE=3');
    p.patrol(s);
    assert.equal(s.patrol.status, 3, p.dump(s));
  }],
  [/BACKGROUND_ALERT_EXIT_CODE が無いので/, null],
  [/終了コード (\d) で(?:終了する|終了し)?/, (s, m) => { assert.equal(s.patrol.status, Number(m[1]), p.dump(s)); }],
];

// 管理 DB の停止も接続も記録に無い(off では psql を起動しない。PATH の先頭の代わりが呼ばれていない)
function assertNoDb(scene) {
  assert.ok(!fs.existsSync(path.join(scene.root, 'psql-called')));
}

function installNoPsql(scene) {
  anomaly.write(path.join(scene.binDir, 'psql'), `#!/bin/sh\n: >'${scene.root}/psql-called'\nexit 2\n`);
  fs.chmodSync(path.join(scene.binDir, 'psql'), 0o755);
}

function marks(scene) {
  return p.markNames(scene).map((name) => [name, fs.statSync(p.markPath(scene, name)).isDirectory() ? null : p.readMark(scene, name)]);
}

// ---- 登録 ----

// feature の step の文のうち、ほかの step 定義が受け持たないもの(except が false のもの)を登録する。
// defaults: true の feature は、共通の前提(2 つの run が正常終了している)を置いてから始める。sceneOf は World から scene を返す
function register(cucumber, featureFiles, { sceneOf, except = () => false }) {
  const seen = new Set();
  const tables = { Given: GIVEN, When: WHEN, Then: THEN };
  for (const { file, defaults } of featureFiles) {
    let keyword = 'Given';
    const lines = fs.readFileSync(file, 'utf8').split('\n');
    for (const [index, line] of lines.entries()) {
      const m = line.match(/^ +(Given|When|Then|And) (.*)$/);
      if (!m) {
        continue;
      }
      keyword = m[1] === 'And' ? keyword : m[1];
      const text = m[2];
      if (seen.has(text) || except(text)) {
        continue;
      }
      seen.add(text);
      const pattern = text.split(/<(?:line|key|value|content|状態|kind|内容|行数)>/).map((part) => part.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&')).join('.*');
      const facts = tables[keyword];
      const run = (world, rows) => {
        const scene = sceneOf(world);
        prepare(scene, facts, defaults);
        apply(facts, scene, world.stepText, rows);
        // 終了コードだけを見る step は、ほかの UC の step 定義と共有する
        world.result = scene.patrol;
      };
      // 表がある step だけ、引数を 1 つ受け取る(cucumber は引数の数を確かめる)
      const body = /^ +\|/.test(lines[index + 1] || '')
        ? function (table) { run(this, table.raw().map((row) => row[0]).filter((row) => row !== '行')); }
        : function () { run(this); };
      cucumber[keyword](new RegExp(`^${pattern}$`), { timeout: 60000 }, body);
    }
  }
}

function prepare(scene, facts, defaults) {
  if (facts === GIVEN && defaults && !scene.defaulted) {
    scene.defaulted = true;
    exitCode(scene, RUN, 'green', '0');
    exitCode(scene, RUN2, 'blue', '0');
  }
  if (facts === WHEN) {
    if (scene.mode === 'off') {
      installNoPsql(scene);
    }
    scene.marksBefore = scene.marksBefore || marks(scene);
  }
}

module.exports = { RUN, RUN2, register, foreground, files, exitCode, assertAlerts };
