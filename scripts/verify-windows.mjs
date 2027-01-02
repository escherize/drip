#!/usr/bin/env node
//
// Drives the Updated pills of the board, the list and the graph in a real browser, against a
// compiled drip binary with a database of its own in a temporary directory.
//
//   PLAYWRIGHT=/path/to/playwright/index.mjs scripts/verify-windows.mjs --bin ./drip
//
//   --port N      the port of the scratch server (default 14801)
//   --shots DIR   also save screenshots, 1440 and 390 pixels wide
//
// It stops at the first check that fails and exits 1. Takes about half a minute, most of it waiting
// for an issue to grow old enough to be filtered out.

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const args = process.argv.slice(2);
const option = (name, or) => { const at = args.indexOf(name); return at < 0 ? or : args[at + 1]; };
const bin = option('--bin'), port = option('--port', '14801'), shots = option('--shots');
if (!bin) { console.error('verify-windows: --bin is needed'); process.exit(2); }
const { chromium } = await import(process.env.PLAYWRIGHT ?? 'playwright');

const work = mkdtempSync(join(tmpdir(), 'verify-windows.')), base = `http://127.0.0.1:${port}`;
const server = spawn(resolve(bin), ['up', '--db', join(work, 'drip.db'), '--port', port], { env: { HOME: work, PATH: process.env.PATH }, stdio: ['ignore', 'pipe', 'pipe'] });
process.on('exit', () => server.kill());
for (const s of ['SIGINT', 'SIGTERM']) process.on(s, () => process.exit(130));
let said = '', browser, status = 0;
for (const out of [server.stdout, server.stderr]) out.on('data', d => { said += d; });
const sleep = ms => new Promise(r => setTimeout(r, ms));
const ok = what => console.log(`ok  ${what}`);

const PAGES = { board: '/s/ENG/board', list: '/s/ENG/list', dag: '/s/ENG/dag' };
const DEFAULTS = ['15m', '1h', '24h'], KEY = 'drip.updated';
const box = p => p.locator('[data-windows]');
const pill = (p, name) => box(p).locator(`[data-window="${name}"]`);
const faces = p => box(p).locator('[data-window]:not([data-window=""])').allTextContents();
const on = p => box(p).locator('[aria-pressed="true"],[aria-current]').allTextContents();
const updated = p => new URL(p.url()).searchParams.get('updated');
const stored = p => p.evaluate(k => localStorage.getItem(k), KEY);
const focused = p => p.evaluate(() => document.activeElement.getAttribute('aria-label') ?? document.activeElement.textContent);
const titles = async p => (await p.locator('.dag-cell:not(.is-hidden) .t,.card-title,.issue-title').allTextContents()).map(t => t.trim()).sort();
/// The graph keeps its pills under Filters; the board and the list have them in the open.
const reveal = async p => { const shut = p.locator('.dag-more:not([open]):has([data-windows]) > summary'); if (await shut.count()) await shut.click(); };
const remove = async (p, name) => { await reveal(p); await box(p).getByRole('button', { name: `Remove ${name}` }).click(); };
const add = async (p, text) => { await reveal(p); await box(p).locator('.win-add').click(); await box(p).locator('.win-field').fill(text); await p.keyboard.press('Enter'); };

try {
  let root;
  for (let i = 0; i < 100 && !root; i++) { await sleep(100); root = said.match(/keep it safe\): (\S+)/)?.[1]; }
  assert(root, `the server did not start: ${said}`);
  const api = async (path, body) => {
    const r = await fetch(`${base}/api/v1${path}`, { method: 'POST', headers: { authorization: `Bearer ${root}`, 'content-type': 'application/json' }, body: JSON.stringify(body) });
    assert(r.ok, `${path}: ${r.status} ${await r.clone().text()}`);
  };
  await api('/streams', { key: 'ENG', title: 'Engine' });
  await api('/streams/ENG/nodes', { title: 'Old issue', labels: {} });
  const born = Date.now();

  browser = await chromium.launch({ channel: 'chromium' });
  const faults = [];
  const context = async more => {
    const c = await browser.newContext({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce', ...more });
    c.on('page', p => p.on('pageerror', e => faults.push(`${p.url()}: ${e.message}`)));
    c.setDefaultTimeout(10_000);
    const p = await c.newPage();
    await p.goto(`${base}/signin`); await p.fill('#signin-token', root); await p.click('button[type=submit]');
    await p.waitForURL(u => !u.pathname.startsWith('/signin'));
    return [c, p];
  };

  await Promise.all(Object.entries(PAGES).map(async ([name, path]) => {
    const [c, p] = await context();
    const others = Object.entries(PAGES).filter(([n]) => n !== name);
    const elsewhere = async want => {
      for (const [n, to] of others) { const q = await c.newPage(); await q.goto(base + to); assert.deepEqual(await faces(q), want, `${name} -> ${n}`); await q.close(); }
    };
    await p.goto(base + path);
    assert.deepEqual(await faces(p), DEFAULTS); assert.deepEqual(await on(p), ['Any time']);
    await reveal(p);
    assert.equal(await box(p).getByRole('button', { name: 'Remove' }).count(), 3);
    assert.equal(await stored(p), null);
    ok(`${name}: opens on the presets, and Any time has no remove button`);

    await add(p, '30m');
    assert.deepEqual(await faces(p), ['15m', '30m', '1h', '24h']); assert.equal(await focused(p), '30m');
    assert.equal(updated(p), null);
    await p.keyboard.press('Enter');
    await p.waitForURL(u => u.searchParams.get('updated') === '30m');
    assert.deepEqual(await on(p), ['30m']);
    await p.reload();
    assert.deepEqual(await on(p), ['30m']); assert.deepEqual(await faces(p), ['15m', '30m', '1h', '24h']);
    await elsewhere(['15m', '30m', '1h', '24h']);
    ok(`${name}: + adds 30m in its place, Enter selects it, and it survives a reload and the other pages`);

    await add(p, '7D'); await add(p, '5m'); await add(p, '60m'); await add(p, '1d');
    assert.deepEqual(await faces(p), ['5m', '15m', '30m', '1h', '24h', '7d']); assert.equal(await focused(p), '24h');
    ok(`${name}: sorted by length, and one as long as another is not added twice`);

    for (const bad of ['0m', '5', 'soon', '1.5h', '-5m', '5y', '<b>5m</b>']) {
      await add(p, bad);
      assert.equal(await box(p).locator('.win-field').getAttribute('aria-invalid'), 'true', bad);
      assert.match(await box(p).locator('.win-note').textContent(), /like 30m/);
      await p.keyboard.press('Escape');
      assert(!await box(p).locator('.win-field').isVisible()); assert.equal(await focused(p), 'Add a time window');
    }
    assert.equal((await faces(p)).length, 6);
    ok(`${name}: refuses what is not a duration and says why; Escape closes the field`);

    await remove(p, '15m');
    assert.equal(await focused(p), 'Remove 30m');
    await pill(p, '1h').focus(); await p.keyboard.press('Delete');
    await pill(p, '5m').focus(); await p.keyboard.press('Tab'); assert.equal(await focused(p), 'Remove 5m'); await p.keyboard.press('Space');
    assert.deepEqual(await faces(p), ['30m', '24h', '7d']); assert.equal(updated(p), '30m');
    await pill(p, '').focus(); await p.keyboard.press('Delete');
    assert.equal(await pill(p, '').count(), 1);
    ok(`${name}: pills go by mouse, by Delete and by their own button; Any time stays`);

    await remove(p, '30m');
    await p.waitForURL(u => !u.searchParams.has('updated'));
    assert.deepEqual(await on(p), ['Any time']);
    await p.reload();
    assert.deepEqual(await faces(p), ['24h', '7d']); await elsewhere(['24h', '7d']);
    ok(`${name}: removing the pill in force goes back to Any time, and the list persists`);

    // Another tab, and a page the browser kept while the list changed.
    const q = await c.newPage(); await q.goto(base + others[0][1]); await add(q, '2h');
    await p.waitForFunction(() => document.querySelector('[data-windows] [data-window="2h"]'));
    for (const t of ['2h', '24h', '7d']) await remove(q, t);
    assert.equal(await stored(q), '[]'); await q.reload(); assert.deepEqual(await faces(q), []); await q.close();
    await p.reload(); assert.deepEqual(await faces(p), []);
    ok(`${name}: tabs agree, and an empty list stays empty`);

    if (name === 'dag') {
      // The scrubber swaps the page under the reader and runs its scripts again.
      await p.evaluate(k => localStorage.setItem(k, '["5m","2h"]'), KEY);
      await p.goto(`${base}${path}?updated=2h`); await p.locator('[data-scrub-open]').click(); await p.waitForURL(u => u.searchParams.has('at'));
      await box(p).evaluate(el => { el.id = 'before'; });
      await p.locator('[data-scrub-step="-1"]').click(); await p.waitForFunction(() => !document.getElementById('before'));
      // The stream was still empty there, so the graph had no toolbar.
      await p.locator('[data-scrub-step="+1"]').click(); await box(p).locator('.win-add').waitFor();
      assert.deepEqual(await faces(p), ['5m', '2h']); assert.deepEqual(await on(p), ['2h']); assert.equal(await box(p).locator('.win-add').count(), 1);
      await remove(p, '5m'); assert.deepEqual(await faces(p), ['2h']);
      await p.evaluate(k => localStorage.setItem(k, '[]'), KEY);
      ok('dag: the pills work the same in a replay');
    }

    // An address from somebody else.
    await p.goto(`${base}${path}?updated=6h`);
    assert.deepEqual(await faces(p), ['6h']); assert.deepEqual(await on(p), ['6h']); assert.equal(await stored(p), '[]');
    for (const [n] of others) assert.match(await p.locator(`.rail a[href*="/${n}?"]`).first().getAttribute('href'), /updated=6h/);
    await p.goto(`${base}${path}?updated=nope`); assert.deepEqual(await on(p), ['Any time']);
    for (const junk of ['{', '"15m"', '{"a":1}', '[1,null,"x"]', 'null']) {
      await p.evaluate(([k, v]) => localStorage.setItem(k, v), [KEY, junk]); await p.reload();
      assert.deepEqual(await faces(p), DEFAULTS, junk);
    }
    ok(`${name}: a window from the address shows without being kept, and broken storage means the presets`);
    await c.close();

    const [c2, s] = await context({ javaScriptEnabled: false });
    await s.goto(`${base}${path}?updated=30m`);
    assert.deepEqual(await faces(s), ['15m', '30m', '1h', '24h']); assert.deepEqual(await on(s), ['30m']);
    assert.equal(await box(s).locator('.win-x,.win-add').count(), 0);
    ok(`${name}: without scripts the presets stand, with no controls that do nothing`);
    await c2.close();
  }));

  await Promise.all([[1440, 900], [390, 844]].map(async ([width, height]) => {
    const [c, p] = await context({ viewport: { width, height }, hasTouch: width < 500, isMobile: width < 500 });
    for (const [name, path] of Object.entries(PAGES)) {
      await p.goto(base + path); await p.evaluate(k => localStorage.setItem(k, '["5m","15m","30m","1h","6h","24h","7d"]'), KEY);
      await p.goto(`${base}${path}?updated=6h`);
      await reveal(p);
      if (width > 500) await box(p).locator('.win').nth(2).hover();
      const wide = () => p.evaluate(() => document.documentElement.scrollWidth > innerWidth);
      assert(!await wide(), `${name} overflows at ${width}`);
      if (shots) await p.screenshot({ path: join(shots, `${name}-${width}.png`) });
      await add(p, 'soon'); assert(!await wide(), `${name} overflows at ${width} with the field open`);
      if (shots) await p.locator('.dag-toolbar').first().screenshot({ path: join(shots, `${name}-${width}-add.png`) });
    }
    await c.close();
    ok(`${width} pixels: nothing overflows`);
  }));

  // The same window lets through the same issues everywhere, by address and by hand.
  await sleep(Math.max(0, born + 23_000 - Date.now()));
  await api('/streams/ENG/nodes', { title: 'New issue', labels: {} });
  await Promise.all(Object.entries(PAGES).map(async ([name, path]) => {
    const [c, p] = await context();
    await p.goto(`${base}${path}?updated=20s`); assert.deepEqual(await titles(p), ['New issue'], name);
    await reveal(p); await pill(p, '').click(); await p.waitForURL(u => !u.searchParams.has('updated'));
    assert.deepEqual(await titles(p), ['New issue', 'Old issue'], name);
    await add(p, '20s'); await p.keyboard.press('Enter'); await p.waitForURL(u => u.searchParams.get('updated') === '20s');
    assert.deepEqual(await titles(p), ['New issue'], name);
    await remove(p, '20s'); await p.waitForURL(u => !u.searchParams.has('updated'));
    assert.deepEqual(await titles(p), ['New issue', 'Old issue'], name);
    await c.close();
    ok(`${name}: 20s hides the older issue, and removing the pill brings it back`);
  }));
  assert.deepEqual(faults, []);
  console.log('verify-windows: all checks passed');
} catch (e) {
  console.error(e); status = 1;
} finally {
  await browser?.close();
  const gone = new Promise(r => server.once('exit', r));
  if (server.exitCode === null) { server.kill('SIGTERM'); await gone; }
  rmSync(work, { recursive: true, force: true });
}
process.exit(status);
