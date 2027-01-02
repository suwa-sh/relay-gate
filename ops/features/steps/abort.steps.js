// tier BDD(③)step definition。UC「現在状態を確認して停止確認に応答する」「実行を ABORTED へ遷移させる」。
// abort-*.sh を実プロセスとして(端末からの操作は擬似端末で)起動し、出力・成果物・管理 DB・プロセスを見る。step の本体は support/abort-steps.js。
// 一時ディレクトリは list-unsettled-anomalies.steps.js の Before / After が、一時 PostgreSQL は patrol.steps.js の AfterAll が片付ける。
'use strict';
const cucumber = require('@cucumber/cucumber');
const path = require('node:path');
const a = require('./support/abort-scene');
const steps = require('./support/abort-steps');
const otherContainer = require('./support/abort-other-container');

function sceneOf(world) {
  if (!world.scene.aborts) {
    world.scene = a.create(world.root);
  }
  return world.scene;
}

steps.register(cucumber, ['confirm-current-status-and-answer-stop-prompt', 'transition-execution-to-aborted']
  .map((name) => path.join(__dirname, '..', `${name}.feature`)), { sceneOf, except: (text) => otherContainer.TEXTS.some((own) => text.startsWith(own)) });
otherContainer.register(cucumber);
