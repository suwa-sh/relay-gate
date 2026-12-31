// tier BDD(③)step definition。tier-facade。UC「保持日数を過ぎた終了済みの実行と確報比較依頼を判定する」(validate-config.sh --housekeep)。
// 一時ディレクトリ(this.workDir)の Before / After は configure-feature-flags.steps.js のもの。
// feature のパス /etc/relay-gate/ は、一時ディレクトリの設定の置き場へ読み替える。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const SCRIPT = path.resolve(__dirname, '../../bin/validate-config.sh');

function write(world, ...lines) {
  fs.writeFileSync(path.join(world.configDir, 'housekeep.env'), `${lines.join('\n')}\n`);
}

function dump(world) {
  return `--- stdout ---\n${world.stdout.join('\n')}\n--- stderr ---\n${world.stderr.join('\n')}`;
}

function assertExit(world, code) {
  assert.equal(world.result.status, Number(code), dump(world));
}

// 文の中の "…" / "…" の並び
const quoted = (text) => [...text.matchAll(/"([^"]*)"/g)].map((m) => m[1]);

Given(/^housekeep\.env に (HOUSEKEEP_\w+=\S+) (?:の行だけ)?がある$/, function (line) { write(this, line); });
Given(/^housekeep\.env に `([^`]*)` の行がある$/, function (line) { write(this, line); });
Given(/^housekeep\.env の 1 行目が (\S+)、2 行目が (\S+) である(?:\(値が同じでも重複\))?$/, function (first, second) { write(this, first, second); });
Given(/^\/etc\/relay-gate\/housekeep\.env が無い$/, function () {
  assert.ok(!fs.existsSync(path.join(this.configDir, 'housekeep.env')));
});

When(/^`validate-config\.sh (--housekeep [^`]*)` を実行する$/, function (args) {
  const directory = `${this.configDir}/`;
  this.result = spawnSync(SCRIPT, args.split('/etc/relay-gate/').join(directory).split(' '), { encoding: 'utf8', timeout: 20000 });
  const lines = (text) => text.split(directory).join('/etc/relay-gate/').split('\n').slice(0, -1);
  this.stdout = lines(this.result.stdout);
  this.stderr = lines(this.result.stderr);
});

Then(/^終了コード (\d) で stdout が ("config=housekeep"(?: \/ "[^"]*")+) の \d 行である$/, function (code, list) {
  assertExit(this, code);
  assert.deepEqual(this.stdout, quoted(list), dump(this));
});
Then(/^stdout が ("config=housekeep"(?: \/ "[^"]*")+) の \d 行である$/, function (list) {
  assert.deepEqual(this.stdout, quoted(list), dump(this));
});
Then(/^終了コード 0 で stdout に (retention_days=\d+) と status=valid が出る$/, function (days) {
  assertExit(this, 0);
  assert.deepEqual(this.stdout.slice(-2), [days, 'status=valid'], dump(this));
  assert.deepEqual(this.stderr, [], dump(this));
});
Then(/^終了コード 2 で stdout は 0 行である$/, function () {
  assertExit(this, 2);
  assert.deepEqual(this.stdout, [], dump(this));
});
Then(/^終了コード 2 で stderr に ("error: [^"]*housekeep\.env"(?: と "hint: use a positive integer")?) が出る$/, function (list) {
  assertExit(this, 2);
  quoted(list).forEach((line) => assert.ok(this.stderr.includes(line), `${line}\n${dump(this)}`));
});
Then(/^終了コード 2 で stderr (?:の error 行)?は ("error: duplicate key key=HOUSEKEEP_RETENTION_DAYS [^"]*") の 1 行だけである\([^)]*\)$/, function (list) {
  assertExit(this, 2);
  assert.deepEqual(this.stderr, quoted(list), dump(this));
});
Then(/^終了コード 2 で stderr は次の 5 行がこの順に出る\(契約 config_input_rules\.env_files\)$/, function (table) {
  assertExit(this, 2);
  assert.deepEqual(this.stderr, table.raw().map((row) => row[0]), dump(this));
});
