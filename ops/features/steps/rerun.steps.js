// tier BDD(③)step definition。UC「リラン対象を検証する」「元の execution-spec.json から復元して新しい run_id で起動する」「速報比較依頼だけを新規作成する」。
// background-rerun.sh を実プロセスとして起動し、出力・成果物・管理 DB・起動された runner を見る。step の本体は support/rerun-steps.js。
// 一時ディレクトリは list-unsettled-anomalies.steps.js の Before / After が、一時 PostgreSQL は patrol.steps.js の AfterAll が片付ける。
'use strict';
const cucumber = require('@cucumber/cucumber');
const path = require('node:path');
const a = require('./support/abort-scene');
const r = require('./support/rerun-scene');
const { textsOf } = require('./support/fact-steps');
const steps = require('./support/rerun-steps');

function sceneOf(world) {
  if (!world.scene.rerun) {
    world.scene = r.extend(world.scene.aborts ? world.scene : a.create(world.root));
  }
  return world.scene;
}

// 中止の step と同じ文(abort.steps.js が受け持つ)
const shared = textsOf(...['confirm-current-status-and-answer-stop-prompt', 'transition-execution-to-aborted'].map((name) => path.join(__dirname, '..', `${name}.feature`)));

steps.register(cucumber, ['validate-rerun-target', 'restore-execution-spec-and-rerun-with-new-run-id', 'recreate-rapid-crosscheck-request-only']
  .map((name) => path.join(__dirname, '..', `${name}.feature`)), { sceneOf, except: (text) => shared.includes(text) });
