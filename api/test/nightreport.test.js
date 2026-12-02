// Which log scripts/fetch-debug.sh reports on (night-report.mjs --in debug [night]), from local files,
// no SSH. Before (2026-12-02) "the newest .json" took the server's newer note beside the log
// (<night>.meta.json) or a copy from the iPhone (debug/ios/), and the report failed with
// "log.events is not iterable". Only the server's logs, <uid>/<YYYY-MM-DD>.json, are chosen.
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const script = path.join(path.dirname(new URL(import.meta.url).pathname), '../../scripts/night-report.mjs');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'mysleep-report-'));
after(() => fs.rmSync(tmp, { recursive: true, force: true }));
// a tool of the Mac's (scripts/ at the top of the repo): not in the API image, where these are skipped
const skip = !fs.existsSync(script) && 'scripts/night-report.mjs is not here (the API image)';
const report = (...args) => spawnSync('node', [script, '--in', ...args], { encoding: 'utf8' });
const log = night => JSON.stringify({ night, start: Date.parse(night + 'T21:00:00Z'), final: true, env: { app: 'native' }, events: [[0, 'start', {}], [60000, 'finish', {}]] });
function put(dir, name, text, age) {
  fs.mkdirSync(path.dirname(path.join(dir, name)), { recursive: true });
  fs.writeFileSync(path.join(dir, name), text);
  const t = new Date(Date.now() - age * 1000); fs.utimesSync(path.join(dir, name), t, t);
}

test('the newest server log is reported, not the note beside it nor a copy from the iPhone', { skip }, () => {
  const dir = path.join(tmp, 'debug');
  put(dir, 'uid1/2026-11-29.json', log('2026-11-29'), 300);
  put(dir, 'uid1/2026-11-30.json', log('2026-11-30'), 200);
  put(dir, 'uid1/2026-11-30.meta.json', JSON.stringify({ night: '2026-11-30', size: 10 }), 100);
  put(dir, 'ios/2026-12-01_1796166000000.json', log('2026-12-01'), 50);
  put(dir, 'ios/Documents/2026-12-01_1796166000001.json', log('2026-12-01'), 40);
  const r = report(dir);
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /== .*uid1\/2026-11-30\.json\n/);
  assert.match(r.stdout, /night 2026-11-30 /);
  const named = report(dir, '2026-11-29');
  assert.equal(named.status, 0, named.stderr);
  assert.match(named.stdout, /== .*uid1\/2026-11-29\.json\n/);
});

test('no log, or none for the night named: said so, not a stack trace', { skip }, () => {
  const empty = path.join(tmp, 'empty'); fs.mkdirSync(empty);
  const none = report(empty);
  assert.equal(none.status, 1);
  assert.match(none.stderr, /No night log/);
  const dir = path.join(tmp, 'debug');
  const missing = report(dir, '2026-01-01');
  assert.equal(missing.status, 1);
  assert.match(missing.stderr, /No night log for 2026-01-01/);
});
