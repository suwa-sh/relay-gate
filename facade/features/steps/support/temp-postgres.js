// テスト用の一時 PostgreSQL(tier BDD の補助。step 定義ではない。cucumber の読込対象のディレクトリにあるが、step も hook も登録しない)。
// test-strategy.md「実体テストの環境前提」: initdb + pg_ctl でテストが自前で起動・破棄する一時インスタンスを使い、常設のサービスに接続しない。
// initdb / pg_ctl / psql が PATH に無い環境は fail にする(暗黙に skip しない)。
// 接続は Unix ドメインソケットだけ(listen_addresses='')。ソケットの置き場は短いパス(/tmp/rgpg-XXXXXX)にする
// (macOS の os.tmpdir() は長く、ソケットのパスの長さの上限を超えるため)。
// 起動はプロセスで 1 回だけ(最初に使う Scenario で起動)、Scenario ごとに新しいデータベースを作る。停止は stopTempPostgres。
//
// テーブルは、正本の ops/migrations/ の SQL を名前の順に流して作る(利用者が使うものと同じ)。
'use strict';
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const MIGRATIONS_DIR = path.resolve(__dirname, '../../../../ops/migrations');
const SUPERUSER = 'postgres';
const PORT = '5432';

const state = { started: false, root: null, socketDir: null, dbCount: 0 };

function which(command) {
  const proc = spawnSync('bash', ['-c', 'command -v "$1"', '_', command], { encoding: 'utf8' });
  return proc.status === 0 ? proc.stdout.trim() : null;
}

function requireBinaries() {
  const missing = ['initdb', 'pg_ctl', 'psql'].filter((command) => !which(command));
  if (missing.length > 0) {
    throw new Error(`environment: ${missing.join(', ')} not found on PATH (temporary PostgreSQL for tier BDD)`);
  }
}

function run(command, args, options = {}) {
  const proc = spawnSync(command, args, { encoding: 'utf8', ...options });
  if (proc.error || proc.status !== 0) {
    throw new Error(`${command} ${args.join(' ')} failed: ${proc.error || proc.stderr}`);
  }
  return proc.stdout;
}

function ddl() {
  const files = fs.readdirSync(MIGRATIONS_DIR).filter((name) => name.endsWith('.sql')).sort();
  if (files.length === 0) {
    throw new Error(`no migration found in ${MIGRATIONS_DIR}`);
  }
  return files.map((name) => fs.readFileSync(path.join(MIGRATIONS_DIR, name), 'utf8')).join('\n');
}

function ensureStarted() {
  if (state.started) {
    return;
  }
  requireBinaries();
  state.root = fs.mkdtempSync(path.join(os.tmpdir(), 'relay-gate-pg-'));
  state.socketDir = fs.mkdtempSync('/tmp/rgpg-');
  const dataDir = path.join(state.root, 'data');
  run('initdb', ['-D', dataDir, '-A', 'trust', '-U', SUPERUSER, '--no-locale', '-E', 'UTF8']);
  run('pg_ctl', ['-D', dataDir, '-o', `-k ${state.socketDir} -c listen_addresses='' -c log_connections=on -p ${PORT}`, '-l', path.join(state.root, 'server.log'), '-w', 'start']);
  state.started = true;
}

function psqlArgs(dbname) {
  return ['-X', '-q', '-A', '-t', '-v', 'ON_ERROR_STOP=1', '-h', state.socketDir, '-p', PORT, '-U', SUPERUSER, '-d', dbname];
}

// Scenario 用の新しいデータベースを作り、表を作る。戻り値は接続先(テストの中だけで使う)
function createDatabase() {
  ensureStarted();
  state.dbCount += 1;
  const dbname = `rg_${process.pid}_${state.dbCount}`;
  run('psql', [...psqlArgs('postgres'), '-c', `CREATE DATABASE ${dbname}`]);
  run('psql', [...psqlArgs(dbname), '-f', '-'], { input: ddl() });
  return { host: state.socketDir, port: PORT, user: SUPERUSER, dbname };
}

// 参照名(接続サービス名)を接続先に結び付ける pg_service.conf を書く
function writeServiceFile(file, serviceName, db) {
  fs.writeFileSync(file, `[${serviceName}]\nhost=${db.host}\nport=${db.port}\nuser=${db.user}\ndbname=${db.dbname}\n`);
}

// SELECT の結果を行(列は | 区切り)の配列で返す
function query(db, sql) {
  const out = run('psql', [...psqlArgs(db.dbname), '-c', sql]);
  return out.split('\n').filter((line) => line.length > 0);
}

function serverLog() {
  return fs.readFileSync(path.join(state.root, 'server.log'), 'utf8');
}

// データベースへの接続の記録(サーバーのログの行)。user を省略すると、すべての利用者
function connections(db, user = '\\S+') {
  const pattern = new RegExp(`connection authorized: user=${user} database=${db.dbname}(?: |$)`);
  return serverLog().split('\n').filter((line) => pattern.test(line));
}

function stopTempPostgres() {
  if (!state.started) {
    return;
  }
  spawnSync('pg_ctl', ['-D', path.join(state.root, 'data'), '-m', 'immediate', '-w', 'stop'], { encoding: 'utf8' });
  fs.rmSync(state.root, { recursive: true, force: true });
  fs.rmSync(state.socketDir, { recursive: true, force: true });
  state.started = false;
}

module.exports = { createDatabase, writeServiceFile, query, serverLog, connections, stopTempPostgres, which };
