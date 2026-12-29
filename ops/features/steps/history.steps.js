// tier BDD(③)step definition。UC「リラン結果を parent_run_id で追跡する」「hang_detect_limit_minutes をジョブごとに調整する」(tier-ops)。
// run-lineage.sh / hang-detect-trend.sh を実プロセスとして起動し、出力を見る。step の本体は support/history-steps.js。
// 一時ディレクトリは list-unsettled-anomalies.steps.js の Before / After が、一時 PostgreSQL は patrol.steps.js の AfterAll が片付ける。
'use strict';
const cucumber = require('@cucumber/cucumber');
const path = require('node:path');
const a = require('./support/abort-scene');
const steps = require('./support/history-steps');

// 中止の step と同じ文(abort.steps.js が受け持つ)
const MODE_OFF = 'RAPID_CROSSCHECK_MODE=off である';

function sceneOf(world) {
  if (!world.scene.history) {
    world.scene = steps.extend(world.scene.aborts ? world.scene : a.create(world.root));
  }
  return world.scene;
}

steps.register(cucumber, ['trace-rerun-lineage-by-parent-run-id', 'tune-hang-detect-limit-per-job']
  .map((name) => path.join(__dirname, '..', `${name}.feature`)), { sceneOf, except: (text) => text === MODE_OFF });
