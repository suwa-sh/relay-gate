// 本物の relay-gate.sh・標準の slot runner・rapid-crosscheck-runner.sh をつないで動かす補助(UC BDD と ATDD の step が共有する。step も hook も登録しない)。
// 送信先(仕様の例示の /opt/relay-gate/rapid-crosscheck-runner.sh)には、受け取った引数・標準出力・標準エラー・終了コードを控えてから
// 本物へ同じ引数で渡す包みを置く。中止のあとも実装が走り切る Scenario(確かめられずに中止した、など)では、中止の結果(aborted.txt と管理 DB の行)を直接作る(本物の中止のコマンドは実装を止めるため)。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const h = require('./facade-harness');
const live = require('./live-run');
const pg = require('../../../../facade/features/steps/support/temp-postgres');
const verification = require('../../../../facade/features/steps/support/verification');
const c = require('../../../../rapid-crosscheck/features/steps/support/crosscheck-scene');

const NOTICE = '/opt/relay-gate/rapid-crosscheck-runner.sh';
const HOLD = [live.WAIT_FOR_GO, 'exit 0'];

// blue と green の実装の中身を決めて、両方を標準の slot runner で動かす設定を置く
function prepare(world, { flags = 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background', blue = ['exit 0'], green = ['exit 0'] } = {}) {
  live.setStandardFlags(h, world, `${flags} RAPID_CROSSCHECK_RUNNER=${NOTICE}`);
  live.writeImpl(world, 'blue', blue);
  live.writeImpl(world, 'green', green);
  world.notice = world.sandbox(NOTICE);
  h.writeExecutable(world.notice, [
    '#!/usr/bin/env bash', 'n=0; until mkdir "$0.call.$1.$n" 2>/dev/null; do n=$((n + 1)); done; d="$0.call.$1.$n"',
    'printf "%s" "$*" >"$d/args"', 'status=0', `'${path.join(c.BIN, 'rapid-crosscheck-runner.sh')}' "$@" >"$d/stdout" 2>"$d/stderr" || status=$?`,
    'echo "$status" >"$d/status.tmp" && mv "$d/status.tmp" "$d/status"', 'cat "$d/stdout"; cat "$d/stderr" >&2', 'exit "$status"', '',
  ].join('\n'));
  if (!flags.includes('RAPID_CROSSCHECK_MODE=off')) {
    h.startManagementDb(world);
  }
}

// role の n 回目の完了通知(終わっていなければ null)
function notice(world, role, n = 0) {
  const dir = `${world.notice}.call.${role}-completed.${n}`;
  if (!fs.existsSync(path.join(dir, 'status'))) {
    return null;
  }
  const read = (name) => fs.readFileSync(path.join(dir, name), 'utf8');
  return { args: read('args'), stdout: read('stdout'), stderr: read('stderr'), status: Number(read('status')) };
}

function waitNotice(world, role) {
  live.waitUntil(() => notice(world, role), `the completion notice of ${role}`);
  return notice(world, role);
}

// 起動して、本番(foreground)の終わりを待つ
async function run(world) {
  world.result = await h.startRelayGate(world, ['JOB001', '20260830']).done;
  world.runIds = live.runIds(world);
  [world.runId] = world.runIds;
  return world.runId;
}

// 検証の受け持ちまで、すべて終わるのを待つ
function settle(world) {
  verification.waitVerification(world.artifactRoot, world.runId);
}

function row(world, table, where = '') {
  const [line] = h.dbRows(world, `SELECT row_to_json(t) FROM ${table} AS t WHERE run_id = '${world.runId}' ${where}`);
  return line ? JSON.parse(line) : null;
}

const slotRow = (world, slot) => row(world, 'slot_executions', `AND slot = '${slot}'`);

// 運用者が slot を中止した結果を作る(実装は止まらずに走り続ける)
function abort(world, slot) {
  fs.writeFileSync(path.join(h.runDir(world), slot, 'aborted.txt'), '2026-08-30T12:40:00Z\n');
  h.dbRows(world, `UPDATE slot_executions SET status = 'ABORTED', completed_at = now() WHERE run_id = '${world.runId}' AND slot = '${slot}'`);
  assert.equal(slotRow(world, slot).status, 'ABORTED');
}

// 完了通知の登録(rapid_runs の role の列)を SQL エラーにする
function breakUpdate(world, role) {
  pg.query(world.db, `CREATE FUNCTION refuse_notice() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'refused'; END $$;
    CREATE TRIGGER refuse_notice BEFORE UPDATE OF ${role}_status ON rapid_runs FOR EACH ROW EXECUTE FUNCTION refuse_notice()`);
}

function repairUpdate(world) {
  pg.query(world.db, 'DROP TRIGGER refuse_notice ON rapid_runs');
}

// 運用者の再実行など、本番の外からコマンドを動かす(実行と同じ設定・管理 DB)
function command(world, name, args, env = {}) {
  const proc = spawnSync(path.join(c.BIN, name), args, { encoding: 'utf8', env: { ...h.launchEnv(world), ...env } });
  return { status: proc.status, stdout: proc.stdout, stderr: proc.stderr, lines: proc.stdout.split('\n').slice(0, -1) };
}

function files(world, role) {
  const dir = path.join(h.runDir(world), role);
  return Object.fromEntries(['stdout.log', 'stderr.log', 'exitcode.txt'].map((name) => [name, fs.readFileSync(path.join(dir, name), 'utf8')]));
}

function log(world, name) {
  const file = path.join(world.logDir, `${name}.log`);
  return fs.existsSync(file) ? world.unsandbox(fs.readFileSync(file, 'utf8')) : '';
}

function assertLogged(world, name, text) {
  assert.ok(log(world, name).split('\n').some((line) => line.endsWith(` ${text}`)), `${text}\n${log(world, name)}`);
}

module.exports = {
  HOLD, NOTICE, prepare, notice, waitNotice, run, settle, row, slotRow, abort, breakUpdate, repairUpdate, command, files, log, assertLogged,
};
