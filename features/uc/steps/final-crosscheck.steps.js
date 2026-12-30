// UC BDD(②)step definition。確報クロスチェックの 5 つの UC。
// 本物の final-crosscheck-runner.sh・final-crosscheck-worker.sh・validate-config.sh を、一時 PostgreSQL と本物の比較ツールのスクリプトで動かす
// (step の本体は final-crosscheck/features/steps/support/final-steps.js。tier BDD と共有)。
// World と Before / After は configure-feature-flags.steps.js、後始末(h.cleanup と一時 PostgreSQL の停止)は
// select-slot-mode-and-launch-runners.steps.js、stepText は patrol.steps.js のものを使う。
'use strict';
const cucumber = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const path = require('node:path');
const order = require('./support/background-order-run');
const c = require('../../../final-crosscheck/features/steps/support/final-scene');
const steps = require('../../../final-crosscheck/features/steps/support/final-steps');

function sceneOf(world) {
  world.finalScene = world.finalScene || c.create(world.root);
  return world.finalScene;
}

// 終了コードだけを見る文は、ほかの UC の feature と同じ文になる。このファイルで定義する文は、見回りと速報の feature も使う
const ELSEWHERE = ['終了コード 2 で終了する', '終了コードは 0 である'];
const SHARED = { '終了コード 6 で終了する': 6, '終了コードは 3 である': 3 };
for (const [text, status] of Object.entries(SHARED)) {
  cucumber.Then(text, function () {
    assert.equal(this.result.status, status, `${this.result.stdout}${this.result.stderr}`);
  });
}

cucumber.After(function () {
  if (this.finalScene) {
    c.cleanup(this.finalScene);
  }
});

steps.register(cucumber, [
  'register-final-crosscheck-request-and-wait', 'claim-final-crosscheck-request', 'run-daily-full-comparison-and-store-result',
  'return-stored-final-crosscheck-result', 'check-final-crosscheck-result',
].map((name) => path.join(__dirname, '..', `${name}.feature`)), { sceneOf, except: (text) => order.owns(text) || ELSEWHERE.includes(text) || text in SHARED });
