// 1 つの step に複数の前提・期待が並ぶ feature のための、step の登録。文から「事実」を 1 つずつ取り出して適用する。
// 取り出した残りに英数字の語が残れば失敗にする(読み落とした前提・期待を、合格にしない)。
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');

// facts: [正規表現, 動き(無ければ読み飛ばす)] の並び。上から順に、合わなくなるまで適用する
async function apply(facts, scene, text, ...extra) {
  let rest = text;
  let matched = false;
  for (const [pattern, action] of facts) {
    for (let m = rest.match(pattern); m; m = rest.match(pattern)) {
      matched = true;
      if (action) {
        await action(scene, m, ...extra);
      }
      rest = `${rest.slice(0, m.index)} ; ${rest.slice(m.index + m[0].length)}`;
    }
  }
  assert.ok(matched, `no rule covers the step: ${text}`);
  assert.ok(!/[A-Za-z0-9]{2,}/.test(rest), `the step has parts that no rule covers: ${rest}`);
}

// featureFiles: [{ file, ...prepare へ渡す値 }]
// options: tables(Given / When / Then → facts)、placeholders(Examples の列名)、sceneOf(world)、except(text)、prepare(scene, keyword, featureFile)、
//          resultOf(scene)(終了コードだけを見る step は、ほかの UC の step 定義と共有する)
function register(cucumber, featureFiles, { tables, placeholders, sceneOf, except = () => false, prepare = () => {}, resultOf }) {
  const seen = new Set();
  const holes = new RegExp(`<(?:${placeholders.join('|')})>`);
  const escape = (text) => text.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&');
  const texts = textsOf(...featureFiles.map(({ file }) => file));
  for (const featureFile of featureFiles) {
    let keyword = 'Given';
    const lines = fs.readFileSync(featureFile.file, 'utf8').split('\n');
    for (const [index, line] of lines.entries()) {
      const m = line.match(/^ +(Given|When|Then|And) (.*)$/);
      if (!m) {
        continue;
      }
      keyword = m[1] === 'And' ? keyword : m[1];
      const text = m[2];
      if (seen.has(text) || except(text)) {
        continue;
      }
      seen.add(text);
      const body = text.split(holes).map(escape).join('.*');
      // Examples の値が入る文は、ほかの step と同じ文になる値を受け持たない
      const others = holes.test(text) ? texts.filter((other) => !holes.test(other) && new RegExp(`^${body}$`).test(other)) : [];
      const pattern = `${others.map((other) => `(?!${escape(other)}$)`).join('')}${body}`;
      const current = keyword;
      const run = async (world, rows, table) => {
        const scene = sceneOf(world);
        prepare(scene, current, featureFile);
        await apply(tables[current], scene, world.stepText, rows, table);
        world.result = resultOf(scene);
      };
      // 表がある step だけ、引数を 1 つ受け取る(cucumber は引数の数を確かめる)。動きには、1 列目の値の並びと、表そのものを渡す
      const step = /^ +\|/.test(lines[index + 1] || '')
        ? function (table) { return run(this, table.raw().map((row) => row[0]).filter((row) => row !== '行'), table); }
        : function () { return run(this); };
      cucumber[keyword](new RegExp(`^${pattern}$`), { timeout: 60000 }, step);
    }
  }
}

// feature の step の文(ほかの step 定義が受け持つ文を、except で除くときに使う)
function textsOf(...files) {
  return files.flatMap((file) => [...fs.readFileSync(file, 'utf8').matchAll(/^ +(?:Given|When|Then|And) (.*)$/gm)].map((m) => m[1]));
}

module.exports = { register, textsOf };
