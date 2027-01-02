// 検証の受け持ち(facade.sh --only background)を待つ補助と、parallel_runs の状態の履歴を残すトリガ(step も hook も登録しない)。
// 検証の受け持ちは本番と切り離して動くため、facade.sh / relay-gate.sh が終わった時点では、まだ動いていることがある。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const pg = require('./temp-postgres');

const WAIT_LIMIT_MS = 30000;

function sleepMs(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

// 条件が真になるまで待つ(上限を超えたら失敗)
function waitUntil(condition, what, limitMs = WAIT_LIMIT_MS) {
  const deadline = Date.now() + limitMs;
  while (!condition()) {
    if (Date.now() > deadline) {
      throw new Error(`timed out waiting for ${what}`);
    }
    sleepMs(50);
  }
}

function verificationIsRunning(runId) {
  const proc = spawnSync('pgrep', ['-f', '--', `--run-id ${runId} --only background`], { encoding: 'utf8' });
  return proc.status === 0;
}

// 検証側(foreground でないほう)の slot に、結果の記録(exitcode.txt / skipped.txt / aborted.txt)があるか。
// foreground の role は running.lock の中身で分かる(契約 shared_rules.running_lock)。running.lock が無い実行は、
// 受け持ちを切り離していない(記録なしの実行など)ので、待つ成果が無い
function resultsAreSettled(artifactRoot, runId) {
  const runDir = path.join(artifactRoot, 'facade', runId);
  const lock = path.join(runDir, 'running.lock');
  if (!fs.existsSync(lock)) {
    return true;
  }
  const foreground = fs.readFileSync(lock, 'utf8').trim();
  return ['blue', 'green'].filter((slot) => slot !== foreground).every((slot) => {
    const dir = path.join(runDir, slot);
    return !fs.existsSync(dir) || ['exitcode.txt', 'skipped.txt', 'aborted.txt'].some((name) => fs.existsSync(path.join(dir, name)));
  });
}

// 検証の受け持ちが終わるのを待つ。受け持ちは切り離した直後にはまだプロセスの一覧に現れないため、先に成果(slot の結果の記録)が
// 出そろうのを待ち、その後で受け持ちのプロセスが終わるのを待つ。
// background の runner が動き続ける Scenario や、slot に記録が残らない Scenario では、enough が真になった時点で待つのをやめる
function waitVerification(artifactRoot, runId, enough = () => false) {
  waitUntil(() => resultsAreSettled(artifactRoot, runId) || enough(), `results of ${runId}`);
  waitUntil(() => !verificationIsRunning(runId) || enough(), `verification worker of ${runId}`);
}

// parallel_runs の status の履歴を残す表とトリガ(テストの観測用。INSERT と UPDATE の順を DB の側で記録する)
const STATUS_HISTORY_SQL =
  'CREATE TABLE test_parallel_run_status_history (seq serial PRIMARY KEY, op text, run_id text, status text);' +
  ' CREATE FUNCTION test_record_parallel_run_status() RETURNS trigger LANGUAGE plpgsql AS' +
  " $$ BEGIN INSERT INTO test_parallel_run_status_history (op, run_id, status) VALUES (TG_OP, NEW.run_id, NEW.status); RETURN NEW; END $$;" +
  ' CREATE TRIGGER test_parallel_run_status AFTER INSERT OR UPDATE ON parallel_runs FOR EACH ROW EXECUTE FUNCTION test_record_parallel_run_status();';

function installStatusHistory(db) {
  pg.query(db, STATUS_HISTORY_SQL);
}

// RUNNING は foreground が終わるとすぐ COMPLETED に進むため、行が RUNNING になったことは履歴で見る
function statusHistory(db, runId) {
  return pg.query(db, `SELECT status FROM test_parallel_run_status_history WHERE run_id = '${runId}' ORDER BY seq`);
}

module.exports = { sleepMs, waitUntil, verificationIsRunning, waitVerification, installStatusHistory, statusHistory };
