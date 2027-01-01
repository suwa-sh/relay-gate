// tier BDD(③)step definition。tier-facade / uc_id=f0147a84 / branch_slug=relay-foreground-slot-result。
// source: docs/specs/latest/実装切替業務/実装切替ジョブ実行フロー/foreground slot の結果をジョブスケジューラへ中継する/tier-facade.md#ティア完了条件(BDD)
// step 文言は feature から転写したリテラルを正規表現で完全一致させる(先行機能の step ファイルと同じ方式)。
// このファイルが定義するのは、他の機能の step ファイルに定義の無い step だけ(同じ文言を再定義すると ambiguous になる)。
// 既存 step の再利用: 「`facade.sh JOB001` を実行する」(select-slot-mode-and-launch-runners.steps.js。World の this.result と、
// 生のバイト列 this.resultRaw を残す)。feature-flag.env・管理 DB・facade.sh の起動は、同じファイルの補助を使う。
// World と Before / After は configure-feature-flags.steps.js のものを使う。このファイルの After は、管理 DB を途中で止めた Scenario でだけ働く。
// I/O 境界は実体で検証する: facade.sh は実プロセス、runner は一時ディレクトリの実スクリプトのスタブ、管理 DB は一時 PostgreSQL。
// 読み替え(docs/impl/latest/f0147a84/issues/20261219_154000_cross-uc-scenarios.md の 3. と 5.):
//   - 「0x00 と 0xFF を含む 1 MB のデータ」は、全 256 種のバイト値を 1 回ずつ並べた 256 バイトにする(MB 級の入力は作らない)
//   - 「中継後に管理 DB が停止している」は、foreground のスタブ runner が 3 ファイルを書く前に一時 PostgreSQL を止める形にする
//     (facade が foreground の待機に入った合図(実行ログの waiting foreground)を待ってから止める。起動前の INSERT と RUNNING への更新は済んでいる)
//   - Given に feature-flag.env の無い Scenario は、blue だけ foreground・速報 off を補う。mode しか無い Given は検証を通る値を補う
// リポジトリの中にはファイルを書かない。書くのは Before が作る一時ディレクトリ(this.workDir)の中だけ。
'use strict';
const { Given, Then, When, After } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const pg = require('./support/temp-postgres');
const launch = require('./select-slot-mode-and-launch-runners.steps');

const { literal } = launch;
const DEFAULT_FLAGS = 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off';
const RESULT_FILES = ['stdout.log', 'stderr.log', 'exitcode.txt'];

// ---- runner スタブ ----
// 隣のディレクトリ(<スタブ>.d)に置いたファイルを、自分の role ディレクトリへ Runner Result として写すスタブ(無いファイルは書かない。
// exitcode.txt は最後)。started-at.txt は必ず書く。spec.stopDb があれば、写す前に一時 PostgreSQL を止める
// spec: { files: { 'stdout.log': Buffer, ... }, exit: 終了コード, stopDb: データディレクトリ }
function writeResultStub(world, spec) {
  world.relayStubSpec = { files: {}, exit: 0, ...(world.relayStubSpec || {}), ...spec };
  const current = world.relayStubSpec;
  const file = path.join(world.workDir, 'relay-stubs', 'blue-runner.sh');
  fs.rmSync(`${file}.d`, { recursive: true, force: true });
  fs.mkdirSync(`${file}.d`, { recursive: true });
  for (const [name, content] of Object.entries(current.files)) {
    fs.writeFileSync(path.join(`${file}.d`, name), content);
  }
  const lines = [
    '#!/usr/bin/env bash',
    'if [ "${1:-}" = "--help" ]; then echo "usage: stub-runner.sh"; echo "runner-if-version=1"; exit 0; fi',
    'run_id=""; role=""',
    'while [ "$#" -gt 0 ]; do case "$1" in --run-id) run_id="$2"; shift 2 ;; --role) role="$2"; shift 2 ;; --) break ;; *) shift ;; esac; done',
    'dir="$RELAY_GATE_ARTIFACT_ROOT/facade/$run_id/$role"',
    'mkdir -p "$dir"',
    'echo started >"$dir/started-at.txt"',
  ];
  if (current.stopDb) {
    lines.push(
      // facade が待機に入った合図を待つ(上限 10 秒)。合図が無ければ止めずに進み、Then が失敗する
      'for _ in $(seq 100); do grep -q " waiting foreground " "$RELAY_GATE_LOG_DIR/facade.sh.log" 2>/dev/null && break; sleep 0.1; done',
      `pg_ctl -D '${current.stopDb}' -m fast -w stop >/dev/null 2>&1`,
      ': >"$0.db-stopped"',
    );
  }
  for (const name of RESULT_FILES) {
    lines.push(`[ ! -f "$0.d/${name}" ] || cp "$0.d/${name}" "$dir/${name}"`);
  }
  lines.push(`exit ${current.exit}`);
  fs.writeFileSync(file, lines.join('\n') + '\n', { mode: 0o755 });
  world.relayStub = file;
  useFlags(world, '');
}

// feature-flag.env の値を載せる。まだ無ければ既定(blue だけ foreground・速報 off)を補い、blue の runner は中継用のスタブにする
function useFlags(world, text) {
  if (!world.flags) {
    launch.setFlags(world, DEFAULT_FLAGS);
  }
  launch.setFlags(world, text);
  if (world.relayStub) {
    world.flags.BLUE_RUNNER = world.relayStub;
  }
  launch.supplementFlags(world);
}

function roleFile(world, name) {
  assert.ok(world.runId, `run directory not found\n${launch.dump(world)}`);
  return path.join(world.artifactRoot, 'facade', world.runId, 'blue', name);
}

// facade の標準出力 / 標準エラー(生のバイト列)を保存したファイル
function savedOutput(world, channel) {
  const file = path.join(world.workDir, `relayed.${channel}`);
  fs.writeFileSync(file, world.resultRaw[channel]);
  return file;
}

function assertCmp(world, channel, name) {
  const proc = spawnSync('cmp', [savedOutput(world, channel), roleFile(world, name)], { encoding: 'utf8' });
  assert.equal(proc.status, 0, `saved ${channel} differs from blue/${name}: ${proc.stdout}${proc.stderr}\n${launch.dump(world)}`);
}

function sha256(file) {
  return crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
}

function withRunId(world, text) {
  assert.ok(world.runId, `run directory not found\n${launch.dump(world)}`);
  return text.split('<run_id>').join(world.runId);
}

// 管理 DB を途中で止めた Scenario の後始末(後の Scenario は新しい一時インスタンスを起動する)
After(function () {
  if (this.relayStubSpec && this.relayStubSpec.stopDb) {
    pg.stopTempPostgres();
  }
});

// ---- facade_sh は stdout.log / stderr.log / exitcode.txt をバイト単位で無加工中継する ----

Given(literal('スタブ runner が blue/stdout.log に "line1\\nline2"(末尾改行なし)、stderr.log に "e1\\n"、exitcode.txt に "3\\n" を書いて終了コード 3 で終了する'), function () {
  writeResultStub(this, {
    files: { 'stdout.log': Buffer.from('line1\nline2'), 'stderr.log': Buffer.from('e1\n'), 'exitcode.txt': Buffer.from('3\n') },
    exit: 3,
  });
});

Given(literal('feature-flag.env に BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off がある'), function () {
  useFlags(this, 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off');
});

When(literal('`facade.sh JOB001` を実行し stdout と stderr をそれぞれファイルに保存する'), function () {
  launch.runFacade(this, ['JOB001']);
  savedOutput(this, 'stdout');
  savedOutput(this, 'stderr');
});

Then(literal('終了コード 3 で終了する'), function () {
  launch.assertExit(this, 3);
});

Then(literal('保存した stdout は blue/stdout.log と cmp で一致する'), function () {
  assert.deepEqual(fs.readFileSync(roleFile(this, 'stdout.log')), Buffer.from('line1\nline2'));
  assertCmp(this, 'stdout', 'stdout.log');
});

Then(literal('保存した stderr は blue/stderr.log と cmp で一致する'), function () {
  assert.deepEqual(fs.readFileSync(roleFile(this, 'stderr.log')), Buffer.from('e1\n'));
  assertCmp(this, 'stderr', 'stderr.log');
});

// ---- facade_sh はバイナリを含む stdout.log を変換しない ----

Given(literal('スタブ runner が blue/stdout.log に 0x00 と 0xFF を含む 1 MB のデータを書く'), function () {
  // 読み替え: 全 256 種のバイト値を 1 回ずつ(量は判定に関係しない)。stderr.log は空、exitcode.txt は 0 を補う
  writeResultStub(this, {
    files: { 'stdout.log': Buffer.from(Array.from({ length: 256 }, (_, i) => i)), 'stderr.log': Buffer.alloc(0), 'exitcode.txt': Buffer.from('0\n') },
  });
});

Then(literal('保存した stdout の sha256 は blue/stdout.log と一致する'), function () {
  const source = roleFile(this, 'stdout.log');
  const bytes = fs.readFileSync(source);
  assert.equal(bytes.length, 256);
  assert.ok(bytes.includes(0x00) && bytes.includes(0xff));
  assert.equal(sha256(savedOutput(this, 'stdout')), sha256(source), launch.dump(this));
  launch.assertExit(this, 0);
});

// ---- facade_sh は exitcode.txt が無いと終了コード 6 で終了する ----

Given(literal('スタブ runner が blue/started-at.txt だけを書いて終了コード 1 で終了する'), function () {
  writeResultStub(this, { files: {}, exit: 1 });
});

Then(literal('終了コード 6 で stderr に "error: foreground runner result incomplete run_id=<run_id> role=blue" が出る'), function () {
  launch.assertExit(this, 6);
  assert.deepEqual(fs.readdirSync(path.dirname(roleFile(this, 'started-at.txt'))), ['started-at.txt']);
  // stderr は error 行と artifact_dir 行の 2 行だけ(tier-facade.md「出力契約」)。標準出力には何も中継しない
  assert.deepEqual(launch.stderrLines(this), [
    withRunId(this, 'error: foreground runner result incomplete run_id=<run_id> role=blue'),
    `artifact_dir: ${path.dirname(roleFile(this, 'started-at.txt'))}`,
  ]);
  assert.equal(this.resultRaw.stdout.length, 0);
});

// ---- facade_sh は RAPID_CROSSCHECK_MODE=background で中継後に parallel_runs を COMPLETED にする ----

Given(literal('管理 DB が起動しており feature-flag.env に RAPID_CROSSCHECK_MODE=background がある'), function () {
  useFlags(this, 'RAPID_CROSSCHECK_MODE=background');
  launch.startManagementDb(this);
});

Then(literal('parallel_runs の run_id の行は status=COMPLETED で completed_at が設定されている'), function () {
  const rows = launch.dbRows(this, `SELECT status, completed_at IS NOT NULL FROM parallel_runs WHERE run_id = '${withRunId(this, '<run_id>')}'`);
  assert.deepEqual(rows, ['COMPLETED|t'], launch.dump(this));
});

Then(literal('実行ログに "parallel_run status changed from=RUNNING to=COMPLETED" が出る'), function () {
  const expected = withRunId(this, ' INFO parallel_run status changed from=RUNNING to=COMPLETED run_id=<run_id>');
  assert.ok(launch.executionLog(this).split('\n').some((line) => line.endsWith(expected)), launch.executionLog(this));
});

// ---- facade_sh は parallel_runs の更新に失敗しても exitcode.txt の値で終了する ----

Given(literal('RAPID_CROSSCHECK_MODE=background で、中継後に管理 DB が停止している'), function () {
  useFlags(this, 'RAPID_CROSSCHECK_MODE=background');
  launch.startManagementDb(this);
  writeResultStub(this, { stopDb: pg.dataDir() });
});

Given(literal('スタブ runner は exitcode.txt に 0 を書く'), function () {
  writeResultStub(this, {
    files: { 'stdout.log': Buffer.from('relayed out\n'), 'stderr.log': Buffer.from('relayed err\n'), 'exitcode.txt': Buffer.from('0\n') },
  });
});

Then(literal('終了コード 0 で終了し、実行ログに "ERROR management db update failed table=parallel_runs run_id=<run_id>" が出る'), function () {
  launch.assertExit(this, 0);
  assert.ok(fs.existsSync(`${this.relayStub}.db-stopped`), 'the stub runner should have stopped the management db');
  const lines = launch.executionLog(this).split('\n');
  // 止める前の RUNNING への更新は済んでいて、失敗したのは中継後の COMPLETED への更新だけ
  assert.ok(lines.some((line) => line.includes(' INFO parallel_run status changed from=STARTED to=RUNNING ')), lines.join('\n'));
  const expected = withRunId(this, ' ERROR management db update failed table=parallel_runs run_id=<run_id>');
  assert.equal(lines.filter((line) => line.endsWith(expected)).length, 1, lines.join('\n'));
  assert.ok(!lines.some((line) => line.includes('to=COMPLETED')), lines.join('\n'));
  // 中継内容は変わらない(管理 DB のエラーを標準エラーに混ぜない)
  assert.deepEqual(this.resultRaw.stdout, Buffer.from('relayed out\n'));
  assert.deepEqual(this.resultRaw.stderr, Buffer.from('relayed err\n'));
});
