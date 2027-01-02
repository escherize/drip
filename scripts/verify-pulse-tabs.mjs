#!/usr/bin/env node
//
// Opens many drip tabs at once in a real browser, against a compiled drip binary with a database of
// its own in a temporary directory, and checks that they share one `/pulse/stream`: that the eighth
// tab loads at once, that all stay live, and that another tab takes over when the leader goes.
//
//   PLAYWRIGHT=/path/to/playwright/index.mjs scripts/verify-pulse-tabs.mjs --bin ./drip
//
//   --port N      the port the browser talks to (default 14810); the server gets the one after it
//   --host ADDR   the address the browser uses (default: this machine's first that is not loopback,
//                 so that the pages are no secure context and have no navigator.locks)
//
// Between the two sits a proxy that passes bytes on untouched and counts the connections that carry
// a stream, so the count is of what reaches the server and not of what a page says.

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import net from 'node:net';
import { networkInterfaces, tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const args = process.argv.slice(2);
const option = (name, or) => { const at = args.indexOf(name); return at < 0 ? or : args[at + 1]; };
const bin = option('--bin'), port = Number(option('--port', '14810'));
const host = option('--host', Object.values(networkInterfaces()).flat().find(a => a.family === 'IPv4' && !a.internal)?.address);
if (!bin || !host) { console.error('verify-pulse-tabs: --bin is needed, and --host on a machine without a network'); process.exit(2); }
const { chromium } = await import(process.env.PLAYWRIGHT ?? 'playwright');

const work = mkdtempSync(join(tmpdir(), 'verify-pulse-tabs.')), base = `http://${host}:${port}`;
const server = spawn(resolve(bin), ['up', '--db', join(work, 'drip.db'), '--port', String(port + 1)], { env: { HOME: work, USER: 'founder', PATH: process.env.PATH }, stdio: ['ignore', 'pipe', 'pipe'] });
process.on('exit', () => server.kill());
for (const s of ['SIGINT', 'SIGTERM']) process.on(s, () => process.exit(130));
let said = '', browser, status = 0;
for (const out of [server.stdout, server.stderr]) out.on('data', d => { said += d; });

const streams = new Set(), sockets = new Set();
let most = 0, opened = 0;
const proxy = net.createServer(a => {
  const b = net.connect(port + 1, '127.0.0.1');
  sockets.add(a);
  a.on('data', d => { if (d.includes('GET /pulse/stream')) { streams.add(a); opened++; most = Math.max(most, streams.size); } });
  a.pipe(b); b.pipe(a);
  const end = () => { streams.delete(a); sockets.delete(a); a.destroy(); b.destroy(); };
  for (const s of [a, b]) for (const e of ['close', 'error']) s.on(e, end);
});

const sleep = ms => new Promise(r => setTimeout(r, ms));
const ok = what => console.log(`ok  ${what}`);
const until = async (what, limit, f) => {
  const start = Date.now();
  for (;;) {
    if (await f()) return Date.now() - start;
    if (Date.now() - start > limit) assert.fail(`not within ${limit}ms: ${what}`);
    await sleep(20);
  }
};

try {
  let root;
  for (let i = 0; i < 200 && !root; i++) { await sleep(50); root = said.match(/keep it safe\): (\S+)/)?.[1]; }
  assert(root, `the server did not start: ${said}`);
  await new Promise(r => proxy.listen(port, host, r));

  const api = async (path, body) => {
    const r = await fetch(`${base}/api/v1${path}`, { method: 'POST', headers: { authorization: `Bearer ${root}`, 'content-type': 'application/json' }, body: JSON.stringify(body) });
    assert(r.ok, `${path}: ${r.status} ${await r.clone().text()}`);
    return r.json();
  };
  await api('/streams', { key: 'REL', title: 'Release' });
  const keys = [];
  for (let i = 0; i < 12; i++) keys.push((await api('/streams/REL/nodes', { title: `Work ${i}` })).node);
  const claim = key => api(`/nodes/${key}/claim`, { ttl: 3000 });

  browser = await chromium.launch({ channel: 'chromium' });
  const errors = [];
  /// A browser of its own. Its pages note every `drip:pulse` and the streams they opened.
  const browse = async (token = root, more) => {
    const c = await browser.newContext({ viewport: { width: 1200, height: 900 }, reducedMotion: 'reduce' });
    c.setDefaultTimeout(6000);
    c.on('page', q => q.on('pageerror', e => errors.push(e.message)));
    await c.addInitScript(() => {
      window.seen = []; window.opened = []; window.links = [];
      window.addEventListener('drip:pulse', e => window.seen.push({ type: e.detail.type, id: e.detail.id, gap: e.detail.gap, kind: e.detail.data.kind, about: e.detail.data.about }));
      window.addEventListener('drip:pulse-link', e => window.links.push(e.detail.name));
      const Real = window.EventSource;
      window.EventSource = class extends Real { constructor(url) { super(url); window.opened.push(this); } };
    });
    if (more) await c.addInitScript(more);
    const p = await c.newPage();
    await signin(p, token);
    await p.close();
    return c;
  };
  const signin = async (p, token) => {
    await p.goto(`${base}/signin`); await p.fill('#signin-token', token); await p.click('button[type=submit]');
    await p.waitForURL(u => !u.pathname.startsWith('/signin'));
  };
  const open = async (c, path) => { const p = await c.newPage(); await p.goto(base + path); await p.evaluate(() => { window.unloaded = false; }); return p; };
  const leads = p => p.evaluate(() => window.opened.some(s => s.readyState !== 2));
  const leaders = async tabs => { const out = []; for (const p of tabs) if (await leads(p)) out.push(p); return out; };
  const synced = p => p.evaluate(() => window.seen.some(e => e.type === 'snapshot') && window.links.at(-1) === 'live');
  const settled = (tabs, limit = 4000) => until('every tab is live over one stream', limit, async () => streams.size === 1 && (await Promise.all(tabs.map(synced))).every(Boolean));
  const shows = (p, key) => p.evaluate(k => {
    const at = window.location.pathname;
    if (at.endsWith('/dag')) return !!document.querySelector(`.dag-link[data-key="${k}"] .dag-claim`);
    if (at === '/agents') return !!document.querySelector(`[data-hold="${k}"]`);
    return [...document.querySelectorAll('[data-control] a')].some(a => a.getAttribute('href').startsWith(`/n/${k}`) && a.closest('[data-ctl-id]'));
  }, key);
  /// Claims `key`: every tab must draw it, hear of the lease once (the claim also moves the issue to
  /// in-progress, which is an event of its own), and still be the page it was.
  const reaches = async (tabs, key) => {
    await claim(key);
    const took = await until(`${key} shows on all ${tabs.length} tabs`, 5000, async () => (await Promise.all(tabs.map(p => shows(p, key)))).every(Boolean));
    for (const p of tabs) {
      const x = await p.evaluate(k => ({ same: window.unloaded === false, times: window.seen.filter(e => e.about === k && e.type === 'pulse' && e.kind === 'ClaimAcquired').length, ids: window.seen.filter(e => e.id).map(e => Number(e.id)), gaps: window.seen.filter(e => e.gap).length }), key);
      assert(x.same, `${p.url()} was reloaded`);
      assert.equal(x.times, 1, `${p.url()} heard of ${key} ${x.times} times`);
      assert.equal(x.gaps, 0, `${p.url()} was told of a gap`);
      assert.deepEqual(x.ids, [...new Set(x.ids)].sort((a, b) => a - b), 'frames out of order');
    }
    return took;
  };

  const c = await browse();
  const paths = ['/s/REL/dag', '/control', '/agents'];
  let tabs = [];
  for (let i = 0; i < 8; i++) {
    const start = Date.now();
    tabs.push(await open(c, paths[i % 3]));
    const took = Date.now() - start;
    if (i === 7) { assert(took < 1000, `tab 8 took ${took}ms`); ok(`tab 8 loads in ${took}ms`); }
  }
  const plain = await tabs[0].evaluate(() => [window.isSecureContext, typeof navigator.locks]);
  if (host !== '127.0.0.1') assert.deepEqual(plain, [false, 'undefined']);
  await settled(tabs);
  assert.equal((await leaders(tabs)).length, 1);
  assert.equal(most, 1, `${most} streams at once`);
  ok(`8 tabs on ${base} (secure context: ${plain[0]}, navigator.locks: ${plain[1]}) hold 1 stream, and never held 2`);
  ok(`a claim shows on all 8 in ${await reaches(tabs, keys[0])}ms, without a reload`);

  // The leader closes; then it reloads, which is no different to the others.
  let [leader] = await leaders(tabs), before = opened;
  tabs = tabs.filter(p => p !== leader);
  await leader.close({ runBeforeUnload: true });
  const took = await until('another tab leads', 2000, async () => opened > before && (await leaders(tabs)).length === 1);
  ok(`the leader closes, and another tab has the stream ${took}ms later`);
  await settled(tabs);
  ok(`a claim shows on the other 7 in ${await reaches(tabs, keys[1])}ms`);
  [leader] = await leaders(tabs);
  await leader.reload(); await leader.evaluate(() => { window.unloaded = false; });
  await settled(tabs);
  await reaches(tabs, keys[2]);
  assert.equal(most, 1, `${most} streams at once`);
  ok('the leader reloads, and all 7 stay live');

  // Many at once, as when a browser restores its windows.
  tabs.push(...await Promise.all(Array.from({ length: 8 }, (_, i) => open(c, paths[i % 3]))));
  await settled(tabs, 8000);
  await reaches(tabs, keys[3]);
  assert.equal(most, 1, `${most} streams at once`);
  ok('8 more tabs open together: 15 tabs, 1 stream');

  // A tab that was away gets what it missed, with a snapshot before it and no reload.
  const away = tabs.find(p => p.url().endsWith('/dag')), rest = tabs.filter(p => p !== away);
  // Its graph asks for the page again up to 3.4s after a claim. A tab in the cache is frozen, but this one
  // only says so, and would draw the next claim by itself. So let what is due come first.
  let asked = Date.now();
  away.on('request', q => { if (q.resourceType() === 'fetch' && q.url().includes('/dag')) asked = Date.now(); });
  await until('the graph is at rest', 15000, async () => Date.now() - asked > 4000);
  await away.evaluate(() => window.dispatchEvent(new PageTransitionEvent('pagehide', { persisted: true })));
  await settled(rest);
  await claim(keys[4]);
  await until('the others heard', 3000, async () => (await Promise.all(rest.map(p => shows(p, keys[4])))).every(Boolean));
  assert(!await shows(away, keys[4]));
  await away.evaluate(() => { window.seen = []; window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true })); });
  await until('the tab caught up', 3000, () => shows(away, keys[4]));
  const got = await away.evaluate(() => window.seen);
  assert(got[0].type === 'snapshot' && !got[0].gap && got[1].about === keys[4]);
  await reaches(tabs, keys[5]);
  ok('a tab from the back/forward cache gets a snapshot and the frames it missed');

  // The leader is told that the browser freezes it. (Chromium under Playwright never does so itself.)
  [leader] = await leaders(tabs);
  const awake = tabs.filter(p => p !== leader);
  await leader.evaluate(() => { document.dispatchEvent(new Event('freeze')); });
  await until('another tab leads', 2000, async () => (await leaders(awake)).length === 1);
  await settled(awake);
  await claim(keys[8]);
  await leader.evaluate(() => { document.dispatchEvent(new Event('resume')); });
  await until('the frozen tab caught up', 3000, () => shows(leader, keys[8]));
  await settled(tabs);
  await reaches(tabs, keys[9]);
  assert.equal(most, 1, `${most} streams at once`);
  ok('a leader about to be frozen hands over, and catches up when it resumes');

  // The leader hangs for longer than its lease, so another tab takes over, and then it is back.
  [leader] = await leaders(tabs);
  const others = tabs.filter(p => p !== leader);
  before = opened;
  const stall = leader.evaluate(() => { const end = Date.now() + 9000; while (Date.now() < end); });
  await until('another tab leads', 8900, async () => opened > before);
  await stall;
  await until('one of the two gave way', 2000, async () => streams.size === 1 && (await leaders(tabs)).length === 1);
  assert(!await leads(leader), 'the tab that hung took the stream back');
  await settled(tabs);
  await reaches(tabs, keys[10]);
  assert(most <= 2, `${most} streams at once`);
  ok(`a leader that hangs is replaced, and gives way when it is back (${others.length + 1} tabs, 1 stream)`);

  // The leader dies without a word.
  [leader] = await leaders(tabs);
  tabs = tabs.filter(p => p !== leader);
  const cdp = await c.newCDPSession(leader);
  const crashed = new Promise(r => leader.once('crash', r));
  cdp.send('Page.crash').catch(() => {});
  await crashed;
  const missed = await until('another tab leads', 12000, async () => (await leaders(tabs.filter(p => !p.isClosed()))).length === 1);
  await settled(tabs);
  await reaches(tabs, keys[6]);
  ok(`the leader crashes, and another tab leads ${missed}ms later`);

  // Sign out, then in as another session, in a tab of its own.
  const other = await open(c, '/s/REL/list');
  await Promise.all([other.waitForURL(`${base}/`), other.locator('.signout:visible').click()]);
  await until('all tabs are offline', 25000, async () => (await Promise.all(tabs.map(p => p.evaluate(() => window.links.at(-1) === 'off' && window.seen.at(-1).type === 'refused')))).every(Boolean));
  assert.equal(streams.size, 0);
  ok('a sign-out reaches every tab, and no stream is left');
  most = 0;
  await signin(other, root);
  await other.goto(`${base}/s/REL/dag`);
  await until('the old pages offer a refresh', 3000, async () => (await Promise.all(tabs.map(p => p.evaluate(() => !document.querySelector('[data-live-refresh]').hidden)))).every(Boolean));
  await settled([other]);
  assert.equal((await leaders(tabs)).length, 0);
  assert.equal(most, 1, `${most} streams at once`);
  await tabs[0].click('[data-live-refresh]'); await tabs[0].waitForLoadState();
  await settled([other, tabs[0]]);
  ok('after a new sign-in the old pages stop and offer a refresh, which brings them back');
  await c.close();
  await until('no stream is left', 3000, () => streams.size === 0);

  // Without BroadcastChannel: a stream for each tab on show, and none for a hidden one.
  const d = await browse(root, () => { delete window.BroadcastChannel; });
  const show = (p, on) => p.evaluate(v => {
    Object.defineProperty(document, 'hidden', { configurable: true, get: () => !v });
    document.dispatchEvent(new Event('visibilitychange'));
  }, on);
  const alone = [];
  for (let i = 0; i < 8; i++) {
    for (const p of alone) await show(p, false);
    alone.push(await open(d, '/s/REL/dag'));
    await until('one stream', 2000, () => streams.size === 1);
  }
  await claim(keys[7]);
  await until('the tab on show heard', 3000, () => shows(alone[7], keys[7]));
  assert(!await shows(alone[0], keys[7]));
  await show(alone[7], false); await show(alone[0], true);
  await until('the other caught up', 3000, () => shows(alone[0], keys[7]));
  assert.equal(streams.size, 1);
  assert(await alone[0].evaluate(() => window.unloaded === false && !window.seen.some(e => e.gap)));
  ok('without BroadcastChannel, hidden tabs let go of their stream and catch up when shown');

  assert.deepEqual(errors, []);
} catch (e) {
  console.error(e); console.error(`streams open: ${streams.size}, most at once: ${most}, opened: ${opened}`); status = 1;
} finally {
  await browser?.close();
  const gone = new Promise(r => server.once('exit', r));
  if (server.exitCode === null) { server.kill('SIGTERM'); await gone; }
  for (const s of sockets) s.destroy();
  proxy.close();
  rmSync(work, { recursive: true, force: true });
}
process.exit(status);
