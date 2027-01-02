#!/usr/bin/env node
//
// Works the graph in a real browser, against a compiled drip binary with a database of its own in a
// temporary directory: what it opens on, how long edges run, folding, and hiding issues by hand, in
// the app and on the landing page.
//
//   PLAYWRIGHT=/path/to/playwright/index.mjs scripts/verify-graph.mjs --bin ./drip
//
//   --port N      the port of the scratch server (default 14804)
//   --shots DIR   also save screenshots
//   --page FILE   also check this exported landing page, such as docs/index.html

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const args = process.argv.slice(2);
const option = (name, or) => { const at = args.indexOf(name); return at < 0 ? or : args[at + 1]; };
const bin = option('--bin'), port = option('--port', '14804'), shots = option('--shots'), exported = option('--page');
if (!bin) { console.error('verify-graph: --bin is needed'); process.exit(2); }
if (shots) mkdirSync(shots, { recursive: true });
const { chromium } = await import(process.env.PLAYWRIGHT ?? 'playwright');

const work = mkdtempSync(join(tmpdir(), 'verify-graph.')), base = `http://127.0.0.1:${port}`;
const server = spawn(resolve(bin), ['up', '--db', join(work, 'drip.db'), '--port', port], { env: { HOME: work, USER: 'founder', PATH: process.env.PATH }, stdio: ['ignore', 'pipe', 'pipe'] });
process.on('exit', () => server.kill());
for (const s of ['SIGINT', 'SIGTERM']) process.on(s, () => process.exit(130));
let said = '', browser, status = 0;
for (const out of [server.stdout, server.stderr]) out.on('data', d => { said += d; });
const sleep = ms => new Promise(r => setTimeout(r, ms));
const ok = what => console.log(`ok  ${what}`);

/// A release: a chain of steps that each block a gate, finished work, and a closed epic.
const seed = async root => {
  const api = async (path, body) => {
    const r = await fetch(`${base}/api/v1${path}`, { method: 'POST', headers: { authorization: `Bearer ${root}`, 'content-type': 'application/json' }, body: JSON.stringify(body) });
    assert(r.ok, `${path}: ${r.status} ${await r.clone().text()}`);
    return r.json();
  };
  await api('/streams', { key: 'REL', title: 'Release' });
  const make = async (title, labels = {}, parent) => (await api('/streams/REL/nodes', { title, labels, parent })).node;
  const block = (from, key) => api(`/nodes/${key}/edges`, { kind: 'blocks', from });
  const k = { top: await make('Ship v1') };
  k.epic = await make('Web polish', {}, k.top);
  k.done = []; for (let i = 0; i < 4; i++) k.done.push(await make(`Finished ${i}`, { status: 'done' }, k.epic));
  k.steps = []; for (let i = 0; i < 5; i++) k.steps.push(await make(`Step ${i}`, {}, k.epic));
  for (let i = 1; i < 5; i++) await block(k.steps[i - 1], k.steps[i]);
  await block(k.done[0], k.steps[0]);
  k.gate = await make('Release gate', {}, k.top);
  for (const s of [...k.steps, ...k.done]) await block(s, k.gate);
  k.side = await make('CLI work', {}, k.top);
  k.tasks = []; for (let i = 0; i < 3; i++) k.tasks.push(await make(`CLI task ${i}`, {}, k.side));
  for (const t of k.tasks) await block(t, k.gate);
  k.shut = await make('Closed epic', { status: 'done' }, k.top);
  await make('Closed work', { status: 'done' }, k.shut);
  await api(`/nodes/${k.tasks[0]}/claim`, { ttl: 3500 });
  // Open chains that need not cross, made in an order that would have them cross, and finished work
  // that ties all of them together: with it on show, crossings cannot be avoided.
  await api('/streams', { key: 'TAN', title: 'Tangle' });
  const tan = async (title, labels = {}) => (await api('/streams/TAN/nodes', { title, labels })).node;
  const row = async (name, labels) => { const out = []; for (let i = 0; i < 5; i++) out.push(await tan(`${name} ${i}`, labels)); return out; };
  const [done, first, second, third] = [await row('Done', { status: 'done' }), await row('First'), await row('Second'), await row('Third')];
  for (let i = 0; i < 5; i++) { await block(first[i], second[(i * 2 + 3) % 5]); await block(second[i], third[(i * 3 + 1) % 5]); }
  for (let i = 0; i < 5; i++) for (const j of [0, 1, 2]) await block(done[i], first[(i + j * 2) % 5]);
  k.open = [...first, ...second, ...third].sort();
  // Milestones of two arms, the older one made first, that may meet in a gate. Each of these turned
  // around when one more issue was made under the milestone. The finished issue has the page lay out the rest.
  k.arms = [];
  for (const [i, [older, newer, gate, parents, blocks]] of [
    [[1, 2], [3, 4, 5, 6, 7], 8, { 2: 1, 6: 4, 7: 4 }, [[1, 2], [2, 3], [4, 5], [5, 6], [4, 7], [3, 8], [7, 8]]],
    [[1, 2, 3], [4, 5, 6, 7, 8], 9, { 2: 1, 5: 4, 6: 4 }, [[1, 2], [1, 3], [4, 5], [5, 6], [5, 7], [4, 7], [5, 8], [3, 9], [8, 9]]],
    [[1, 2, 3], [4, 5, 6], 7, { 5: 4, 6: 4 }, [[1, 2], [2, 3], [4, 5], [5, 6], [3, 7], [6, 7]]],
  ].entries()) {
    const stream = `ARM${i}`, add = async (title, parent, labels = {}) => (await api(`/streams/${stream}/nodes`, { title, labels, parent })).node;
    await api('/streams', { key: stream, title: stream });
    const keys = [await add('Milestone')];
    await add('Finished', keys[0], { status: 'done' });
    for (let n = 1; n <= gate; n++) keys.push(await add(n === gate ? 'Gate' : `${older.includes(n) ? 'Older' : 'Newer'} ${n}`, keys[parents[n] ?? 0]));
    for (const [from, to] of blocks) await block(keys[from], keys[to]);
    k.arms.push({ stream, older: older.map(n => keys[n]), newer: newer.map(n => keys[n]), leaf: () => add('Leaf', keys[0]) });
  }
  k.api = api;
  return k;
};

const card = (p, key) => p.locator(`.dag-link[data-key="${key}"]`);
const at = async (p, key) => { const b = await card(p, key).boundingBox(); assert(b, `${key} is not drawn`); return b; };
const drawn = p => p.evaluate(() => [...document.querySelectorAll('[data-dag] .dag-cell:not(.is-hidden) .dag-link')].map(e => e.dataset.key).sort());
const zoomOf = p => p.evaluate(() => Number(document.querySelector('.dag-stage').style.transform.match(/scale\((.*)\)/)[1]));
const pill = p => p.locator('[data-dag-unhide]');
const menu = async (p, key, item) => {
  await card(p, key).click({ button: 'right' });
  await p.getByRole('menuitem', { name: item }).click();
};
/// The dependencies on show that change their x between two cards more than once or twice: at the ends.
const swaying = p => p.evaluate(() => [...document.querySelectorAll('.dag-edge--dep:not(.is-hidden)')].filter(e => {
  const V = [...e.getAttribute('d').matchAll(/([MVC])([\d. -]+)/g)], xs = [];
  let x = null;
  for (const [, op, n] of V) { const v = n.trim().split(/\s+/).map(Number); if (op === 'M') x = v[0]; if (op === 'C') x = v[4]; if (op === 'V') xs.push(x); }
  return new Set(xs.slice(0, -1)).size > 2 || e.getAttribute('d').split('C').length > 3;
}).map(e => `${e.dataset.from} ${e.dataset.to} ${e.getAttribute('d')}`));
const longest = p => p.evaluate(() => Math.max(...[...document.querySelectorAll('.dag-edge--dep:not(.is-hidden)')].map(e => e.getBBox().height)));
/// Runs `act`, and holds the card of `key` to its place on the screen and the graph to its zoom.
const pinned = async (p, key, what, act) => {
  const a = await at(p, key), zoom = await zoomOf(p);
  await act(); await p.waitForTimeout(60);
  const b = await at(p, key), by = Math.max(Math.abs(a.x - b.x), Math.abs(a.y - b.y));
  assert(by <= 2, `${what}: ${key} moved by ${by}px`);
  assert.equal(await zoomOf(p), zoom, `${what}: the zoom changed`);
};
/// Runs `act`, which folds or hides, and checks the bounded refit: everything left is framed at a zoom
/// that can be read, and the card of `key` is the one that gets the ring. The ring is brief, so it is
/// caught as it comes up, and one left from the act before does not count.
const REFIT_FLOOR = 0.65;
/// The smallest zoom at which a graph opens by itself.
const OPEN_FLOOR = 0.75;
const refitted = async (p, key, what, act) => {
  await p.evaluate(() => {
    window.ringed = [];
    window.ringing?.disconnect();
    window.ringing = new MutationObserver(all => all.forEach(({ target: t, oldValue: was }) => { if (t.matches('.dag-cell.is-refit') && !was.includes('is-refit')) window.ringed.push(t.querySelector('.dag-link').dataset.key); }));
    window.ringing.observe(document.querySelector('.dag-stage'), { subtree: true, attributeFilter: ['class'], attributeOldValue: true });
  });
  await act(); await p.waitForTimeout(60);
  const ringed = await p.evaluate(() => { window.ringing.disconnect(); return [...new Set(window.ringed)]; });
  assert.deepEqual(ringed, [key], `${what}: the ring is on the wrong card`);
  const zoom = await zoomOf(p);
  assert(zoom >= REFIT_FLOOR && zoom <= 1, `${what}: the zoom is ${zoom}`);
  for (const x of await drawn(p)) assert(await inView(p, x), `${what}: ${x} is out of view`);
};
/// Folds the card of `key`, and checks that Back opens it, Forward folds it, and neither leaves the page
/// or makes an entry of its own. `same` says that the address is not to change at all.
const foldHistory = async (p, key, child, what, same) => {
  const toggle = p.locator(`[data-dag] [data-toggle="${key}"]`), open = await drawn(p), from = p.url();
  const entries = () => p.evaluate(() => window.history.length);
  const shows = async (cards, url, step) => {
    assert.equal(p.url(), url, `${what}: ${step}: the address`);
    assert.deepEqual(await drawn(p), cards, `${what}: ${step}: the cards`);
    assert.equal(await toggle.getAttribute('aria-expanded'), String(cards === open), `${what}: ${step}: the button`);
    assert.equal(await p.evaluate(() => window.sameLoad), true, `${what}: ${step}: the page was loaded again`);
  };
  assert(open.includes(child), `${what}: ${child} is not on show`);
  await p.evaluate(() => { window.sameLoad = true; });
  const before = await entries();
  await toggle.scrollIntoViewIfNeeded();
  await toggle.click();
  const folded = await drawn(p), to = p.url(), after = await entries();
  assert(!folded.includes(child) && folded.includes(key), `${what}: the fold left ${folded}`);
  assert.equal(after, before + 1, `${what}: entries made by a fold`);
  if (same) assert.equal(to, from, `${what}: a fold changed the address`);
  for (let i = 0; i < 2; i++) {
    await p.goBack(); await shows(open, from, 'Back');
    await p.goForward(); await shows(folded, to, 'Forward');
  }
  // Opening it by hand is a step as well.
  await toggle.click(); await shows(open, to, 'unfold');
  await p.goBack(); await shows(folded, to, 'Back to the fold');
  await p.goBack(); await shows(open, from, 'Back to the start');
  assert.equal(await entries(), after + 1, `${what}: Back or Forward made an entry`);
};
/// Checks a graph too wide to be read whole: it opened at the floor, to be panned, and the Fit button
/// then shows all of it, however small.
const fitted = async (p, what) => {
  assert.equal(await zoomOf(p), OPEN_FLOOR, `${what}: a wide graph does not open at the floor`);
  await p.locator('[data-dag-zoom="fit"]').click();
  assert(await zoomOf(p) < OPEN_FLOOR, `${what}: Fit stops at the floor`);
  for (const x of await drawn(p)) assert(await inView(p, x), `${what}: ${x} is out of view`);
};
/// How often two dependencies on show cross that do not share an end, as drawn.
const crossings = p => p.evaluate(() => {
  const lines = [...document.querySelectorAll('.dag-edge--dep:not(.is-hidden)')].map(e => {
    const n = Math.ceil(e.getTotalLength() / 6), at = [];
    for (let i = 0; i <= n; i++) { const q = e.getPointAtLength(e.getTotalLength() * i / n); at.push([q.x, q.y]); }
    return { from: e.dataset.from, to: e.dataset.to, at };
  });
  const side = (a, b, c) => Math.sign((b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]));
  let count = 0;
  lines.forEach((l, i) => lines.slice(i + 1).forEach(m => {
    if ([m.from, m.to].includes(l.from) || [m.from, m.to].includes(l.to)) return;
    for (let a = 1; a < l.at.length; a++) for (let b = 1; b < m.at.length; b++) {
      const [p1, p2, q1, q2] = [l.at[a - 1], l.at[a], m.at[b - 1], m.at[b]];
      if (side(p1, p2, q1) !== side(p1, p2, q2) && side(q1, q2, p1) !== side(q1, q2, p2)) count++;
    }
  }));
  return count;
});
/// Checks that the cards of `left` are left of those of `right`: on average, and in each row.
const sided = async (p, left, right, what) => {
  const spots = await p.evaluate(() => Object.fromEntries([...document.querySelectorAll('[data-dag] .dag-cell:not(.is-hidden)')].map(c => [c.querySelector('.dag-link').dataset.key, [parseFloat(c.style.left), parseFloat(c.style.top)]])));
  const mean = keys => keys.reduce((sum, key) => sum + spots[key][0], 0) / keys.length;
  assert(mean(left) < mean(right), `${what}: the older arm is at ${mean(left)}, the newer one at ${mean(right)}`);
  for (const a of left) for (const b of right) if (spots[a][1] === spots[b][1]) assert(spots[a][0] < spots[b][0], `${what}: ${a} is right of ${b}`);
  assert.equal(await crossings(p), 0, `${what}: dependencies cross`);
};
const inView = async (p, key) => { const b = await at(p, key), v = await p.locator('.dag-wrap').boundingBox(); return b.x >= v.x - 1 && b.y >= v.y - 1 && b.x + b.width <= v.x + v.width + 1 && b.y + b.height <= v.y + v.height + 1; };
const snap = (p, name) => shots && p.locator('.dag-frame').screenshot({ path: join(shots, `${name}.png`) });

/// Everything that must hold wherever the graph is shown. `k` names the cards to use.
const handle = async (p, where, k) => {
  const all = await drawn(p);
  assert.deepEqual(await swaying(p), []);
  assert(await longest(p) > 300, 'no long edge to look at');
  await snap(p, `${where}-open`);

  // Folding.
  const toggle = p.locator(`[data-toggle="${k.parent}"]`);
  await toggle.scrollIntoViewIfNeeded();
  await refitted(p, k.parent, `${where}: fold`, () => toggle.click());
  assert.match(await toggle.textContent(), /^\+\d+ hidden/);
  assert.deepEqual(await swaying(p), []);
  await refitted(p, k.parent, `${where}: unfold`, () => toggle.click());
  assert.deepEqual(await drawn(p), all);
  ok(`${where}: long edges are straight, and folding frames what is left around ${k.parent}`);

  // One issue; its children move up to its parent.
  await refitted(p, k.above, `${where}: hide a node`, () => menu(p, k.parent, 'Hide this node'));
  assert.deepEqual(await drawn(p), all.filter(x => x !== k.parent));
  assert.equal(await pill(p).textContent(), '1 hidden · Show all');
  const hung = await p.evaluate(([a, b]) => [...document.querySelectorAll('.dag-edge--contain.is-rolled:not(.is-hidden) title')].some(t => t.textContent.startsWith(`${a} parent_of ${b}`)), [k.above, k.child]);
  assert(hung, `${k.child} does not hang from ${k.above}`);
  assert.deepEqual(await swaying(p), []);
  await pill(p).click();
  assert(await pill(p).isHidden());
  assert.deepEqual(await drawn(p), all);

  // A subtree; Escape brings it back, but not while the menu is open: that closes first.
  await refitted(p, k.above, `${where}: hide a subtree`, () => menu(p, k.parent, 'Hide subtree'));
  const left = await drawn(p);
  assert(!left.includes(k.parent) && !left.includes(k.child) && left.includes(k.above));
  await snap(p, `${where}-hidden`);
  await card(p, k.above).click({ button: 'right' });
  await p.keyboard.press('Escape');
  assert.equal(await p.locator('.dag-menu').count(), 0);
  assert.deepEqual(await drawn(p), left);
  await p.keyboard.press('Escape');
  assert.deepEqual(await drawn(p), all);
  assert(await inView(p, k.above), 'Show all did not fit the graph');
  ok(`${where}: hide a node or a subtree, and bring it back with the pill or Escape`);

  // The chain of one issue.
  await menu(p, k.link, 'Isolate chain');
  const chain = await drawn(p);
  for (const x of k.inChain) assert(chain.includes(x), `${x} is not in the chain of ${k.link}`);
  for (const x of k.offChain) assert(!chain.includes(x), `${x} is in the chain of ${k.link}`);
  for (const x of chain) assert(await inView(p, x), `${x} is out of view`);
  assert.equal(await pill(p).textContent(), `${await p.locator('.dag-cell').count() - chain.length - k.filtered} hidden · Show all`);
  await snap(p, `${where}-isolated`);
  await pill(p).click();
  ok(`${where}: isolate a chain`);

  // By keyboard alone.
  await card(p, k.link).focus();
  await p.keyboard.press('Shift+F10');
  const focus = () => p.evaluate(() => document.activeElement.firstChild?.textContent);
  assert.equal(await focus(), 'Hide this node');
  assert.equal(await p.getByRole('menu').getAttribute('aria-label'), `Hide or isolate ${k.link}`);
  await p.keyboard.press('ArrowUp'); assert.equal(await focus(), 'Isolate chain');
  await p.keyboard.press('ArrowDown'); assert.equal(await focus(), 'Hide this node');
  await p.keyboard.press('Escape');
  assert.equal(await p.evaluate(() => document.activeElement.dataset.key), k.link);
  await p.keyboard.press('Shift+F10'); await p.keyboard.press('Enter');
  assert(!(await drawn(p)).includes(k.link));
  assert.match(await focus(), /^1 hidden/);
  await p.keyboard.press('Enter');
  assert.deepEqual(await drawn(p), all);
  // The button in the inspector, for touch; a click elsewhere closes the menu, and Shift leaves the browser's own.
  await card(p, k.link).click();
  await p.locator('[data-dag-menu]').click();
  assert.equal(await p.locator('.dag-menu-key').textContent(), k.link);
  await p.mouse.click(3, 3);
  assert.equal(await p.locator('.dag-menu').count(), 0);
  await card(p, k.link).click({ button: 'right', modifiers: ['Shift'] });
  assert.equal(await p.locator('.dag-menu').count(), 0);
  await p.keyboard.press('Escape');
  ok(`${where}: the menu works from the keyboard and from the inspector`);
};

try {
  let root;
  for (let i = 0; i < 200 && !root; i++) { await sleep(50); root = said.match(/keep it safe\): (\S+)/)?.[1]; }
  assert(root, `the server did not start: ${said}`);
  const k = await seed(root);
  browser = await chromium.launch({ channel: 'chromium' });
  const c = await browser.newContext({ viewport: { width: 1440, height: 1000 }, reducedMotion: 'reduce' });
  c.setDefaultTimeout(5000);
  const p = await c.newPage(), errors = [];
  c.on('page', q => q.on('pageerror', e => errors.push(e.message)));
  p.on('pageerror', e => errors.push(e.message));
  await p.goto(`${base}/signin`); await p.fill('#signin-token', root); await p.click('button[type=submit]');
  await p.waitForURL(u => !u.pathname.startsWith('/signin'));

  // What each page opens on.
  const state = () => p.locator('[data-dag-state][aria-pressed="true"]').getAttribute('data-dag-state');
  for (const [path, want] of [['/v/dag', 'active'], ['/s/REL/dag', 'active'], [`/s/REL/dag/${k.top}`, 'active'], [`/s/REL/dag/${k.epic}`, 'active'], [`/s/REL/dag/${k.gate}`, 'active'], [`/s/REL/dag/${k.shut}`, 'all']]) {
    await p.goto(base + path);
    assert.equal(await state(), want, path);
    if (want === 'active') assert(!(await drawn(p)).includes(k.done[1]), `${path} shows finished work`);
  }
  ok('a graph and a subtree open on Active, and on All once all in it is closed');

  const cards = { above: k.top, parent: k.epic, child: k.steps[0], link: k.steps[2], inChain: [k.top, k.epic, ...k.steps, k.gate], offChain: [k.side, ...k.tasks] }; // `filtered`: finished issues of the chain, which Active leaves out
  const dag = `${base}/s/REL/dag`;
  await p.goto(dag);
  const initial = await drawn(p);
  await menu(p, cards.link, 'Isolate chain');
  const isolated = await drawn(p), shared = p.url();
  assert.equal(new URL(shared).searchParams.get('chain'), cards.link);
  assert.deepEqual(isolated, [...cards.inChain].sort());
  assert(await pill(p).isVisible());
  assert.match(await pill(p).textContent(), /^[1-9]\d* hidden/);
  await p.goBack();
  assert.equal(p.url(), dag);
  assert.deepEqual(await drawn(p), initial);
  assert(await pill(p).isHidden());
  await p.goForward();
  assert.equal(p.url(), shared);
  assert.deepEqual(await drawn(p), isolated);
  await pill(p).click();
  assert.equal(p.url(), dag);
  await p.goBack();
  assert.deepEqual(await drawn(p), isolated);
  await p.goto(dag);
  await p.goto(shared);
  assert.deepEqual(await drawn(p), isolated);
  await menu(p, cards.link, 'Hide this node');
  assert.equal(p.url(), dag);
  assert.deepEqual(await drawn(p), isolated.filter(key => key !== cards.link));
  await p.goBack();
  assert.equal(p.url(), shared);
  assert.deepEqual(await drawn(p), isolated);
  await p.goForward();
  assert.deepEqual(await drawn(p), isolated.filter(key => key !== cards.link));
  await p.locator('[data-dag-clear]').click();
  assert.deepEqual(await drawn(p), initial);
  await p.goBack();
  assert.deepEqual(await drawn(p), isolated.filter(key => key !== cards.link));
  ok('DAG Back and Forward restore isolation, Show all and manual hides from a shared chain');
  // In a tab of its own, which has no Forward entries for the fold to drop.
  const tab = await c.newPage();
  await tab.goto(dag);
  await foldHistory(tab, k.epic, k.steps[0], 'full graph', false);
  await tab.close();
  ok('full graph: Back opens a folded card again, and Forward folds it');
  await p.goto(`${base}/s/REL/dag/${k.top}`);
  assert.equal(await p.locator('.dr-who').textContent(), '@founder');
  await handle(p, 'subtree', { ...cards, filtered: 1 });

  // With finished work on show.
  await p.locator('[data-dag-state="all"]').click();
  const all = await drawn(p);
  await fitted(p, 'with finished work');
  await menu(p, k.steps[1], 'Hide done ancestors');
  assert.deepEqual(await drawn(p), all.filter(x => x !== k.done[0]));
  await menu(p, k.steps[1], 'Hide all done');
  const open = await drawn(p);
  assert(![...k.done, k.shut].some(x => open.includes(x)));
  assert.equal(await pill(p).textContent(), '6 hidden · Show all');
  await p.locator('[data-dag-clear]').click();
  assert.equal(await state(), 'active');
  assert(await pill(p).isHidden());
  await p.goBack();
  assert.equal(await state(), 'all');
  assert.deepEqual(await drawn(p), open);
  await p.goBack();
  assert.deepEqual(await drawn(p), all.filter(x => x !== k.done[0]));
  await p.goForward();
  await p.goForward();
  assert.equal(await state(), 'active');
  assert(await pill(p).isHidden());
  // The level presets fit the graph too, as far as it can be read.
  const toggle = p.locator(`[data-toggle="${k.epic}"]`);
  await toggle.click();
  await p.locator('.dag-more > summary').click();
  await p.locator('[data-dag-level="all"]').click();
  await fitted(p, 'level preset');
  // In full view Escape restores first, then leaves.
  await p.getByRole('button', { name: 'Full view' }).click();
  await p.waitForTimeout(150); // The graph fits itself once more when the frame has its new size.
  await refitted(p, k.top, 'full view: hide', () => menu(p, k.side, 'Hide subtree'));
  await p.keyboard.press('Escape'); assert(await pill(p).isHidden() && await p.locator('.dag-frame.is-full').count());
  await p.keyboard.press('Escape'); assert.equal(await p.locator('.dag-frame.is-full').count(), 0);
  ok('hide done work; Reset filters, the level presets and Escape');

  // A filter lays out anew what is left, with as few crossings as that needs.
  await p.goto(`${base}/s/TAN/dag`);
  assert.deepEqual(await drawn(p), k.open);
  assert.equal(await crossings(p), 0, 'the open chains cross');
  await p.locator('[data-dag-state="all"]').click();
  assert(await crossings(p) > 0, 'with finished work on show there is nothing to untangle');
  await p.locator('[data-dag-state="active"]').click();
  assert.deepEqual(await drawn(p), k.open);
  assert.equal(await crossings(p), 0, 'the open chains cross after a filter');
  ok('a filtered graph is laid out without needless crossings');

  // One more issue under a milestone leaves its arms on their sides, drawn in place and drawn anew.
  for (const { stream, older, newer, leaf } of k.arms) {
    await p.goto(`${base}/s/${stream}/dag`);
    await sided(p, older, newer, `${stream} before`);
    const added = await leaf();
    await card(p, added).waitFor({ timeout: 10000 });
    await sided(p, older, newer, `${stream} with a leaf`);
    await p.reload();
    assert((await drawn(p)).includes(added));
    await sided(p, older, newer, `${stream} loaded again`);
  }
  ok('a new leaf under a milestone leaves its two arms on their sides, with no crossings');

  // The critical path, and planning in the inspector.
  await p.goto(`${base}/s/REL/dag`);
  const critical = p.locator('[data-dag-critical]');
  await critical.click();
  assert.equal(await critical.getAttribute('aria-pressed'), 'true');
  assert.deepEqual(await p.evaluate(() => [...document.querySelectorAll('.dag-cell.is-critical .dag-link')].map(e => e.dataset.key).sort()), [...k.steps, k.gate].sort());
  await snap(p, 'critical');
  await critical.click();
  await card(p, k.side).click();
  await p.locator('[data-dag-plan] summary').click();
  // The inspector narrows the frame, which opens the graph at the floor again; the new card is to be on show.
  await p.locator('[data-dag-zoom="fit"]').click();
  await pinned(p, k.side, 'add a child', async () => {
    await p.fill('[data-plan="child"] .di-input', 'Planned here');
    await p.keyboard.press('Enter');
    await p.locator('[data-plan-said] button').waitFor();
  });
  const born = (await p.locator('[data-plan-said]').textContent()).match(/REL-\d+/)[0];
  assert.equal(await card(p, born).getAttribute('data-parent'), k.side);
  await card(p, born).click();
  await p.fill('[data-plan="edge"] .di-input', k.steps[0]);
  await p.keyboard.press('Enter');
  const tie = p.locator(`.dag-edge[data-from="${k.steps[0]}"][data-to="${born}"]`);
  await tie.waitFor({ state: 'attached' });
  await p.locator('.di-rel--needs .di-cut').click();
  await tie.waitFor({ state: 'detached' });
  ok('light the critical path; add a child and an edge, and remove the edge, without leaving the graph');

  // News from others is drawn in place.
  const moves = await p.evaluate(() => { window.stayed = true; return document.querySelector('.dag-stage').style.transform.match(/scale.*/)[0]; });
  await k.api(`/nodes/${born}/blocks`, { schema: 'body@1', body: 'Words from another agent.' });
  await p.locator('[data-di="text"]', { hasText: 'Words from another agent.' }).waitFor({ timeout: 10000 });
  const late = (await k.api('/streams/REL/nodes', { title: 'Made elsewhere', parent: k.side })).node;
  await card(p, late).waitFor({ timeout: 10000 });
  assert.equal(await p.locator('[data-di="key"]').textContent(), born);
  assert.equal(await p.evaluate(() => window.stayed && document.querySelector('.dag-stage').style.transform.match(/scale.*/)[0]), moves);
  ok('a new description and a new issue appear in place, with the selection and the zoom kept');

  // Replay steps in place: what the reader had on stays on, and the past offers nothing to change.
  const last = await p.evaluate(() => Number(document.querySelector('.app').getAttribute('data-live-seq')));
  await p.goto(`${base}/s/REL/dag/${k.top}?at=${last}`);
  await p.locator('.dag-frame.is-live').waitFor();
  await p.locator('[data-dag-critical]').click();
  // The filter applies a moment after the last key and fits the graph again, which would undo a zoom
  // made before it. The button that clears it comes up in the same turn.
  assert(await p.locator('[data-dag-clear]').isHidden());
  await p.fill('[data-dag-filter]', 'Step');
  await p.locator('[data-dag-clear]').waitFor();
  await p.locator('[data-dag-zoom="in"]').click();
  const looks = () => p.evaluate(() => {
    const bar = document.querySelector('.scrub.is-replay').getBoundingClientRect(), strip = document.querySelector('.ms-strip').getBoundingClientRect();
    return {
      stayed: window.stayed === true, lit: document.querySelector('.dag-frame').classList.contains('is-lit'), filter: document.querySelector('[data-dag-filter]').value,
      zoom: document.querySelector('.dag-stage').style.transform.match(/scale.*/)[0], clipped: strip.top < bar.bottom - 1 && strip.bottom > bar.bottom + 1,
      changes: document.querySelectorAll('#content :is(.di-plan,.di-cut,form[method="post"])').length,
    };
  });
  await p.evaluate(() => { window.stayed = true; });
  const had = await looks();
  assert(had.lit && !had.clipped && had.changes === 0);
  for (const by of [-1, -1, 1]) {
    const from = new URL(p.url()).searchParams.get('at');
    await p.locator(`[data-scrub-step="${by}"],[data-scrub-step="+${by}"]`).first().click();
    await p.waitForFunction(was => new URL(window.location).searchParams.get('at') !== was, from);
    await p.locator('.scrub:not([aria-busy="true"])').waitFor();
    assert.deepEqual(await looks(), had);
  }
  ok('replay steps keep the critical path, the filter and the zoom, clip nothing and offer no changes');

  // Every issue over a deep one, from the topmost down.
  const over = () => p.locator('a:is(.causal-pill--over,.causal-pill--parent)').evaluateAll(all => all.map(a => a.getAttribute('href')));
  await p.goto(`${base}/n/${k.steps[0]}`);
  assert.deepEqual(await over(), [`/n/${k.top}`, `/n/${k.epic}`]);
  await p.locator('.causal-pill--over').click();
  assert.equal(new URL(p.url()).pathname, `/n/${k.top}`);
  await p.locator('.detail-top').waitFor();
  assert.deepEqual(await over(), []);
  await p.goto(`${base}/n/${k.epic}`);
  assert.deepEqual(await over(), [`/n/${k.top}`]);
  // The small graph on that page folds in place too.
  await foldHistory(p, k.epic, k.steps[0], 'small graph', true);
  const small = p.locator(`.dag-frame--mini [data-toggle="${k.epic}"]`);
  await small.scrollIntoViewIfNeeded(); await refitted(p, k.epic, 'small graph: fold', () => small.click());
  ok('small graph: Back opens a folded card again, and Forward folds it, at the same address');
  ok('a deep issue links to each issue over it');

  for (const [where, url] of [['landing', `${base}/`], ...(exported ? [['exported', pathToFileURL(resolve(exported)).href]] : [])]) {
    const q = await c.newPage();
    await q.goto(url);
    const now = async () => Number(await q.locator('[data-rp-rail]').getAttribute('aria-valuenow'));
    const held = key => q.locator(`[data-rp] [data-key="${key}"]`).getAttribute('data-state');
    await q.locator('[data-rp-rail]').focus();
    await q.keyboard.press('Home');
    assert.equal(await now(), 1);
    assert.equal(await held('APP-4'), 'ready');
    const first = await q.locator('[data-rp-root]').textContent();
    await q.locator('[data-rp-on]').click();
    assert.equal(await held('APP-4'), 'active');
    assert.notEqual(await q.locator('[data-rp-root]').textContent(), first);
    await q.locator('[data-rp-rail]').focus();
    await q.keyboard.press('End');
    assert.equal(await q.locator('[data-rp] .dag-node--done').count(), 10);
    ok(`${where}: the replay steps through the release`);
    await q.close();
  }
  assert.deepEqual(errors, []);
} catch (e) {
  console.error(e); status = 1;
} finally {
  await browser?.close();
  const gone = new Promise(r => server.once('exit', r));
  if (server.exitCode === null) { server.kill('SIGTERM'); await gone; }
  rmSync(work, { recursive: true, force: true });
}
process.exit(status);
