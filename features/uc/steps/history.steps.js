// UC BDD(②)step definition。UC「リラン結果を parent_run_id で追跡する」「hang_detect_limit_minutes をジョブごとに調整する」。
// step の本体は ops/features/steps/support/history-steps.js(tier BDD と共有)。ジョブマップの検証と業務ジョブの起動も本物を動かす。
// World・一時ディレクトリ・後始末は patrol.steps.js と同じ。
'use strict';
const cucumber = require('@cucumber/cucumber');
const path = require('node:path');
const a = require('../../../ops/features/steps/support/abort-scene');
const steps = require('../../../ops/features/steps/support/history-steps');

// relay-foreground-slot-result.steps.js が受け持つ(world.flags に載る)
const MODE_OFF = 'RAPID_CROSSCHECK_MODE=off である';

function sceneOf(world) {
  if (!world.scene || !world.scene.history) {
    world.scene = steps.extend(world.scene && world.scene.aborts ? world.scene : a.create(world.root));
    if ((world.flags || {}).RAPID_CROSSCHECK_MODE === 'off') {
      world.scene.mode = 'off';
    }
  }
  return world.scene;
}

steps.register(cucumber, ['trace-rerun-lineage-by-parent-run-id', 'tune-hang-detect-limit-per-job']
  .map((name) => path.join(__dirname, '..', `${name}.feature`)), { sceneOf, except: (text) => text === MODE_OFF });
