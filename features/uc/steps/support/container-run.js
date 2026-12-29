// コンテナで動かす Scenario の補助(UC BDD と ATDD の step が共有する。step も hook も登録しない)。
// コンテナの操作コマンドは podman のスタブにする(テストの環境でコンテナを作れるとは限らないため)。スタブは relay-gate.sh が渡した
// 引数を記録し、渡された環境変数だけを持つ別のプロセスとして、--entrypoint の番人を本物のまま起動する。/opt/relay-gate は、
// リポジトリ(コマンドを同梱した構成では、組み立てた写し)に読み替える。本物の Podman と Docker での確認は手作業で行う。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const h = require('./facade-harness');
const live = require('./live-run');

const ENTRYPOINT = path.join(h.FACADE_HOME, 'bin', 'entrypoint.sh');
const CONTAINERFILE = path.join(h.REPO_ROOT, 'container', 'Containerfile');
const GUIDE = path.join(h.REPO_ROOT, 'docs', 'guide', 'container-images.md');
const BLUE_ONLY = 'BLUE_MODE=foreground GREEN_MODE=off RAPID_CROSSCHECK_MODE=off';
const PARALLEL = 'BLUE_MODE=foreground GREEN_MODE=background RAPID_CROSSCHECK_MODE=off';

const PODMAN_STUB = `#!/usr/bin/env bash
state="$(dirname "$0")/containers"
mkdir -p "$state"
case "$1" in
  run)
    shift
    name=""; entry=""; detach=false; envs=()
    while [[ "$1" == --* ]]; do
      printf '%s\\n' "$1" >>"$state/args"
      case "$1" in
        --name) name="$2"; shift ;;
        --detach) detach=true ;;
        --env=*) envs+=("\${1#--env=}") ;;
        --entrypoint=*) entry="\${1#--entrypoint=}" ;;
      esac
      shift
    done
    printf '%s\\n' "image=$1" >>"$state/args"
    shift
    command=(env -i PATH="$PATH" CONTAINER="$name" "\${envs[@]}" "\${entry/#\\/opt\\/relay-gate/@LAYOUT@}" "$@")
    if [ "$detach" = true ]; then
      setsid "\${command[@]}" </dev/null >/dev/null 2>&1 &
      echo "$!" >"$state/$name"
      exit 0
    fi
    echo "$$" >"$state/$name"
    exec "\${command[@]}"
    ;;
  inspect)
    pid="$(cat "$state/\${!#}" 2>/dev/null)"
    kill -0 "$pid" 2>/dev/null || pid=0
    case "$*" in
      *State.Pid*) [ "$pid" != 0 ] || exit 1; echo "$pid" ;;
      *) if [ "$pid" != 0 ]; then echo true; else echo false; fi ;;
    esac
    ;;
esac
`;

function binDir(world) {
  return path.join(world.root, 'container-bin');
}

// podman のスタブを dir に置く
function installPodman(dir, layout = h.REPO_ROOT) {
  h.writeExecutable(path.join(dir, 'podman'), PODMAN_STUB.replace('@LAYOUT@', layout));
}

// relay-gate.env をコンテナの設定にし、podman のスタブを PATH の先頭に置く
function useContainers(world, layout = h.REPO_ROOT) {
  installPodman(binDir(world), layout);
  fs.mkdirSync(path.join(world.root, 'launcher'), { recursive: true });
  fs.writeFileSync(path.join(world.root, 'launcher', 'relay-gate.env'),
    'LAUNCH_WITH=podman\nRELAY_GATE_IMAGE=relay-gate:1\nJOB_IMAGE=job:1\nVERIFICATION=on\n');
  world.containers = true;
}

function env(world) {
  const result = h.launchEnv(world);
  return world.containers ? { ...result, PATH: `${binDir(world)}:${result.PATH}` } : result;
}

function startRelayGate(world, args = ['JOB001']) {
  world.containerRun = live.start(world, h.deployLauncher(world), args, env(world));
  return world.containerRun;
}

// 番人を、最初のプロセスの代わりに直接起動する
function startEntrypoint(world, args = ['JOB001'], entrypoint = ENTRYPOINT) {
  world.containerRun = live.start(world, entrypoint, args, env(world));
  return world.containerRun;
}

async function finish(world) {
  world.result = await world.containerRun.done;
  world.containerRunId = live.runIds(world).at(-1);
  return world.result;
}

function roleFile(world, name, role = 'blue') {
  const file = path.join(world.artifactRoot, 'facade', live.runIds(world).at(-1), role, name);
  return fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null;
}

function defineJob(world, flags, blue, green = ['exit 0']) {
  live.setStandardFlags(h, world, flags);
  live.writeImpl(world, 'blue', blue);
  live.writeImpl(world, 'green', green);
}

// 番人のもとで、合図を待つ blue の実装が動いている状態にする
function startWaitingBlue(world, body = [live.WAIT_FOR_GO, 'echo done', 'exit 5']) {
  defineJob(world, BLUE_ONLY, body);
  startEntrypoint(world);
  live.waitStarted(world, 'blue');
  live.waitUntil(() => roleFile(world, 'impl-process.txt') !== null, 'impl-process.txt');
}

function killByCommand(world, script) {
  const pids = live.pidsOf(`/${script} .*--run-id ${live.runIds(world).at(-1)} `);
  assert.ok(pids.length > 0, `${script} should be running`);
  pids.forEach((pid) => process.kill(pid, 'SIGKILL'));
}

function killFacade(world) {
  killByCommand(world, 'presentation/facade.sh');
}

function killRunner(world) {
  killByCommand(world, 'standard[-_]runner.sh');
}

// 名前のコンテナの中のプロセスを、すべて強制終了する
function killContainer(name) {
  for (const pid of fs.readdirSync('/proc').filter((entry) => /^\d+$/.test(entry))) {
    try {
      if (fs.readFileSync(`/proc/${pid}/environ`, 'utf8').split('\0').includes(`CONTAINER=${name}`)) {
        process.kill(Number(pid), 'SIGKILL');
      }
    } catch {
      // 先に終わった、またはほかの利用者のプロセス
    }
  }
}

function assertInterrupted(world, status) {
  const lines = world.result.stderr.split('\n').filter((line) => line.startsWith('error: relay interrupted; output is kept '));
  assert.equal(lines.length, 1, world.result.stderr);
  assert.ok(lines[0].endsWith(` path: ${path.join(world.artifactRoot, 'facade', world.containerRunId, 'blue')}`), lines[0]);
  assert.equal(world.result.status, status, world.result.stderr);
}

function assertAborted(world) {
  const group = live.implementationGroup(world, world.containerRunId, 'blue');
  assert.ok(!live.groupAlive(group), 'the implementation should be stopped');
  assert.notEqual(roleFile(world, 'aborted.txt'), null);
  assert.equal(world.result.status, 6, world.result.stderr);
  assert.match(world.result.stderr.trimEnd().split('\n').at(-1), /^relay-gate: status=aborted /);
}

// ---- 使うコマンドの確認の行 ----

// 確認の行(sh -c '...' check)。ガイドと Containerfile のひな形が同じ行を持つことも確かめる
function checkLine() {
  const pattern = /^(?:RUN )?(sh -c 'm=;.*' check)(?: \$\{EXTRA_COMMANDS\})?$/m;
  const [guide, template] = [GUIDE, CONTAINERFILE].map((file) => fs.readFileSync(file, 'utf8').match(pattern)[1]);
  assert.equal(guide, template);
  return guide;
}

function commandList() {
  return checkLine().match(/for c in (.*?) "\$@"/)[1].split(' ');
}

// 一覧のコマンドのうち missing に挙げたものだけが無い PATH で、確認の行を実行する
function runCheck(world, missing) {
  const bin = path.join(world.root, 'server-bin');
  fs.mkdirSync(bin, { recursive: true });
  for (const name of commandList().filter((command) => !missing.includes(command)).concat('sh')) {
    const found = spawnSync('sh', ['-c', `command -v ${name}`], { encoding: 'utf8' }).stdout.trim();
    assert.ok(found.startsWith('/'), `environment: ${name} not found on PATH`);
    fs.symlinkSync(found, path.join(bin, name));
  }
  const proc = spawnSync('/bin/sh', ['-c', checkLine()], { encoding: 'utf8', env: { PATH: bin } });
  world.check = { status: proc.status, stdout: proc.stdout, stderr: proc.stderr };
}

// コマンドを同梱した構成(tools/bin がある)の relay-gate を組み立てる。同梱した setsid は、使われたことを残してから本物を動かす
function bundledLayout(world) {
  const layout = path.join(world.root, 'bundled');
  for (const dir of ['bin', 'lib', 'runners', 'src']) {
    fs.cpSync(path.join(h.FACADE_HOME, dir), path.join(layout, 'facade', dir), { recursive: true });
  }
  const found = spawnSync('sh', ['-c', 'command -v setsid'], { encoding: 'utf8' }).stdout.trim();
  h.writeExecutable(path.join(layout, 'tools', 'bin', 'setsid'), `#!/bin/sh\n: >"$0.used"\nexec ${found} "$@"\n`);
  return layout;
}

// 同梱したコマンドを使って動き、実装から見える PATH は元の値であること
function assertOriginalPath(world) {
  assert.ok(fs.existsSync(path.join(world.root, 'bundled', 'tools', 'bin', 'setsid.used')), 'the bundled setsid should be used');
  assert.equal(world.result.stdout, `${env(world).PATH} unset\n`, world.result.stderr);
}

module.exports = {
  BLUE_ONLY, PARALLEL, binDir, installPodman, useContainers, env, startRelayGate, startEntrypoint, finish, roleFile, defineJob, startWaitingBlue,
  killFacade, killRunner, killContainer, assertInterrupted, assertAborted, checkLine, commandList, runCheck, bundledLayout, assertOriginalPath,
};
