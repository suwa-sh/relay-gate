// 標準の slot runner を実プロセスで起動する tier BDD の補助(step 定義ではない。step も hook も登録しない)。
// runner は解決・保存の後に実装を実行する(UC「実装スクリプトを実行して Runner Result を出力する」)。仕様の例示のホスト名
// (host-green-01 など)を使う Scenario が実ホストへ接続しないよう、runner へ渡す PATH の先頭に ssh のスタブを必ず置く
// (ローカルの sshd も使わない)。スタブは Scenario の一時ディレクトリ(world.workDir)の下に置く。
// ssh のスタブの種類と記録の形は ssh-stub.js(UC BDD・ATDD と共有)。
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const sshStub = require('./ssh-stub');

function binDir(world) {
  const dir = path.join(world.workDir, 'runner-stub-bin');
  fs.mkdirSync(dir, { recursive: true });
  return dir;
}

function sshRecord(world) {
  return path.join(world.workDir, 'runner-stub-ssh-calls');
}

function psqlRecord(world) {
  return path.join(world.workDir, 'runner-stub-psql-calls');
}

function writeExecutable(file, lines) {
  fs.writeFileSync(file, lines.map((line) => `${line}\n`).join(''), { mode: 0o755 });
}

function installSsh(world, kind, options) {
  sshStub.install(binDir(world), sshRecord(world), kind, options);
}

// runner へ渡す PATH。ssh のスタブがまだ無ければ、記録だけするスタブを置く
function runnerPath(world) {
  if (!fs.existsSync(path.join(binDir(world), 'ssh'))) {
    installSsh(world, 'record');
  }
  return `${binDir(world)}:${process.env.PATH}`;
}

// ssh のスタブの、実装の起動の呼び出し(呼び出しごとの起動引数の配列)。記録の置き場の確認・片づけ・停止は数えない
function sshCalls(world) {
  return allSshCalls(world).filter((args) => sshStub.purposeOf(args) === 'launch');
}

function allSshCalls(world) {
  return sshStub.readCalls(sshRecord(world));
}

// RDB クライアント CLI(psql)を、呼び出しを記録して失敗するスタブに置き換える
function installPsqlRecorder(world) {
  writeExecutable(path.join(binDir(world), 'psql'), ['#!/usr/bin/env bash', `{ echo call; printf 'arg=%s\\n' "$@"; } >>'${psqlRecord(world)}'`, 'exit 2']);
}

function psqlCalls(world) {
  return sshStub.readCalls(psqlRecord(world));
}

module.exports = { installSsh, sshRecord, runnerPath, sshCalls, allSshCalls, installPsqlRecorder, psqlCalls };
