// ssh のスタブ(実ホストへ接続しない)。tier BDD・UC BDD・ATDD のハーネスが共有する(step も hook も登録しない)。
// スタブは呼び出しごとに「call」の行と起動引数(1 行 1 引数。改行を含む引数は続きの行)を記録してから、種類ごとの動きをする。
//   record … 何も出さず終了コード 0
//   done   … 標準出力に "done" を出して終了コード 0(リモートの実装の代わり)
//   refuse … 接続拒否(ssh 自身の失敗の終了コード 255)
//   remote … 接続先のホストの代わり。最後の引数(接続先のシェルへ渡す 1 つの文字列)を sh に解釈させて実行する。
//            記録の置き場 $HOME/.relay-gate は、一時ディレクトリの下の home に作る。
//            paths に挙げた仕様の例示の絶対パスは、sandbox で一時ディレクトリの下へ読み替える
//            noRecord … 接続先に setsid が無い
//            silentHosts … つながったあと何も答えない接続先のホスト名
//   body   … 実装の起動だけ、渡した本文を行う(記録の置き場の確認には "relay-gate-record=yes"、片づけには終了コード 0)
// remote は、<base>.cut ができると実装を動かしたまま 255 で終わり(実行中の切断)、<base>.down があるとつながらない。
'use strict';
const fs = require('node:fs');
const path = require('node:path');

const ANSWER_RECORD = ['case "$cmd" in', '  *relay-gate-record=*) echo relay-gate-record=yes; exit 0 ;;', "  *'rm -f \"$d/pid\"'*) exit 0 ;;", 'esac'];
const REFUSE = ['echo "ssh: connect to host ${target#*@} port 22: Connection refused" >&2', 'exit 255'];

function homeOf(base) {
  return `${base}.home`;
}

function bodyOf(base, kind, options) {
  switch (kind) {
    case 'record':
      return [...ANSWER_RECORD, 'exit 0'];
    case 'done':
      return [...ANSWER_RECORD, 'echo done', 'exit 0'];
    case 'body':
      return [...ANSWER_RECORD, ...options.body];
    case 'refuse':
      return REFUSE;
    case 'remote':
      return [
        `if [ -e '${base}.down' ]; then`,
        ...REFUSE,
        'fi',
        ...(options.silentHosts || []).map((host) => `if [ "\${target#*@}" = '${host}' ]; then exec sleep 60; fi`),
        ...(options.paths || []).map((specPath) => `cmd="\${cmd//${specPath.replace(/\//g, '\\/')}/${options.sandbox(specPath)}}"`),
        `export HOME='${homeOf(base)}'`,
        ...(options.noRecord ? [`PATH='${base}.no-setsid:'"$PATH"`] : []),
        // 本物の ssh と同じく、-n が無ければ標準入力を接続先のコマンドに渡す
        'if [ "$1" = -n ]; then exec </dev/null; fi',
        'sh -c "$cmd" <&0 &',
        'while kill -0 "$!" 2>/dev/null; do',
        `  if [ -e '${base}.cut' ]; then exit 255; fi`,
        '  sleep 0.05',
        'done',
        'wait "$!"',
      ];
    default:
      throw new Error(`unknown ssh stub kind: ${kind}`);
  }
}

// スタブを binDir/ssh に置く。base は記録などのファイルの名前の先頭
function install(binDir, base, kind, options = {}) {
  fs.mkdirSync(binDir, { recursive: true });
  fs.mkdirSync(homeOf(base), { recursive: true });
  if (options.noRecord) {
    fs.mkdirSync(`${base}.no-setsid`, { recursive: true });
    fs.writeFileSync(path.join(`${base}.no-setsid`, 'setsid'), '#!/bin/sh\nexit 127\n', { mode: 0o755 });
  }
  const lines = [
    '#!/usr/bin/env bash',
    // 同時に呼ばれても記録が混ざらないよう、ロックを取って書く(bash の printf は、複数行の値を行ごとに分けて書く)
    'record=call',
    'for arg in "$@"; do record+=$\'\\n\'"arg=$arg"; done',
    `{ flock 9; printf '%s\\n' "$record" >&9; } 9>>'${base}'`,
    'cmd="${@: -1}"',
    'target="${@: -2:1}"',
    ...bodyOf(base, kind, options),
  ];
  fs.writeFileSync(path.join(binDir, 'ssh'), `${lines.join('\n')}\n`, { mode: 0o755 });
}

// 記録したすべての呼び出し(呼び出しごとの起動引数の配列)
function readCalls(file) {
  const calls = [];
  // 記録は行ごとに改行で終わる(最後の改行の後ろの空文字は行ではない)
  for (const line of fs.existsSync(file) ? fs.readFileSync(file, 'utf8').split('\n').slice(0, -1) : []) {
    const last = calls[calls.length - 1];
    if (line === 'call') {
      calls.push([]);
    } else if (line.startsWith('arg=') && last) {
      last.push(line.slice('arg='.length));
    } else if (last && last.length > 0) {
      last[last.length - 1] += `\n${line}`;
    }
  }
  return calls;
}

// 呼び出しの用事: status(異常の一覧が記録を読む)/ prepare(記録の置き場の確認)/ cleanup(片づけ)/ stop(停止)/ launch(実装の起動)
function purposeOf(args) {
  const command = args[args.length - 1];
  if (command.includes('relay-gate-state=')) {
    return 'status';
  }
  if (command.includes('relay-gate-record=')) {
    return 'prepare';
  }
  if (command.includes('relay-gate-stop=')) {
    return 'stop';
  }
  return command.includes('rm -f "$d/pid"') ? 'cleanup' : 'launch';
}

// 契約の起動引数(接続先の前まで)
const OPTIONS = ['-n', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=30', '-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=4'];

function cut(base) {
  fs.writeFileSync(`${base}.cut`, '');
}

function reconnect(base) {
  fs.rmSync(`${base}.cut`, { force: true });
}

function recordFile(base, runId, role, name) {
  return path.join(homeOf(base), '.relay-gate', runId, role, name);
}

module.exports = { OPTIONS, install, readCalls, purposeOf, cut, reconnect, recordFile };
