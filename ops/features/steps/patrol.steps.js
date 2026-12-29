// tier BDD(③)step definition。UC「background 実行の経過時間と終了状態を判定する」「ハング疑い・実行エラー・比較異常を通知する」
// 「監視記録を保存する」。
// hang-detector.sh を実プロセスとして起動し、終了コード・標準エラー・実行ログ・印を見る。step の本体は support/patrol-steps.js。
// 一時ディレクトリは list-unsettled-anomalies.steps.js の Before / After が作り、消す。
'use strict';
const cucumber = require('@cucumber/cucumber');
const path = require('node:path');
const p = require('./support/patrol-scene');
const steps = require('./support/patrol-steps');
const pg = require('../../../facade/features/steps/support/temp-postgres');

cucumber.BeforeStep(function ({ pickleStep }) {
  this.stepText = pickleStep.text;
});

cucumber.AfterAll(function () {
  pg.stopTempPostgres();
});

function sceneOf(world) {
  if (!world.scene.patrols) {
    world.scene = p.create(world.root);
  }
  return world.scene;
}

steps.register(cucumber, ['judge-background-execution-state', 'notify-detected-anomalies', 'save-monitor-records'].map((name) => ({
  file: path.join(__dirname, '..', `${name}.feature`),
})), { sceneOf });
