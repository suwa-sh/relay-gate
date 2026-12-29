// tier BDD(③)step definition。UC「保持日数を過ぎた終了済みの実行と確報比較依頼を判定する」「成果物と管理 DB の履歴を削除する」。
// housekeep.sh を実プロセスとして起動し、終了コード・出力・成果物・管理 DB の行を見る。step の本体は support/housekeep-steps.js。
// 一時ディレクトリは list-unsettled-anomalies.steps.js の Before / After が作り、消す。一時 PostgreSQL は patrol.steps.js の AfterAll が止める。
'use strict';
const cucumber = require('@cucumber/cucumber');
const path = require('node:path');
const h = require('./support/housekeep-scene');
const steps = require('./support/housekeep-steps');

function sceneOf(world) {
  if (!world.scene.results) {
    world.scene = h.create(world.root);
  }
  return world.scene;
}

steps.register(cucumber, ['judge-expired-executions', 'delete-expired-history'].map((name) => ({
  file: path.join(__dirname, '..', `${name}.feature`),
})), { sceneOf });
