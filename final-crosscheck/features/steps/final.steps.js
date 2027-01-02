// tier BDD(③)step definition。確報クロスチェックの 5 つの UC(依頼の登録と待機・依頼の取り出し・比較の実行・結果の中継・結果の確認)。
// 2 コマンドと validate-config.sh を実プロセスとして起動し、終了コード・出力・実行ログ・管理 DB の行・比較ツールの受け取った引数を見る。
// step の本体は support/final-steps.js、一時ディレクトリと一時 PostgreSQL の扱いは support/final-scene.js。
'use strict';
const cucumber = require('@cucumber/cucumber');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const pg = require('../../../facade/features/steps/support/temp-postgres');
const c = require('./support/final-scene');
const steps = require('./support/final-steps');

cucumber.Before(function () {
  this.root = fs.mkdtempSync(path.join(os.tmpdir(), 'final-crosscheck-'));
  this.scene = c.create(this.root);
});

cucumber.BeforeStep(function ({ pickleStep }) {
  this.stepText = pickleStep.text;
});

cucumber.After(function () {
  c.cleanup(this.scene);
  fs.rmSync(this.root, { recursive: true, force: true });
});

cucumber.AfterAll(pg.stopTempPostgres);

const features = path.join(__dirname, '..');
steps.register(cucumber, fs.readdirSync(features).filter((name) => name.endsWith('.feature')).map((name) => path.join(features, name)), {
  sceneOf: (world) => world.scene,
});
