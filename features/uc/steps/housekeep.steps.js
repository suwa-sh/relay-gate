// UC BDD(②)step definition。UC「保持日数を過ぎた終了済みの実行と確報比較依頼を判定する」「成果物と管理 DB の履歴を削除する」。
// 設定の検査は本物の validate-config.sh、業務ジョブの起動は本物の relay-gate.sh を動かす。ほかの step の本体は
// ops/features/steps/support/housekeep-steps.js(tier BDD と共有)。
// World と Before / After は configure-feature-flags.steps.js のもの、後始末と一時 PostgreSQL の停止は
// select-slot-mode-and-launch-runners.steps.js の After / AfterAll、scene の後始末は list-unsettled-anomalies.steps.js の After を使う。
'use strict';
const cucumber = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const YAML = require('yaml');
const facade = require('./support/facade-harness');
const live = require('./support/live-run');
const verification = require('../../../facade/features/steps/support/verification');
const h = require('../../../ops/features/steps/support/housekeep-scene');
const steps = require('../../../ops/features/steps/support/housekeep-steps');

const { Given, When, Then } = cucumber;
const VALIDATE = path.join(facade.FACADE_HOME, 'bin/validate-config.sh');
const CONTRACT = path.join(facade.REPO_ROOT, 'docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml');

function sceneOf(world) {
  if (!world.scene) {
    world.scene = h.create(world.root, { artifactRoot: path.join(world.root, 'artifacts'), configDir: world.configDir });
  }
  return world.scene;
}

// このファイルの下で受け持つ
const OWN = [
  'housekeep.env に HOUSEKEEP_RETENTION_DAYS=<value> がある', 'validate-config.sh ', 'stdout に retention_days=- ',
  'ジョブスケジューラが', 'CLI 契約の config_files', 'housekeep.env の owner', '基盤適用設計者', 'housekeep.env のキー', 'キーは ',
];
steps.register(cucumber, ['judge-expired-executions', 'delete-expired-history'].map((name) => ({
  file: path.join(__dirname, '..', `${name}.feature`),
})), { sceneOf, except: (text) => OWN.some((start) => text.startsWith(start)) });

// ---- 設定の検査 ----

Given(/^housekeep\.env に (HOUSEKEEP_RETENTION_DAYS=\S+) がある$/, function (line) {
  sceneOf(this).retention = line;
});

When(facade.literal('validate-config.sh --housekeep $RELAY_GATE_CONFIG_DIR/housekeep.env を実行する'), function () {
  h.prepare(this.scene);
  h.record(this.scene, spawnSync(VALIDATE, ['--housekeep', path.join(this.configDir, 'housekeep.env')], { encoding: 'utf8' }));
});

Then(facade.literal('stdout に retention_days=- と status=invalid と violations=1 が出る'), function () {
  assert.deepEqual(this.scene.result.stdoutLines.slice(2), ['retention_days=-', 'status=invalid', 'violations=1'], h.dump(this.scene));
});

// ---- 業務ジョブの起動 ----

When(facade.literal('ジョブスケジューラが relay-gate.sh JOB001 20261128 を起動して終了コード 0 で終わる'), { timeout: 60000 }, function () {
  facade.startManagementDb(this);
  h.database(this.scene, this.db);
  h.prepare(this.scene);
  const before = Object.keys(this.scene.runs);
  facade.setFlags(this, 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=background');
  facade.supplementFlags(this);
  facade.runRelayGate(this, ['JOB001', '20261128'], { backgroundHeld: true });
  facade.assertExit(this, 0);
  const started = this.runIds.filter((runId) => !before.includes(runId));
  assert.equal(started.length, 1, `one new run is expected: ${this.runIds}`);
  live.waitUntil(() => verification.statusHistory(this.db, started[0]).includes('COMPLETED'), 'the new run to be registered');
});

// ---- 設定の項目 ----

Given(facade.literal('CLI 契約の config_files に housekeep.env がある'), function () {
  this.contract = YAML.parse(fs.readFileSync(CONTRACT, 'utf8')).config_files.find((file) => file.file === 'housekeep.env');
  assert.ok(this.contract);
});

When(/^housekeep\.env の ?(?:owner |キー)を確認する$/, function () {
  // housekeep.sh がこの設定を受け付け、契約に無いキーだけを知らないと言う
  Object.assign(sceneOf(this), { retention: 'HOUSEKEEP_RETENTION_DAYS=90', connRef: `HOUSEKEEP_DB_CONN_REF=${h.CONN_REF}`, envExtra: ['DB_USER=ops'] });
  h.housekeep(this.scene);
  assert.deepEqual(this.scene.result.lines, ['warn: unknown key key=DB_USER path: /etc/relay-gate/housekeep.env'], h.dump(this.scene));
});

Then(facade.literal('基盤適用設計者(設定所有区分: ハウスキープ設定)である'), function () {
  assert.match(this.contract.owner, /^基盤適用設計者\(設定所有区分: ハウスキープ設定/);
});

Then(facade.literal('キーは HOUSEKEEP_RETENTION_DAYS と HOUSEKEEP_DB_CONN_REF だけで、HOUSEKEEP_DB_CONN_REF は接続情報の参照名であり、パスワードなどの認証情報の値を置くキーは無い'), function () {
  assert.deepEqual(this.contract.keys.map((key) => key.name), ['HOUSEKEEP_RETENTION_DAYS', 'HOUSEKEEP_DB_CONN_REF']);
  assert.match(this.contract.keys[1].description, /参照名/);
});
