// 業務ジョブを、本物の relay-gate.sh・標準の slot runner・速報クロスチェック・見回りで通しで動かす補助(UC BDD と ATDD の step が共有する。step も hook も登録しない)。
'use strict';
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const h = require('./facade-harness');
const live = require('./live-run');
const crosscheck = require('./crosscheck-run');
const patrolRun = require('./patrol-run');
const verification = require('../../../../facade/features/steps/support/verification');
const p = require('../../../../ops/features/steps/support/patrol-scene');
const anomaly = require('../../../../ops/features/steps/support/anomaly-scene');
const c = require('../../../../rapid-crosscheck/features/steps/support/crosscheck-scene');

const PARALLEL = 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background';
const PARALLEL_WITHOUT_DB = 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off';
const GREEN_ONLY = 'BLUE_MODE=off GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=off';
const NEXT_GEN = 'BLUE_MODE=background GREEN_MODE=foreground RAPID_CROSSCHECK_MODE=background';

const says = (text, code = 0) => [`printf '%s' '${text}'`, `exit ${code}`];
const BLUE_OK = says('blue ok');
const GREEN_OK = says('green ok');

// 同じジョブ定義(relay-gate.sh JOB001)で起動し、検証の受け持ちが終わるのを待つ。2 回目以降でも、今回の run_id を world.runId に残す
function run(world, args = ['JOB001'], options = {}) {
  const before = world.artifactRoot ? live.runIds(world) : [];
  h.runRelayGate(world, args, options);
  const added = live.runIds(world).filter((runId) => !before.includes(runId));
  assert.ok(added.length <= 1, added.join(' '));
  world.runId = added[0] || null;
  if (world.runId && !options.backgroundHeld) {
    verification.waitVerification(world.artifactRoot, world.runId);
  }
  return world.result;
}

// feature flag だけを書き換える(runner・実装・ジョブマップはそのまま)
function switchMode(world, text) {
  h.setFlags(world, text);
  h.supplementFlags(world);
}

const loggedLines = (world, runId = world.runId) => h.executionLog(world).split('\n').filter((line) => line.includes(runId));

function assertOperationMode(world, mode) {
  const lines = loggedLines(world).filter((line) => / operation_mode=\S+/.test(line));
  assert.deepEqual(lines.map((line) => line.match(/ operation_mode=(\S+)/)[1]), [mode], h.executionLog(world));
}

const roleDir = (world, role) => path.join(world.artifactRoot, 'facade', world.runId, role);

function assertRelayed(world, role) {
  const files = crosscheckFiles(world, role);
  assert.deepEqual([world.result.stdout, world.result.stderr, `${world.result.status}\n`], [files['stdout.log'], files['stderr.log'], files['exitcode.txt']]);
}

function crosscheckFiles(world, role) {
  const dir = roleDir(world, role);
  return Object.fromEntries(['stdout.log', 'stderr.log', 'exitcode.txt'].map((name) => [name, fs.readFileSync(path.join(dir, name), 'utf8')]));
}

// 比較ツールを置いて、速報の worker に依頼を 1 件処理させる
function compare(world, tool = {}) {
  setCompareTool(world, c.writeTool(c.create(world.root), 'compare.sh', tool));
  return work(world);
}

function setCompareTool(world, file) {
  fs.writeFileSync(path.join(world.configDir, 'rapid-crosscheck.env'), `RAPID_DB_CONN_REF=${h.CONN_REF}\nRAPID_COMPARE_COMMAND=${file} {job_id}\n`);
}

function work(world) {
  const result = crosscheck.command(world, 'rapid-crosscheck-worker.sh', ['--once']);
  assert.equal(result.status, 0, result.stderr);
  return crosscheck.row(world, 'rapid_crosscheck_requests');
}

// 実行と同じ成果物・設定・管理 DB で、いま見回る
function patrol(world) {
  world.scene = patrolRun.liveScene(world);
  if (world.db) {
    Object.assign(world.scene, { db: world.db, mode: 'background' });
  }
  return p.patrol(world.scene);
}

const anomalies = (world) => anomaly.list(world.scene).rows;

function listFiles(dir) {
  return fs.readdirSync(dir, { withFileTypes: true })
    .flatMap((entry) => (entry.isDirectory() ? listFiles(path.join(dir, entry.name)) : [path.join(dir, entry.name)]));
}

const hashOf = (files) => Object.fromEntries(files.sort().map((file) => [file, crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex')]));

// relay-gate が提供するスクリプト(facade・速報と確報の runner / worker・見回り・リラン・中止・標準の slot runner)の中身
function shippedScripts() {
  const dirs = ['facade', 'rapid-crosscheck', 'final-crosscheck', 'ops'].flatMap((tier) => ['bin', 'lib', 'runners', 'src'].map((dir) => path.join(h.REPO_ROOT, tier, dir)));
  return hashOf(dirs.filter((dir) => fs.existsSync(dir)).flatMap(listFiles));
}

const configFiles = (world) => hashOf(listFiles(world.configDir));

// 標準の slot runner が扱わない起動方式の代わり: 依頼を置き場に書き、別に動いている受付が実装を動かして結果を返す。
// runner は共通ライブラリで実行先を解決して execution-spec.json に残し、3 ファイルを自分で公開する
function writeCustomRunner(world, name) {
  const file = world.sandbox(`/opt/site/${name}`);
  h.writeExecutable(`${file}.gateway`, [
    '#!/usr/bin/env bash', '# 受付: 依頼(実行するスクリプトと引数)を読んで動かし、出力と終了コードを置く', 'request="$1"', 'mapfile -d "" -t command <"$request/command"',
    '"${command[@]}" >"$request/out" 2>"$request/err"', 'echo "$?" >"$request/code"', '',
  ].join('\n'));
  return h.writeExecutable(file, [
    '#!/usr/bin/env bash', 'set -u',
    'if [ "${1:-}" = "--help" ]; then echo "usage: site-runner.sh"; echo "runner-if-version=1"; exit 0; fi',
    `lib='${path.join(h.FACADE_HOME, 'lib')}'`, 'source "$lib/runner-resolve.sh"', 'source "$lib/runner-spec.sh"',
    'run_id="$2"; job_id="$4"; role="$6"; mode="$8"; shift 9', 'printf "%s\\n" "$role" >>"$0.invoked"',
    'resolve_execution_target site-runner.sh "$run_id" "$job_id" "$role" "$@" || exit "$RUNNER_RESOLVE_EXIT_CODE"',
    'runner_resolve_guard_existing_result "$run_id" "$role" || exit "$RUNNER_RESOLVE_EXIT_CODE"',
    'finalize_execution_spec site-runner.sh "$run_id" "$job_id" "$role" "$mode" "$@" || exit "$RUNNER_SPEC_EXIT_CODE"',
    'dir="$RELAY_GATE_ARTIFACT_ROOT/facade/$run_id/$role"', 'date -u +%Y-%m-%dT%H:%M:%SZ >"$dir/started-at.txt"',
    'request="$0.request.$run_id.$role"; mkdir "$request"', 'printf "%s\\0" "$EXECUTION_TARGET_SCRIPT" "${ARGUMENT_LIST[@]}" >"$request/command"', '"$0.gateway" "$request"',
    'cp "$request/out" "$dir/stdout.log"; cp "$request/err" "$dir/stderr.log"', 'cp "$request/code" "$dir/exitcode.txt.tmp" && mv "$dir/exitcode.txt.tmp" "$dir/exitcode.txt"',
    'code="$(cat "$dir/exitcode.txt")"',
    '[ "$RAPID_CROSSCHECK_MODE" = off ] || "$RAPID_CROSSCHECK_RUNNER" "$role-completed" --run-id "$run_id" --job-id "$job_id" --exit-code "$code" >/dev/null 2>&1',
    'exit "$code"', '',
  ].join('\n'));
}

module.exports = {
  PARALLEL, PARALLEL_WITHOUT_DB, GREEN_ONLY, NEXT_GEN, BLUE_OK, GREEN_OK, says, run, switchMode, loggedLines, assertOperationMode, roleDir, assertRelayed, files: crosscheckFiles,
  compare, setCompareTool, work, patrol, anomalies, shippedScripts, configFiles, writeCustomRunner,
};
