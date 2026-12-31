#!/usr/bin/env bats

# 表を作る SQL(ops/migrations/)が、契約の表定義とずれていないことの確認

@test "migrations_表の定義の場合_契約と同じ列と主キーと取りうる値であること" {
	local root="$BATS_TEST_DIRNAME/../.."
	run node - "$root/packages/contracts/management-db/schema.json" "$root/ops/migrations/0001_create_tables.sql" <<'JS'
const fs = require('node:fs');
const schema = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const sql = fs.readFileSync(process.argv[3], 'utf8');
const types = { string: 'text', text: 'text', integer: 'integer', datetime: 'timestamp' };
const problems = [];
const names = [...sql.matchAll(/^CREATE TABLE (\w+) \($/gm)].map((m) => m[1]);
if (names.sort().join() !== schema.tables.map((t) => t.name).sort().join()) problems.push(`tables: ${names}`);
for (const table of schema.tables) {
  const body = (sql.match(new RegExp(`^CREATE TABLE ${table.name} \\(\\n([\\s\\S]*?)\\n\\);`, 'm')) || ['', ''])[1];
  const actual = body.split('\n').map((line) => line.trim().replace(/,$/, '')).filter((line) => !line.startsWith('FOREIGN KEY'));
  const expected = table.columns.map((c) => `${c.name} ${types[c.type]}${c.nullable ? '' : ' NOT NULL'}${Array.isArray(c.enum) ? ` CHECK (${c.name} IN (${c.enum.map((v) => `'${v}'`).join(', ')}))` : ''}`);
  expected.push(`PRIMARY KEY (${table.primary_key.join(', ')})`);
  if (actual.join('\n') !== expected.join('\n')) problems.push(table.name);
}
if (problems.length > 0) {
  console.log(problems.join('\n'));
  process.exit(1);
}
JS
	echo "$output"
	[ "$status" -eq 0 ]
}
