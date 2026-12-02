// The first profile, made by the operator in the release image: from an empty DATA_DIR to a paired
// app, then pairing again with the profile there and with several. Before (2026-12-02), an empty
// DATA_DIR stopped pair.mjs with "No single match" and nothing in the image could make a profile.
//
// The image is the Dockerfile's last stage: its COPY lines say which files it holds, and those (and
// only those) are put in a temp folder and run from there.
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const API = path.join(path.dirname(new URL(import.meta.url).pathname), '..');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'mysleep-first-'));
const APP = path.join(tmp, 'app'), DATA = path.join(tmp, 'data');
const PORT = 20000 + Math.floor(Math.random() * 20000);
const ORIGIN = 'https://sleep.example.test:8443';
const base = `http://127.0.0.1:${PORT}`;
let proc;
after(() => { proc?.kill(); fs.rmSync(tmp, { recursive: true, force: true }); });

/** The files of the image's last stage, copied as its COPY lines say. */
function releaseImage() {
  const lines = fs.readFileSync(path.join(API, 'Dockerfile'), 'utf8').split('\n');
  const last = lines.findLastIndex(l => /^FROM /.test(l));
  for (const l of lines.slice(last).filter(l => /^COPY /.test(l))) {
    const words = l.trim().split(/\s+/).slice(1).filter(w => !w.startsWith('--'));
    const dest = path.join(APP, words.pop());
    for (const src of words) {
      const rel = src.replace(/^\/app\//, '');
      fs.mkdirSync(dest, { recursive: true });
      fs.copyFileSync(path.join(API, rel), path.join(dest, path.basename(rel)));
    }
  }
}

async function start() {
  proc = spawn('node', ['server.js'], { cwd: APP, env: { ...process.env, DATA_DIR: DATA, PORT: String(PORT), ORIGIN }, stdio: 'ignore' });
  for (let i = 0; i < 50; i++) {
    try { if ((await fetch(base + '/api/health')).ok) return; } catch {}
    await new Promise(r => setTimeout(r, 100));
  }
  throw new Error('server did not start');
}
async function stop() { const p = proc; proc = null; p.kill(); await new Promise(r => p.once('exit', r)); }

/** docker compose exec -T api node scripts/pair.mjs …, as the operator runs it. */
const pair = (...args) => spawnSync('node', ['scripts/pair.mjs', ...args], { cwd: APP, env: { ...process.env, DATA_DIR: DATA, PORT: String(PORT), ORIGIN }, encoding: 'utf8' });
const tokenOf = out => {
  const u = new URL(out.trim());
  assert.equal(u.protocol, 'mysleepnight:');
  assert.equal(u.searchParams.get('server'), ORIGIN);
  // the profile, so the phone keeps each profile's nights apart
  assert.ok(users().some(p => p.id === u.searchParams.get('profile')), 'the link names the profile');
  return u.searchParams.get('token');
};
const sync = (token, changes = [], since = 0) => fetch(base + '/api/sync', {
  method: 'POST', headers: { authorization: 'Bearer ' + token, 'content-type': 'application/json' }, body: JSON.stringify({ since, changes })
});
const users = () => JSON.parse(fs.readFileSync(path.join(DATA, 'db.json'), 'utf8')).users;

test('the first profile is made by the operator in the release image, and pairing again keeps it and its nights', async () => {
  releaseImage();
  assert.ok(fs.existsSync(path.join(APP, 'scripts', 'pair.mjs')), 'the image has pair.mjs');
  await start();

  // an empty DATA_DIR: no profile to pair, and the operator is told how to make one
  const none = pair();
  assert.equal(none.status, 1);
  assert.match(none.stderr, /--create <name>/);

  // the first profile, and the app paired with it
  const first = pair('--create', 'Me');
  assert.equal(first.status, 0, first.stderr);
  const t1 = tokenOf(first.stdout);
  assert.equal((await sync(t1, [{ kind: 'night', id: '2026-12-01', ts: 5, data: { asleepMin: 400 } }])).status, 200);
  assert.deepEqual(users().map(u => u.name), ['Me']);

  // again for the same profile: the same profile, its night still there, the old token replaced
  const again = pair('--create', 'Me');
  assert.equal(again.status, 0, again.stderr);
  const t2 = tokenOf(again.stdout);
  assert.equal(users().length, 1);
  assert.equal((await sync(t1)).status, 401);
  assert.deepEqual((await (await sync(t2)).json()).changes.map(c => c.id), ['2026-12-01']);
  assert.equal(pair('Me').status, 0);   // by name, once it exists

  // a second profile: pairing must then say which, and each sees only its own nights
  const other = pair('--create', 'Other');
  assert.equal(other.status, 0, other.stderr);
  assert.deepEqual((await (await sync(tokenOf(other.stdout))).json()).changes, []);
  const which = pair();
  assert.equal(which.status, 1);
  assert.match(which.stderr, /Me/); assert.match(which.stderr, /Other/);
  const me = pair('Me');
  assert.equal(me.status, 0, me.stderr);
  assert.deepEqual((await (await sync(tokenOf(me.stdout))).json()).changes.map(c => c.id), ['2026-12-01']);

  // a restart keeps both profiles and the history
  await stop(); await start();
  assert.deepEqual(users().map(u => u.name), ['Me', 'Other']);
  assert.equal(pair('--create').status, 1);   // a name is needed
  const after = pair('Me');
  assert.deepEqual((await (await sync(tokenOf(after.stdout))).json()).changes.map(c => c.id), ['2026-12-01']);
});
