#!/usr/bin/env node
//
// The ways between the pages of drip, on a desktop and on a phone, against a compiled drip binary with
// a database of its own in a temporary directory: the way back to the last chat, the rail and the bar
// of a phone with its menu, permission cards on the page of an issue and in the control room, the
// newest talks there, and deleting a saved view.
//
//   PLAYWRIGHT=/path/to/playwright/index.mjs scripts/verify-cockpit.mjs --bin ./drip
//
//   --port N      the port of the scratch server (default 14825)
//   --chrome PATH the browser to start (default: the one Playwright installed)
//   --shots DIR   also save screenshots
//
// Any console error, which includes what the content security policy refused, fails the run.

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const args = process.argv.slice(2);
const option = (name, or) => { const at = args.indexOf(name); return at < 0 ? or : args[at + 1]; };
const port = option('--port', '14825'), chrome = option('--chrome'), shots = option('--shots');
if (!option('--bin')) { console.error('verify-cockpit: --bin is needed'); process.exit(2); }
const bin = resolve(option('--bin'));
if (shots) mkdirSync(shots, { recursive: true });
const { chromium } = await import(process.env.PLAYWRIGHT ?? 'playwright');

const work = mkdtempSync(join(tmpdir(), 'verify-cockpit.')), base = `http://127.0.0.1:${port}`;
const clean = { HOME: work, USER: 'founder', PATH: process.env.PATH, DRIP_NO_REPO_CONFIG: '1' };
const server = spawn(bin, ['up', '--db', join(work, 'drip.db'), '--port', port], { cwd: work, env: clean, stdio: ['ignore', 'pipe', 'pipe'] });
process.on('exit', () => server.kill());
for (const s of ['SIGINT', 'SIGTERM']) process.on(s, () => process.exit(130));
let said = '', browser, status = 0;
for (const out of [server.stdout, server.stderr]) out.on('data', d => { said += d; });

const sleep = ms => new Promise(r => setTimeout(r, ms));
const ok = what => console.log(`ok  ${what}`);

/// Starts `drip` with `token`. `.done` has its exit status, what it wrote, and when it ended.
const start = (token, argv, input = '') => {
  const p = spawn(bin, argv, { cwd: work, env: { ...clean, DRIP_URL: base, DRIP_TOKEN: token }, stdio: ['pipe', 'pipe', 'pipe'] });
  let out = '', err = '';
  p.stdout.on('data', d => { out += d; }); p.stderr.on('data', d => { err += d; });
  // A command that reads no input may be gone before this is written.
  p.stdin.on('error', () => {}); p.stdin.end(input);
  return { done: new Promise(r => p.once('exit', () => { const at = performance.now(); p.once('close', code => r({ code, out, err, at })); })) };
};
const drip = async (token, argv, input) => {
  const r = await start(token, argv, input).done;
  assert.equal(r.code, 0, `drip ${argv.join(' ')}: ${r.code} ${r.err}${r.out}`);
  return r.out;
};
const json = async (token, argv, input) => JSON.parse(await drip(token, [...argv, '--json'], input));

const SIZES = [['desktop', { width: 1440, height: 900 }, {}], ['phone', { width: 390, height: 844 }, { hasTouch: true, isMobile: true }]];

try {
  let root;
  for (let i = 0; i < 200 && !root; i++) { await sleep(50); root = said.match(/keep it safe\): (\S+)/)?.[1]; }
  assert(root, `the server did not start: ${said}`);
  await drip(root, ['stream', 'ENG', 'Engineering']);
  for (const key of ['LEGAL', 'DESIGN', 'TRAVEL']) await drip(root, ['stream', key, `The work of ${key}`]);
  await drip(root, ['new', 'Ship the parser', '--stream', 'ENG']);
  await drip(root, ['chat', 'channel', 'new', 'product-strategy']);
  const agent = (await json(root, ['spawn', 'agent', '--rights', 'read,write'])).token;
  const top = (await json(root, ['chat', 'say', 'eng', 'Where is the parser?'])).id;
  await drip(agent, ['chat', 'reply', 'eng', String(top), '**Almost** there']);
  await drip(root, ['chat', 'say', 'product-strategy', 'A plan for spring']);
  await fetch(`${base}/api/v1/docs`, { method: 'POST', headers: { authorization: `Bearer ${root}`, 'content-type': 'application/json' }, body: JSON.stringify({ slug: 'unused', title: 'Unused', body: 'x' }) });
  const saved = await (await fetch(`${base}/api/v1/chat/messages/${top}/save-doc`, { method: 'POST', headers: { authorization: `Bearer ${root}`, 'content-type': 'application/json' }, body: JSON.stringify({ slug: 'the-parser' }) })).json();

  browser = await chromium.launch(chrome ? { executablePath: chrome } : { channel: 'chromium' });
  const errors = [];
  const run = async ([size, viewport, more]) => {
    const c = await browser.newContext({ viewport, reducedMotion: 'reduce', ...more }), phone = size === 'phone';
    c.setDefaultTimeout(8000);
    const p = await c.newPage();
    p.on('pageerror', e => errors.push(`${size} ${p.url()}: ${e.message}`));
    p.on('console', m => { if (m.type() === 'error') errors.push(`${size} ${p.url()}: ${m.text()}`); });
    p.on('response', r => { if (r.status() >= 400) errors.push(`${size} ${r.status()} ${r.url()}`); });
    const done = what => ok(`${size}: ${what}`);
    const shot = name => shots && p.screenshot({ path: join(shots, `${name}-${size}.png`) });
    const press = l => phone ? l.tap() : l.click();
    const at = path => p.waitForURL(u => u.pathname === path);
    const fits = async what => { const over = await p.evaluate(() => document.documentElement.scrollWidth - innerWidth); assert(over <= 0, `${what} is ${over}px too wide`); };
    await p.goto(`${base}/signin`); await p.fill('#signin-token', root); await p.click('button[type=submit]');
    await p.waitForURL(u => !u.pathname.startsWith('/signin'));
    const stop = name => p.locator(`.rail a[aria-label^="${name}"]`).filter({ visible: true }).first();

    // ---- the last chat
    await press(stop('Chats')); await at('/chat/hq');
    await p.goto(`${base}/chat/eng`);
    // Gone to inside the page, without a new one.
    await press(p.locator(phone ? '.chat-switch a' : '.rail-channel').filter({ hasText: 'product-strategy' })); await at('/chat/product-strategy');
    await p.locator('.chat-main h1', { hasText: '#product-strategy' }).waitFor();
    // The stops of a stream come and go with its channel, still without a new page. On a phone a chat
    // keeps that height for its messages.
    const stops = () => p.evaluate(() => [...document.querySelectorAll('.rail-views a')].filter(e => e.checkVisibility()).map(e => e.getAttribute('aria-label')));
    // What is lit to the eye: one link, whatever the page.
    const lit = () => p.evaluate(() => [...document.querySelectorAll('.rail a.rail-item')].filter(e => e.checkVisibility() && getComputedStyle(e).backgroundImage !== 'none').map(e => e.getAttribute('aria-label')));
    assert.deepEqual(await lit(), [phone ? 'Chats' : '#product-strategy']);
    assert.deepEqual(await stops(), [], 'the stops of ENG stay on a channel of no stream');
    await press(p.locator(phone ? '.chat-switch a' : '.rail-project').filter({ hasText: /eng/i })); await at('/chat/eng');
    await p.locator('.chat-main h1', { hasText: '#eng' }).waitFor();
    assert.deepEqual(await stops(), phone ? [] : ['#chat', 'Board', 'List', 'Graph']);
    assert.deepEqual(await lit(), phone ? ['Chats'] : ['#chat']);
    if (!phone) {
      const chord = async key => { await p.evaluate(() => document.activeElement?.blur()); await p.keyboard.press('g'); await p.keyboard.press(key); };
      await chord('o'); await p.waitForURL('**/docs?stream=ENG'); await chord('m'); await at('/chat/eng');
    }
    await shot('chat-stream');
    await press(p.locator(phone ? '.chat-switch a' : '.rail-channel').filter({ hasText: 'product-strategy' })); await at('/chat/product-strategy');
    await p.locator('.chat-main h1', { hasText: '#product-strategy' }).waitFor();
    await p.goto(`${base}/control`); await press(stop('Chats')); await at('/chat/product-strategy');
    // Another tab that has #hq open, and hears of news, was not gone to.
    const other = await c.newPage();
    await other.goto(`${base}/chat/hq`); await p.goto(`${base}/chat/eng`);
    const news = other.waitForResponse(r => r.url().endsWith('/chat/hq'));
    await drip(agent, ['chat', 'say', 'hq', `news for ${size}`]); await news; await other.close();
    await p.goto(`${base}/control`); await press(stop('Chats')); await at('/chat/eng');
    await p.goto(`${base}/chat#new-chat`); await at('/chat/eng'); await p.locator('#chat-slug').waitFor();
    done('the chats open the room that was open last, and new chats still have their form');

    // ---- the rail
    await p.goto(`${base}/s/ENG/board`);
    const rail = await p.evaluate(() => [...document.querySelectorAll('.rail a,.rail summary,.rail button')].filter(e => e.checkVisibility()).map(e => {
      const r = e.getBoundingClientRect(); return { name: e.getAttribute('aria-label') ?? e.textContent.trim(), strip: !!e.closest('.rail-views'), left: r.left, right: r.right, top: r.top, bottom: r.bottom };
    }));
    const names = rail.filter(x => !x.strip).map(x => x.name.split(',')[0]), strip = rail.filter(x => x.strip);
    // Every other project is one line, and on a phone none at all. ENG is open, so it is no link itself.
    for (const key of ['LEGAL', 'DESIGN', 'TRAVEL', 'ENG']) assert.equal(names.filter(n => n === key).length, phone || key === 'ENG' ? 0 : 1, `the rail names ${key}: ${names}`);
    assert.deepEqual(strip.map(x => x.name), ['#chat', 'Board', 'List', 'Graph']);
    for (const [path, name] of [['board', 'Board'], ['list', 'List'], ['dag', 'Graph']]) { await p.goto(`${base}/s/ENG/${path}`); assert.deepEqual(await lit(), [phone ? 'Issues' : name]); assert.equal(await p.locator('.rail [aria-current=page]').filter({ visible: true }).count(), 1); }
    await p.goto(`${base}/s/ENG/board`);
    if (phone) {
      assert.deepEqual(names, ['Control room', 'Chats', 'Docs', 'Issues', 'More pages']);
      for (const x of rail) assert(x.left >= 0 && x.right <= 390 && x.bottom <= 844, `outside the window: ${JSON.stringify(x)}`);
      const bar = rail.filter(x => !x.strip);
      for (let i = 1; i < bar.length; i++) assert(bar[i].left >= bar[i - 1].right - 0.5, `${bar[i].name} lies over ${bar[i - 1].name}`);
      assert(strip.every(x => x.bottom <= bar[0].top + 1), 'the strip lies over the bar');
    } else { assert.deepEqual(names.filter(n => ['Control room', 'Chats', 'Docs', 'Issues', 'Projects', 'More pages'].includes(n)), ['Control room', 'Chats', 'Docs', 'Projects', 'More pages']); }
    await fits('the board'); await shot('board');
    await press(p.locator('.rail-views a[aria-label="List"]')); await at('/s/ENG/list');
    await press(stop(phone ? 'Issues' : 'Projects')); await at('/s');
    if (phone) { await press(p.locator('a.stream-card[href="/s/LEGAL/board"]')); await at('/s/LEGAL/board'); }
    else { await p.locator('.rail-project', { hasText: 'LEGAL' }).click(); await at('/chat/legal'); await p.locator('.rail-open', { hasText: 'LEGAL' }).waitFor(); assert.deepEqual(await lit(), ['#chat']); }
    done('the rail has its stops and the pages of this stream, and another stream is one press away');

    // ---- the menu
    const menu = p.locator('.rail-more'), inside = menu.locator('a[href="/agents"]');
    for (const path of ['/agents', '/log', '/views', '/settings', '/v/board']) {
      await p.goto(base + path);
      assert.equal(await inside.isVisible(), !phone, `${path} ${phone ? 'opens' : 'shuts'} the menu by itself`);
      if (path === '/agents') await shot('agents');
    }
    if (phone) {
      const shutBy = async (how, what) => { await menu.locator('summary').tap(); await inside.waitFor(); await how(); await inside.waitFor({ state: 'hidden' }); assert(!await menu.evaluate(e => e.open), what); };
      await shutBy(() => p.keyboard.press('Escape'), 'Escape leaves it open');
      await shutBy(() => p.touchscreen.tap(200, 200), 'a tap beside it leaves it open');
      await shutBy(() => menu.locator('summary').tap(), 'its own button leaves it open');
      await menu.locator('summary').tap(); await menu.getByRole('button', { name: 'Sign out' }).waitFor(); await shot('menu');
      await inside.tap(); await at('/agents'); assert(!await inside.isVisible());
      // Out of a window that was wide when the page came.
      await p.setViewportSize({ width: 900, height: 844 }); await p.goto(`${base}/views`); assert(await inside.isVisible());
      await p.setViewportSize(viewport); assert(!await inside.isVisible()); await menu.locator('summary').tap(); await inside.waitFor();
    }
    done('the menu opens when asked to, and Escape or a tap beside it shuts it');

    /// Takes back the one request for `cmd` that waits, as the agent that asked would.
    const takeBack = async cmd => {
      const id = (await json(root, ['permit', 'ls'])).find(x => x.command === cmd).id;
      const r = await fetch(`${base}/api/v1/permissions/${id}/cancel`, { method: 'POST', headers: { authorization: `Bearer ${agent}`, 'content-type': 'application/json' }, body: '{"note":"Answered in the terminal"}' });
      assert.equal(r.status, 200); assert.equal((await r.json()).status, 'cancelled');
    };

    // ---- permissions on the page of an issue
    const PUSH = `git push origin drip/ENG-1-${size}`, card = p.locator('.chat-ask', { hasText: PUSH });
    const ask = (...more) => start(agent, ['permit', '--tool', 'Bash', '--cmd', PUSH, '--timeout', '40', ...more]);
    await p.goto(`${base}/n/ENG-1`); await p.waitForTimeout(600);
    for (const [button, code, channel] of [['Allow once', 0, 'hq'], ['Allow for session', 0, 'eng'], ['Deny', 2, 'product-strategy']]) {
      const waits = ask('--channel', channel);
      await card.waitFor(); await fits('an issue with a card');
      assert.equal(await p.locator('[data-ask-say]').textContent(), '', 'the last answer stands over a new card');
      assert((await card.boundingBox()).y < (await p.locator('.detail-title').boundingBox()).y, 'the card is not at the top');
      if (code) await card.getByLabel('Note').fill('not before noon');
      // Enter in the note is a new line, and no answer.
      if (code) { await card.getByLabel('Note').press('Enter'); await p.waitForTimeout(200); assert(await card.isVisible()); }
      await shot(`issue-${code}-${channel}`);
      await press(card.getByRole('button', { name: button, exact: true }));
      assert.equal((await waits.done).code, code); await card.waitFor({ state: 'detached' });
    }
    await p.goto(`${base}/chat/product-strategy`); await p.getByText('not before noon').last().waitFor({ state: 'attached' });
    done('a card comes to the page of its issue by itself, and one press lets the worker go on');
    await p.goto(`${base}/n/ENG-1`); await p.waitForTimeout(600);
    const gone = ask('--channel', 'eng'); await card.waitFor();
    await takeBack(PUSH); await card.waitFor({ state: 'detached' }); assert.equal((await gone.done).code, 2);
    done('a request that is taken back leaves the page of its issue by itself');

    // ---- the control room
    await p.goto(`${base}/control?stream=ENG`);
    if (phone) { const y = (await p.locator('[data-ctl="needs"]').boundingBox()).y; assert(y <= 200, `what needs the reader starts only at ${y}px`); }
    await p.goto(`${base}/control`); await p.waitForTimeout(600);
    const room = p.locator('[data-ctl="needs"]'), total = () => p.locator('[data-control]').getAttribute('data-needs-total').then(Number), before = await total();
    const held = ask('--channel', 'eng');
    await room.locator('.chat-ask', { hasText: PUSH }).waitFor(); assert.equal(await total(), before + 1);
    assert.equal(await p.locator('.rail-count').textContent(), String(before + 1));
    await fits('the control room'); await shot('control');
    const note = room.locator('.chat-ask', { hasText: PUSH }).getByLabel('Note'); await note.fill('half a word');
    await drip(agent, ['chat', 'say', 'eng', `Done with ${size}`]);
    const talks = p.locator('[data-ctl="chats"]'); await talks.getByText(`Done with ${size}`).waitFor();
    assert.equal(await note.inputValue(), 'half a word', 'news took the note away');
    await note.press('Enter'); await p.waitForTimeout(200);
    assert.equal(await note.inputValue(), 'half a word\n', 'Enter in the note is not a new line'); assert.equal(await total(), before + 1);
    await press(room.getByRole('button', { name: 'Allow once' })); assert.equal((await held.done).code, 0);
    await room.locator('.chat-ask', { hasText: PUSH }).waitFor({ state: 'detached' }); assert.equal(await total(), before);
    const back = ask('--channel', 'eng'), again = room.locator('.chat-ask', { hasText: PUSH });
    await again.waitFor(); assert.equal(await total(), before + 1);
    await takeBack(PUSH); await again.waitFor({ state: 'detached' }); assert.equal((await back.done).code, 2);
    assert.equal(await total(), before); assert.equal(await p.locator('.rail-count').textContent(), String(before));
    assert.equal(await talks.locator('.badge').isVisible(), false);
    await press(talks.getByText('Almost there')); await p.waitForURL(u => u.search === `?thread=${top}`);
    await p.goto(`${base}/control`); await press(talks.getByRole('link', { name: '#product-strategy' }).first()); await at('/chat/product-strategy');
    await p.goto(`${base}/docs/${saved.slug}`); await press(p.locator('.crumbs a', { hasText: '#eng' })); await at('/chat/eng');
    done('the control room shows what waits and what was said, live, and channels are one press away');

    // ---- saved views
    for (const from of ['/views', '/v/']) {
      const slug = `fifteen-children-${size}`;
      await fetch(`${base}/api/v1/views`, { method: 'POST', headers: { authorization: `Bearer ${root}`, 'content-type': 'application/json' }, body: JSON.stringify({ slug, title: 'Fifteen', layout: 'list' }) });
      await p.goto(base + (from === '/v/' ? from + slug : from));
      const drop = p.locator(`.view-drop:has([aria-label="Delete view ${slug}"])`), sure = drop.getByRole('button', { name: 'Delete view', exact: true });
      assert(!await sure.isVisible(), 'nobody was asked whether they are sure');
      await press(drop.locator('summary')); await sure.waitFor(); await fits('the question'); await shot(`delete${from.replaceAll('/', '-')}`);
      const box = await drop.locator('form').boundingBox(); assert(box.x >= 0 && box.x + box.width <= viewport.width, 'the question is cut off');
      await Promise.all([p.waitForEvent('framenavigated'), press(sure)]); await at('/views');
      assert.equal(await p.getByText(slug).count(), 0);
    }
    done('a saved view is deleted from its page and from the list, once confirmed');
    await c.close();
  };
  for (const s of SIZES) await run(s);
  assert.deepEqual(errors, []);
  ok('no console error, and nothing that the content security policy refused');
} catch (e) {
  console.error(e); status = 1;
} finally {
  await browser?.close();
  const gone = new Promise(r => server.once('exit', r));
  if (server.exitCode === null) { server.kill('SIGTERM'); await gone; }
  rmSync(work, { recursive: true, force: true });
}
process.exit(status);
