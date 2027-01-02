// ATDD(①)step definition。確報クロスチェック。
//   SPEC-006-01-1・2 / SPEC-006-02-1〜4 / SPEC-006-03-1・2 / SPEC-006-04-1・2 / SPEC-007-03-1 / SPEC-011-03-1 / SPEC-004-04-9
// 本物の runner・worker・validate-config.sh を、一時 PostgreSQL と本物の比較ツールのスクリプトで動かす(final-crosscheck/features/steps/support/final-scene.js)。
// 速報の受け入れ条件と同じ文は rapid-crosscheck.steps.js が定義し、確報の Scenario では、ここの Before が World に置いた処理(finalSteps)を使う。
// World と、そのほかの後始末は、ほかの ATDD の step と同じ(list-unsettled-anomalies.steps.js の冒頭)。
'use strict';
const { Given, When, Then, Before, After } = require('@cucumber/cucumber');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const YAML = require('yaml');
const { literal } = require('../../uc/steps/support/facade-harness');
const pg = require('../../../facade/features/steps/support/temp-postgres');
const c = require('../../../final-crosscheck/features/steps/support/final-scene');
const { assertColumns, assertNotIn } = require('../../../final-crosscheck/features/steps/support/final-steps');

const T = { timeout: 60000 };
const CONTRACT = path.join(__dirname, '../../../docs/specs/latest/_cross-cutting/api/cli-command-contract.yaml');
const RUNNER = 'final-crosscheck-runner.sh';
const WORKER = 'final-crosscheck-worker.sh';
const OUT = { stdout: ' diff_count=2\n\t- TABLE_A,差分\n\n', stderr: 'warn: two rows differ\n' };
const STATES = ['SUCCEEDED', 'FAILED', 'ABORTED'];

function sceneOf(world) {
  if (!world.finalScene) {
    world.finalScene = c.create(world.root);
    world.finalScene.env.FINAL_POLL_INTERVAL_SEC = '1';
  }
  return world.finalScene;
}

function useTool(scene, options, args = '') {
  c.writeTool(scene, 'final.sh', { ...OUT, ...options });
  scene.env.FINAL_COMPARE_COMMAND = `/opt/compare/final.sh${args}`;
}

const work = (scene) => c.exec(scene, WORKER, ['--once', '--worker-id', 'final-worker-01']);

// 本物の runner に登録させ、本物の worker に処理させて、runner の応答まで見届ける
async function runThrough(scene, ending = null) {
  const run = c.start(scene, RUNNER, []);
  await c.until(() => run.status !== undefined || c.rows(scene).length > 0, 'the runner to register a request');
  if (ending) {
    c.update(scene, c.latest(scene).final_crosscheck_id, ending);
  } else {
    await work(scene);
  }
  scene.reply = await run.done;
  return scene.reply;
}

const SHARED = {
  '比較ツールの起動に失敗した': function () {
    c.insert(sceneOf(this));
    this.finalScene.env.FINAL_COMPARE_COMMAND = '/opt/compare/missing.sh';
  },
  'worker が依頼を処理する': function () {
    return work(this.finalScene);
  },
  '依頼は FAILED で終端し、error_summary に起動失敗の理由が残る': function () {
    const request = c.latest(this.finalScene);
    assert.equal(request.status, 'FAILED', c.dump(this.finalScene));
    assert.ok(request.completed_at);
    assert.equal(request.error_summary, 'launch failed');
  },
  'worker が依頼を処理した': async function () {
    const scene = sceneOf(this);
    c.insert(scene);
    this.before = fs.readdirSync(this.root, { recursive: true }).sort();
    await work(scene);
    assert.equal(c.latest(scene).status, 'SUCCEEDED', c.dump(scene));
  },
  // 残るのは、テストが置いた設定・接続の情報・比較ツールの控えと、実行ログだけ
  'worker が書いたファイルは無い': function () {
    const known = /^(final-config\/final-crosscheck\.env|final-pg-service\.conf|final-log(\/.*)?|opt\/compare\/stub-ok\.sh.*)$/;
    const added = fs.readdirSync(this.root, { recursive: true }).filter((name) => !this.before.includes(name) && !known.test(name));
    assert.deepEqual(added, []);
    assert.deepEqual(fs.readdirSync(this.finalScene.artifactRoot, { recursive: true }), ['facade']);
  },
  '引数の一覧を確認する': function () {
    this.args = YAML.parse(fs.readFileSync(CONTRACT, 'utf8')).commands.find((command) => command.name === RUNNER).args;
  },
  '管理 DB を確認する': async function () {
    c.insertRapidRows(this.finalScene, 1);
    await runThrough(this.finalScene);
  },
};

Before({ tags: '@atdd_SPEC-006-01-2 or @atdd_SPEC-006-02-3 or @atdd_SPEC-006-02-4 or @atdd_SPEC-006-04-1' }, function () {
  this.finalSteps = SHARED;
});

After(function () {
  if (this.finalScene) {
    c.cleanup(this.finalScene);
  }
});

// ---- 依頼の登録と待機(SPEC-006-01) ----

Given(literal('ジョブスケジューラが確報ジョブを引数なしで起動'), function () {
  useTool(sceneOf(this), {});
});

When(literal('runner が起動する'), T, async function () {
  const scene = this.finalScene;
  const run = c.start(scene, RUNNER, []);
  await c.until(() => c.logs(scene).filter((line) => line.includes('INFO polling ')).length >= 2 || run.status !== undefined, 'the runner to poll twice');
  this.waiting = { status: run.status, rows: c.rows(scene) };
  await work(scene);
  this.reply = await run.done;
});

Then(literal('final_crosscheck_request が REQUESTED で 1 件登録され、runner は終端状態まで待機する'), function () {
  assert.equal(this.waiting.status, undefined, c.dump(this.finalScene));
  assert.deepEqual(this.waiting.rows.map((row) => row.status), ['REQUESTED']);
  assert.equal(c.rows(this.finalScene).length, 1);
  assert.equal(c.latest(this.finalScene).status, 'SUCCEEDED');
  assert.equal(this.reply.status, 0);
});

Given(literal('確報 runner の引数'), function () {
  sceneOf(this);
});

Then(literal('business_date や対象カタログの版を渡す引数は無い'), T, async function () {
  assert.ok(this.args.every((arg) => !/date|catalog/.test(JSON.stringify(arg.name))), JSON.stringify(this.args));
  for (const option of ['--business-date=20260830', '--catalog-version=1', '20260830']) {
    const result = await c.exec(this.finalScene, RUNNER, [option]);
    assert.equal(result.status, 2, c.dump(this.finalScene));
  }
  assert.deepEqual(c.rows(this.finalScene), []);
});

// ---- 比較の実行(SPEC-006-02) ----

Given(literal('REQUESTED の確報比較依頼'), function () {
  c.insert(sceneOf(this));
});

When(literal('worker が claim して比較を完了する'), T, async function () {
  this.ended = [];
  for (const exit of [0, 3]) {
    useTool(this.finalScene, { exit });
    if (c.latest(this.finalScene).status !== 'REQUESTED') {
      c.insert(this.finalScene, { final_crosscheck_id: '20260831T210000-final-00000001', requested_at: '2026-08-31T21:00:00' });
    }
    await work(this.finalScene);
    this.ended.push(c.latest(this.finalScene));
  }
});

Then(literal('依頼に stdout・stderr・exitcode が保存され、exitcode=0 で SUCCEEDED、非 0 で FAILED になる'), function () {
  assert.deepEqual(this.ended.map((row) => [row.status, row.exit_code, row.stdout, row.stderr]), [
    ['SUCCEEDED', 0, OUT.stdout, OUT.stderr], ['FAILED', 3, OUT.stdout, OUT.stderr],
  ]);
});

Given(literal('確報の起動コマンドが設定に 1 行で定義されている'), function () {
  const scene = sceneOf(this);
  c.insert(scene);
  useTool(scene, {}, ' --full {job_id} $HOME *');
});

When(literal('worker が依頼を claim する'), T, function () {
  return work(this.finalScene);
});

Then(literal('その 1 行がそのまま起動され、依頼レコードと自分の設定以外の入力(対象カタログのファイルなど)を読まない'), function () {
  const scene = this.finalScene;
  assert.deepEqual(c.toolArgs(scene, 'final.sh'), ['--full', '{job_id}', '$HOME', '*']);
  assert.deepEqual(fs.readdirSync(scene.configDir), ['final-crosscheck.env']);
  assert.deepEqual(fs.readdirSync(scene.artifactRoot, { recursive: true }), ['facade']);
  assert.equal(c.latest(scene).status, 'SUCCEEDED', c.dump(scene));
});

// ---- 応答(SPEC-006-03、SPEC-007-03) ----

Given(literal('依頼が exitcode=3 で FAILED になった'), function () {
  useTool(sceneOf(this), { exit: 3 });
});

// 比較の途中で中止された依頼。中止のコマンドはまだ無いので、行を直接変える
Given(literal('依頼が ABORTED になった'), function () {
  this.aborted = { status: 'ABORTED', exit_code: 143, ...OUT, completed_at: '2026-08-30T21:30:00' };
  sceneOf(this);
});

When(literal('runner が応答する'), T, function () {
  return runThrough(this.finalScene, this.aborted);
});

function assertReply(scene, status) {
  assert.deepEqual([scene.reply.status, scene.reply.stdout, scene.reply.stderr], [status, OUT.stdout, OUT.stderr], c.dump(scene));
}

Then(literal('ジョブスケジューラは保存済み stdout・stderr と終了コード 3 を受け取り、それ以外の連携データを受け取らない'), function () {
  assertReply(this.finalScene, 3);
  assert.deepEqual(fs.readdirSync(this.finalScene.artifactRoot, { recursive: true }), ['facade']);
});

Then(literal('保存済み stdout・stderr・exitcode だけが返り、状態名は返らない'), function () {
  assertReply(this.finalScene, 143);
  assertNotIn({ ...this.finalScene, result: this.finalScene.reply }, STATES);
});

Given(literal('比較ツールが 3 で終了'), function () {
  useTool(sceneOf(this), { exit: 3 });
});

When(literal('確報 runner が応答する'), T, function () {
  return runThrough(this.finalScene);
});

Then(literal('依頼は FAILED、ジョブスケジューラへの終了コードは 3'), function () {
  assert.equal(c.latest(this.finalScene).status, 'FAILED');
  assertReply(this.finalScene, 3);
});

// ---- データモデル(SPEC-006-04、SPEC-011-03) ----

Given(literal('確報比較を実行する'), function () {
  useTool(sceneOf(this), {});
});

Then(literal('rapid_run / rapid_crosscheck_request は変更されず final_crosscheck_request だけが作成される'), function () {
  assert.equal(c.rows(this.finalScene).length, 1);
  assert.deepEqual(c.rapidRows(this.finalScene), this.finalScene.rapidBefore);
  assert.equal(c.latest(this.finalScene).status, 'SUCCEEDED');
});

for (const text of ['確報比較依頼のレコード', '確報依頼を登録した']) {
  Given(literal(text), T, async function () {
    const scene = sceneOf(this);
    useTool(scene, {});
    await runThrough(scene);
  });
}

When(literal('列を確認する'), function () {
  this.columns = pg.query(this.finalScene.db, "SELECT column_name FROM information_schema.columns WHERE table_name = 'final_crosscheck_requests'");
});

When(literal('final_crosscheck_request を確認する'), function () {
  this.columns = Object.keys(c.latest(this.finalScene));
});

for (const text of [
  '識別子・状態・worker_id・lease_until・時刻(requested_at / started_at / completed_at)・結果(exit_code / stdout / stderr / error_summary)だけで、business_date と対象カタログの版の列は無い',
  '識別子・状態・worker_id・lease_until・時刻・結果の列だけがあり、business_date と対象カタログの版の列は無い',
]) {
  Then(literal(text), function () {
    assertColumns(this.finalScene);
    assert.deepEqual([...this.columns].sort(), Object.keys(c.latest(this.finalScene)).sort());
  });
}

// ---- 設定の検査(SPEC-004-04-9) ----

Given(literal('確報の起動コマンドにプレースホルダが 1 つも無い'), function () {
  useTool(sceneOf(this), {}, ' --full --level 2');
});

When(literal('validate-config.sh で確報の起動コマンドの設定を検証する'), function () {
  return c.exec(this.finalScene, 'validate-config.sh', ['--final-crosscheck', '/etc/relay-gate/final-crosscheck.env']);
});

Then(literal('終了コード 0 で終了する(確報の起動コマンドにプレースホルダは要求しない)'), function () {
  assert.equal(this.finalScene.result.status, 0, c.dump(this.finalScene));
  assert.equal(this.finalScene.result.stderr, '');
});
