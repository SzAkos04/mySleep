// dev-session.mjs (scripts/dev-local.sh runs it) and a db.json it cannot read. Before (2026-12-02) a
// truncated db.json read as "no profiles", and --create Test wrote a new one over it: every profile gone.
// It starts empty only when there is no db.json; any other trouble stops it, the file left as it was.
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const script = path.join(path.dirname(new URL(import.meta.url).pathname), '../scripts/dev-session.mjs');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'mysleep-devsession-'));
after(() => fs.rmSync(tmp, { recursive: true, force: true }));
const run = (dir, ...args) => spawnSync('node', [script, ...args], { env: { ...process.env, DATA_DIR: dir }, encoding: 'utf8' });

test('a db.json that cannot be read stops dev-session, and is left byte for byte', () => {
  const dir = path.join(tmp, 'broken'); fs.mkdirSync(dir);
  const bytes = Buffer.from('{"users":[{"id":"abc","name":"Me","created":"2026-11-01T00:00:00Z"},{"id":"de');
  fs.writeFileSync(path.join(dir, 'db.json'), bytes);
  for (const args of [['--create', 'Test'], ['Test'], []]) {
    const r = run(dir, ...args);
    assert.notEqual(r.status, 0, args.join(' '));
    assert.match(r.stderr, /db\.json/);
    assert.deepEqual(fs.readFileSync(path.join(dir, 'db.json')), bytes, args.join(' '));
  }
});

test('an empty data dir: --create makes the first profile', () => {
  const dir = path.join(tmp, 'empty');
  const r = run(dir, '--create', 'Test');
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /^sleepsid=/);
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir, 'db.json'), 'utf8')).users.map(u => u.name), ['Test']);
  assert.equal(run(dir, 'Test').status, 0);
});
