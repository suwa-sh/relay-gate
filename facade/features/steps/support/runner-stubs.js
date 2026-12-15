// 標準の slot runner を実プロセスで起動する tier BDD の補助(step 定義ではない。step も hook も登録しない)。
// runner は解決・保存の後に実装を実行する(UC「実装スクリプトを実行して Runner Result を出力する」)。仕様の例示のホスト名
// (host-green-01 など)を使う Scenario が実ホストへ接続しないよう、runner へ渡す PATH の先頭に ssh のスタブを必ず置く
// (ローカルの sshd も使わない)。スタブは Scenario の一時ディレクトリ(world.workDir)の下に置く。
// スタブは呼び出しごとに「call」の行と起動引数(1 行 1 引数)を記録してから、種類ごとの動きをする。
'use strict';
const fs = require('node:fs');
const path = require('node:path');

// ssh のスタブの動き(記録の後)
const SSH_BODIES = {
  // 何も出さず終了コード 0
  record: ['exit 0'],
  // stdout に "done" を出して終了コード 0(リモートの実装の代わり)
  done: ['echo done', 'exit 0'],
  // 最後の引数(接続先のシェルへ渡す 1 つの文字列)を、接続先のシェルと同じく sh に解釈させて実行する
  exec: ['exec sh -c "${@: -1}"'],
  // 接続拒否(ssh 自身の失敗の終了コード 255)
  refuse: ['echo "ssh: connect to host ${4#*@} port 9: Connection refused" >&2', 'exit 255'],
};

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

function installSsh(world, kind) {
  const body = SSH_BODIES[kind];
  if (!body) {
    throw new Error(`unknown ssh stub kind: ${kind}`);
  }
  writeExecutable(path.join(binDir(world), 'ssh'), [
    '#!/usr/bin/env bash',
    `{ echo call; printf 'arg=%s\\n' "$@"; } >>'${sshRecord(world)}'`,
    ...body,
  ]);
}

// runner へ渡す PATH。ssh のスタブがまだ無ければ、記録だけするスタブを置く
function runnerPath(world) {
  if (!fs.existsSync(path.join(binDir(world), 'ssh'))) {
    installSsh(world, 'record');
  }
  return `${binDir(world)}:${process.env.PATH}`;
}

function readCalls(file) {
  if (!fs.existsSync(file)) {
    return [];
  }
  const calls = [];
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    if (line === 'call') {
      calls.push([]);
    } else if (line.startsWith('arg=') && calls.length > 0) {
      calls[calls.length - 1].push(line.slice('arg='.length));
    }
  }
  return calls;
}

// ssh のスタブの呼び出し(呼び出しごとの起動引数の配列)
function sshCalls(world) {
  return readCalls(sshRecord(world));
}

// RDB クライアント CLI(psql)を、呼び出しを記録して失敗するスタブに置き換える
function installPsqlRecorder(world) {
  writeExecutable(path.join(binDir(world), 'psql'), ['#!/usr/bin/env bash', `{ echo call; printf 'arg=%s\\n' "$@"; } >>'${psqlRecord(world)}'`, 'exit 2']);
}

function psqlCalls(world) {
  return readCalls(psqlRecord(world));
}

module.exports = { installSsh, runnerPath, sshCalls, installPsqlRecorder, psqlCalls };
