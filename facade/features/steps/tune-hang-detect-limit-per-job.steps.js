// tier BDD(③)step definition。UC「hang_detect_limit_minutes をジョブごとに調整する」(tier-facade)。
// ジョブマップを編集して validate-config.sh で確かめ、facade.sh を実プロセスとして起動し、execution-spec.json を見る。
// Before / After(一時ディレクトリ this.workDir)は configure-feature-flags.steps.js と共有する。
'use strict';
const { Given, When, Then } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const limitMap = require('./support/limit-map');

const OLD_RUN = '20260829T020000-JOB001-9c0d1e2f';

function literal(text) {
  return new RegExp('^' + text.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&') + '$');
}

Given(literal(`green slot ジョブマップ(CSV。ヘッダー job_id,host,user,work_dir,script,fixed_params,hang_detect_limit_minutes,map_version)の JOB001 行の hang_detect_limit_minutes が 60 で run_id=${OLD_RUN} の execution-spec.json に 60 が記録されている`), function () {
  this.limit = limitMap.create(this.workDir);
  limitMap.putSpec(this.limit, OLD_RUN, 60);
});

Given(literal('運用者が同行を 90 に編集し map_version を v2 にして `validate-config.sh --job-map /etc/relay-gate/green-job-map.csv` が終了コード 0 で stdout に `map_version=v2` を出す'), function () {
  limitMap.edit(this.limit, 'green', 90, 'v2');
  limitMap.validate(this.limit);
  limitMap.assertValid(this.limit);
  assert.ok(this.limit.last.lines.includes('map_version=v2'), this.limit.last.stdout);
});

Given(literal('blue slot ジョブマップの JOB001 行の hang_detect_limit_minutes が 0 である'), function () {
  this.limit = limitMap.create(this.workDir);
  limitMap.edit(this.limit, 'blue', 0);
});

Given(literal('green slot ジョブマップの JOB001 行の hang_detect_limit_minutes を abc に編集した'), function () {
  this.limit = limitMap.create(this.workDir);
  limitMap.edit(this.limit, 'green', 'abc');
});

When(literal('`facade.sh JOB001` を BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background で実行する'), { timeout: 30000 }, function () {
  limitMap.launch(this.limit, 'facade.sh', { mode: 'background' });
});

When(literal('`facade.sh JOB001` を BLUE_MODE=foreground GREEN_MODE=background で実行する'), { timeout: 30000 }, function () {
  limitMap.launch(this.limit, 'facade.sh');
});

When(literal('`validate-config.sh --job-map /etc/relay-gate/green-job-map.csv` を実行する'), function () {
  limitMap.validate(this.limit);
});

Then(literal('新しい run の execution-spec.json の green の hang_detect_limit_minutes は 90、map_version は v2 である'), function () {
  const { green } = JSON.parse(limitMap.readSpec(this.limit, this.limit.runId)).slots;
  assert.equal(green.hang_detect_limit_minutes, 90);
  assert.equal(green.map_version, 'v2');
});

Then(literal(`${OLD_RUN} の execution-spec.json は変更されていない`), function () {
  assert.equal(limitMap.readSpec(this.limit, OLD_RUN), this.limit.before);
});

Then(literal('execution-spec.json の blue の hang_detect_limit_minutes は 0 である'), function () {
  assert.equal(limitMap.limitOf(this.limit, this.limit.runId, 'blue'), 0);
});

Then(literal('終了コード 2 で stderr に `error: hang_detect_limit_minutes is not a non-negative integer line=2 job_id=JOB001 value=abc` が出る'), function () {
  assert.equal(this.limit.last.status, 2, this.limit.last.stderr);
  assert.ok(this.limit.last.stderr.split('\n').some((line) => line.startsWith('error: hang_detect_limit_minutes is not a non-negative integer line=2 job_id=JOB001 value=abc')), this.limit.last.stderr);
});
