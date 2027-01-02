#!/usr/bin/env node
//
// Talks in the chats from the CLI and from a real browser at once, against a compiled drip binary
// with a database of its own in a temporary directory: channels, threads, diffs, promotion, the
// permission that holds `drip permit` until a person presses a button, the palette, and Back. Then, at
// the size of a desktop and of a phone: a board made with its channel, the Captain picker and a Captain
// spawned from it, Quote, the decisions and messages out of sight, drafts, refusals and Escape, and the
// messages of bots: a Captain's that folds, and a worker's that is one line. Also
// plays the bars and the keyboard of a phone over the chats, and measures the board at that size.
//
//   PLAYWRIGHT=/path/to/playwright/index.mjs scripts/verify-chat.mjs --bin ./drip
//
//   --port N      the port of the scratch server (default 14820)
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
const port = option('--port', '14820'), chrome = option('--chrome'), shots = option('--shots');
if (!option('--bin')) { console.error('verify-chat: --bin is needed'); process.exit(2); }
const bin = resolve(option('--bin'));
if (shots) mkdirSync(shots, { recursive: true });
const { chromium } = await import(process.env.PLAYWRIGHT ?? 'playwright');

// A decision is a write, and a write wakes whoever waits: this is far more than that takes.
const PERMIT_MS = 250;

const work = mkdtempSync(join(tmpdir(), 'verify-chat.')), base = `http://127.0.0.1:${port}`;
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

const DIFF = '--- a/src/plan.txt\n+++ b/src/plan.txt\n@@ -1,2 +1,2 @@\n keep\n-the old plan\n+the new plan\n';
const PUSH = 'git push origin main';
const LAN = 'http://100.115.103.46:8765/bot-chat-architecture.html', WIKI = 'https://en.wikipedia.org/wiki/Blood_(language)';

try {
  let root;
  for (let i = 0; i < 200 && !root; i++) { await sleep(50); root = said.match(/keep it safe\): (\S+)/)?.[1]; }
  assert(root, `the server did not start: ${said}`);

  // ---- from the CLI
  await drip(root, ['stream', 'ENG', 'Engineering']);
  await drip(root, ['new', 'Zanzibar import fails', '--stream', 'ENG']);
  await drip(root, ['new', 'Waits alone', '--stream', 'ENG', '--label', 'status=backlog']);
  const agent = (await json(root, ['spawn', 'agent', '--rights', 'read,write'])).token;
  await drip(root, ['chat', 'channel', 'new', 'product-strategy']);
  const top = (await json(root, ['chat', 'say', 'product-strategy', 'First brainstorm'])).id;
  await drip(agent, ['chat', 'reply', 'product-strategy', String(top), 'Zanzibar should come first']);
  await drip(agent, ['chat', 'diff', String(top), '--file', '-', '--summary', 'The plan'], DIFF);
  await drip(root, ['chat', 'say', 'eng', 'Engines only']);
  await drip(root, ['chat', 'say', 'hq', '-'], `Read ${LAN}\n(or ${WIKI}).\nThen ask #product-strategy, not #nowhere or \`#eng\``);
  const before = (await json(root, ['log', '--verify'])), made = await json(root, ['chat', 'promote', String(top), '--stream', 'ENG']);
  assert.match(made.issue_key, /^ENG-\d+$/);
  ok(`the CLI made a channel, a thread and a diff, and promoted it to ${made.issue_key}`);

  // ---- in the browser
  browser = await chromium.launch(chrome ? { executablePath: chrome } : { channel: 'chromium' });
  const errors = [];
  const open = async (viewport, more = {}) => {
    const c = await browser.newContext({ viewport, reducedMotion: 'reduce', ...more });
    c.setDefaultTimeout(8000);
    c.on('page', q => {
      q.on('pageerror', e => errors.push(`${q.url()}: ${e.message}`));
      q.on('console', m => { if (m.type() === 'error') errors.push(`${q.url()}: ${m.text()}`); });
      q.on('response', r => { if (r.status() >= 400) errors.push(`${r.status()} ${r.url()}`); });
    });
    const p = await c.newPage();
    await p.goto(`${base}/signin`); await p.fill('#signin-token', root); await p.click('button[type=submit]');
    await p.waitForURL(u => !u.pathname.startsWith('/signin'));
    return p;
  };
  const shot = (p, name) => shots && p.screenshot({ path: join(shots, `${name}.png`) });
  /// The box of the head of a chat. News draws the whole chat anew, and a head replaced while it is measured has none.
  const headBox = async p => {
    const head = p.locator('.chat-main>.chat-head');
    for (let i = 0; i < 20; i++) { await head.waitFor({ state: 'visible' }); const r = await head.boundingBox(); if (r) return r; }
    throw Error(`the head of ${p.url()} is not drawn`);
  };
  const thread = `/chat/product-strategy?thread=${top}`;
  for (const [name, viewport, more] of [['desktop', { width: 1440, height: 900 }], ['phone', { width: 390, height: 844 }, { hasTouch: true, isMobile: true }]]) {
    const p = await open(viewport, more);
    for (const [at, path, text] of [['hq', '/chat/hq', '#hq'], ['first', '/chat', '#hq'], ['channel', '/chat/product-strategy', 'First brainstorm'], ['thread', thread, 'Zanzibar should come first'], ['changes', `${thread}&tab=changes`, 'the new plan'], ['stream', '/s/ENG/chat', 'Engines only']]) {
      const r = await p.goto(base + path);
      assert.equal(r.status(), 200);
      // Only the chats as a whole lead on, to the channel that was open last.
      assert.equal(r.request().redirectedFrom() !== null, path === '/chat', `${path} redirects`);
      await p.locator('.chat').getByText(text).filter({ visible: true }).first().waitFor();
      const over = await p.evaluate(() => document.documentElement.scrollWidth - innerWidth);
      assert(over <= 0, `${path} is ${over}px too wide at ${viewport.width}`);
      await shot(p, `${at}-${name}`);
    }
    await p.context().close();
    ok(`every chat page opens at ${viewport.width}x${viewport.height}, no wider than the window`);
  }

  // ---- a phone
  // Chromium has neither the bars of Safari, which make 100dvh less than 100vh, nor a keyboard that
  // lies over the page, so both are played here.
  const BARS = 120, KEYS = 336;
  for (const c of ['product-strategy', 'eng']) for (const i of [1, 2, 3, 4, 5, 6, 7, 8]) await drip(root, ['chat', 'say', c, `Line ${i} of a talk that is longer than the screen of a phone, so that it has to scroll`]);
  const q = await open({ width: 390, height: 844 }, { hasTouch: true, isMobile: true });
  await q.addInitScript(() => {
    const fake = Object.assign(new EventTarget(), { height: innerHeight, width: innerWidth, scale: 1, offsetTop: 0, offsetLeft: 0 });
    Object.defineProperty(window, 'visualViewport', { value: fake });
  });
  let played = 0;
  await q.route(/\/assets\/.*\.css/, async r => {
    const got = await r.fetch(), css = await got.text();
    played += css.split('100dvh').length - 1;
    await r.fulfill({ response: got, body: css.replaceAll('100dvh', `calc(100vh - ${BARS}px)`) });
  });
  const look = () => q.evaluate(() => {
    const box = s => { const r = document.querySelector(s).getBoundingClientRect(); return { top: r.top, bottom: r.bottom, height: r.height }; };
    const feed = document.querySelector('.chat-feed');
    window.scrollTo(0, 500);
    return { scrolled: window.scrollY, page: document.documentElement.scrollHeight - innerHeight, app: box('.app'), bar: box('.topbar'), pick: box('.chat-switch'), head: box('.chat-head'), feed: box('.chat-feed'), last: box('.chat-feed>:last-child'), write: box('.chat-main .chat-compose'), rail: box('.rail'), left: feed.scrollHeight - feed.scrollTop - feed.clientHeight };
  });
  const keyboard = (height, scale = 1) => q.evaluate(([h, s]) => { Object.assign(visualViewport, { height: h, scale: s }); visualViewport.dispatchEvent(new Event('resize')); }, [height, scale]);
  const fits = (at, app, end, what) => {
    const near = (x, y) => Math.abs(x - y) < 1, all = `${what}: ${JSON.stringify(at)}`;
    assert(at.scrolled === 0 && at.page <= 0, `the page scrolls ${all}`);
    assert(near(at.app.height, app), `the app is not ${app} high ${all}`);
    assert(near(at.bar.top, 0) && near(at.pick.top, at.bar.bottom) && near(at.head.top, at.pick.bottom) && near(at.feed.top, at.head.bottom), `the head is not under the bar ${all}`);
    assert(near(at.write.bottom, end) && near(at.feed.bottom, at.write.top), `the composer does not end at ${end} ${all}`);
    assert(at.feed.height > 80 && at.left < 2 && at.last.bottom <= at.feed.bottom + 1, `the last message is out of sight ${all}`);
  };
  for (const path of ['/chat/product-strategy', '/chat/eng']) {
    await q.goto(base + path); await q.locator('.chat-row').first().waitFor();
    assert(played > 0, 'no style sheet uses 100dvh');
    const calm = await look();
    fits(calm, 844 - BARS, 844 - BARS - 56, path);
    await q.locator('.chat-main textarea').tap(); await keyboard(844 - KEYS);
    const typing = await look();
    fits(typing, 844 - KEYS, 844 - KEYS, `${path} with the keyboard`); assert.equal(typing.rail.height, 0);
    await shot(q, `keyboard${path.replaceAll('/', '-')}`);
    await keyboard(844); fits(await look(), 844 - BARS, 844 - BARS - 56, `${path} after the keyboard`);
    // Zoomed in twofold, half of the page is in sight, and no keyboard is there.
    await keyboard(422, 2); assert.equal((await look()).rail.height, 56, 'a zoom passes for the keyboard');
  }
  await q.context().close();
  ok(`on a phone the composer ends at the rail or at the keyboard, and only the messages scroll`);

  const k = await open({ width: 390, height: 844 }, { hasTouch: true, isMobile: true });
  await k.goto(`${base}/s/ENG/board`);
  const board = await k.evaluate(() => {
    const strip = document.querySelector('[data-board-columns]');
    return {
      rows: new Set([...strip.querySelectorAll('a')].map(a => Math.round(a.getBoundingClientRect().top))).size, page: document.documentElement.scrollWidth - innerWidth,
      empty: [...document.querySelectorAll('.col')].map(c => Math.round(c.getBoundingClientRect().bottom - c.querySelector('.col-body').lastElementChild.getBoundingClientRect().bottom)),
    };
  });
  await shot(k, 'board-phone');
  assert.equal(board.rows, 1, 'the columns to show take more than one row'); assert(board.page <= 0);
  assert(board.empty.length > 2 && board.empty.every(n => n < 20), `columns are longer than their cards: ${board.empty}`);
  await k.context().close();
  ok('on a phone the board has one row of columns to pick, and no column is longer than its cards');

  const p = await open({ width: 1440, height: 900 });
  const here = () => p.evaluate(() => location.pathname + location.search);
  const title = text => p.locator('.chat-main h1', { hasText: text }).waitFor();
  const drawer = p.locator('[data-chat-drawer]');

  // Channels, threads and tabs without a new page, and back through all of them.
  await p.goto(`${base}/chat/hq`);
  await p.evaluate(() => { window.same = true; });
  await p.locator('.rail-channel[href="/chat/product-strategy"]').click(); await title('#product-strategy');
  await p.locator('[data-opens]').first().click(); await drawer.getByText('Zanzibar should come first').waitFor();
  assert.equal(await here(), thread);
  await drawer.getByRole('link', { name: 'Changes' }).click(); await drawer.locator('.diff-row--add').getByText('the new plan').waitFor();
  assert.equal(await here(), `${thread}&tab=changes`);
  await p.goBack(); await drawer.getByText('Zanzibar should come first').waitFor();
  await p.goBack(); await drawer.waitFor({ state: 'hidden' });
  await p.goBack(); await title('#hq');
  await p.goForward(); await title('#product-strategy');
  await p.goForward(); await drawer.getByText('Zanzibar should come first').waitFor();
  assert(await p.evaluate(() => window.same), 'the page was loaded anew');
  ok('channels, the thread and its changes have addresses, and Back and Forward walk them in one page');

  // URLs and channels in a message.
  await p.goto(`${base}/chat/hq`); await p.evaluate(() => { window.same = true; });
  const row = p.locator('.chat-feed .chat-row', { hasText: 'Read http' }), links = row.locator('.md a');
  assert.deepEqual(await links.evaluateAll(all => all.map(a => [a.textContent, a.getAttribute('href'), a.target, a.rel])),
    [[LAN, LAN, '_blank', 'noopener noreferrer'], [WIKI, WIKI, '_blank', 'noopener noreferrer'], ['#product-strategy', '/chat/product-strategy', '', '']]);
  assert.equal((await row.locator('.md').innerText()).trim(), `Read ${LAN}\n(or ${WIKI}).\nThen ask #product-strategy, not #nowhere or #eng`);
  await shot(p, 'links');
  await p.context().route(LAN, r => r.fulfill({ contentType: 'text/html', body: '<title>there</title>' }));
  const [tab] = await Promise.all([p.context().waitForEvent('page'), links.first().click()]);
  await tab.waitForURL(LAN); assert.equal(await tab.evaluate(() => window.opener), null); await tab.close();
  await links.last().click(); await title('#product-strategy');
  assert(await p.evaluate(() => window.same), 'a channel link loaded the page anew');
  ok('a bare URL opens in a tab of its own, a channel in the same page, and lines stay lines');
  await p.goto(`${base}${thread}`); await drawer.getByText('Zanzibar should come first').waitFor();

  // Out to the issue and back.
  await drawer.locator(`a[href="/n/${made.issue_key}"]`).first().click(); await p.waitForURL(`**/n/${made.issue_key}`);
  await p.goBack(); await drawer.getByText('Zanzibar should come first').waitFor();
  await p.goForward(); await p.waitForURL(`**/n/${made.issue_key}`);
  await p.goBack(); await drawer.getByText('Zanzibar should come first').waitFor();
  ok('Back and Forward cross between a thread and an issue');

  // A reply typed here reaches the CLI, and one from there reaches the page while a draft waits.
  await drawer.locator('textarea').fill('Typed in the browser'); await drawer.locator('textarea').press('Enter');
  await drawer.locator('.chat-row', { hasText: 'Typed in the browser' }).waitFor();
  assert.match(await drip(agent, ['chat', 'ls', 'product-strategy', '--thread', String(top)]), /Typed in the browser/);
  await drawer.locator('textarea').fill('a draft');
  await drip(agent, ['chat', 'reply', 'product-strategy', String(top), 'Live from the CLI']);
  await drawer.locator('.chat-row', { hasText: 'Live from the CLI' }).waitFor();
  assert.equal(await drawer.locator('textarea').inputValue(), 'a draft');
  ok('a thread is live both ways, and a draft stays');

  // A new chat from its form.
  await p.goto(`${base}/chat/hq`);
  await p.locator('.chat-switch a, .rail-new').filter({ hasText: '+ New', visible: true }).first().click();
  await p.fill('#chat-slug', 'made-here'); await p.getByRole('button', { name: 'Create chat' }).click(); await title('#made-here');
  ok('the form makes a channel and opens it');

  // ---- permissions
  await p.goto(`${base}/chat/hq`);
  const card = p.locator('.chat-ask', { hasText: PUSH });
  // The stream that brings the news has to be open first.
  await p.waitForTimeout(500);
  const press = async (button, code) => {
    const asked = performance.now();
    const waits = start(agent, ['permit', '--tool', 'Bash', '--cmd', PUSH, '--channel', 'hq', '--timeout', '30']);
    await card.waitFor();
    const live = performance.now() - asked;
    await shot(p, `permission-${code}`);
    await p.waitForTimeout(300);
    const b = card.getByRole('button', { name: button, exact: true }), sent = p.waitForRequest(/\/decide$/);
    const pressed = performance.now();
    await Promise.all([sent, b.click()]);
    const r = await waits.done, took = r.at - pressed;
    assert.equal(r.code, code, r.err + r.out);
    await card.waitFor({ state: 'detached' });
    assert(took < PERMIT_MS, `drip permit ended ${Math.round(took)}ms after the press`);
    ok(`the card came ${Math.round(live)}ms after drip permit began; '${button}' ended it with ${code} after ${Math.round(took)}ms`);
  };
  await press('Allow once', 0); await press('Allow for session', 0); await press('Deny', 2);
  // A note goes along with the answer, and Enter in it decides nothing.
  const noted = start(agent, ['permit', '--tool', 'Bash', '--cmd', PUSH, '--channel', 'hq', '--timeout', '30', '--json']);
  await card.waitFor();
  const note = card.getByRole('textbox', { name: 'Note or answer' });
  await note.fill('use a branch'); await note.press('Enter');
  await drip(agent, ['chat', 'say', 'hq', 'Still here']);
  await p.locator('.chat-row', { hasText: 'Still here' }).waitFor();
  assert.equal(await note.inputValue(), 'use a branch\n', 'Enter is a new line, and no answer');
  await shot(p, 'permission-note');
  await card.getByRole('button', { name: 'Deny', exact: true }).click();
  const why = await noted.done;
  assert.equal(why.code, 2); assert.equal(JSON.parse(why.out).decision_note, 'use a branch');
  ok('a note stays while the chat moves on, Enter in it decides nothing, and Deny sends it');
  // Whoever asked may take it back, and then the card folds into a line.
  const given = start(agent, ['permit', '--tool', 'Bash', '--cmd', PUSH, '--channel', 'hq', '--timeout', '30']);
  await card.waitFor();
  const [held] = await json(root, ['permit', 'ls', '--channel', 'hq']);
  const back = await fetch(`${base}/api/v1/permissions/${held.id}/cancel`, { method: 'POST', headers: { Authorization: `Bearer ${agent}`, 'Content-Type': 'application/json' }, body: '{"note":"Answered in the terminal"}' });
  assert.equal(back.status, 200);
  await card.waitFor({ state: 'detached' });
  await p.locator('.chat-tool', { hasText: 'Bash cancelled by' }).waitFor();
  assert.equal((await given.done).code, 2);
  ok('a request that is taken back leaves the page at once');
  const hook = start(agent, ['permit', '--hook', '--channel', 'hq', '--timeout', '30'], JSON.stringify({ session_id: 's', hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: { command: PUSH }, cwd: '/repo' }));
  await card.waitFor(); await card.getByRole('button', { name: 'Allow once' }).click();
  const answer = await hook.done;
  assert.equal(answer.code, 0); assert.equal(JSON.parse(answer.out).hookSpecificOutput.permissionDecision, 'allow');
  ok('the PreToolUse hook gets its JSON answer');
  // No bot decides, neither its own request nor anybody's.
  const mine = start(agent, ['permit', '--tool', 'Bash', '--cmd', PUSH, '--timeout', '2']);
  await card.waitFor();
  const [{ id }] = await json(root, ['permit', 'ls', '--channel', 'hq']);
  const no = await start(agent, ['permit', 'decide', id, '--allow-once']).done;
  assert.notEqual(no.code, 0); assert.match(no.err + no.out, /only a person/);
  assert.equal((await mine.done).code, 5);
  ok('a bot cannot decide, and a request that nobody answers times out with 5');

  // ---- what a person does next, at both sizes
  for (const [name, viewport, more] of [['desktop', { width: 1440, height: 900 }], ['phone', { width: 390, height: 844 }, { hasTouch: true, isMobile: true }]]) {
    const a = await open(viewport, more), phone = name === 'phone', slug = phone ? 'pocket' : 'misc', KEY = slug.toUpperCase();
    const side = a.locator('[data-chat-drawer]'), pick = a.locator('.chat-captain'), write = a.locator('.chat-main [data-chat-compose] textarea');
    const addr = () => a.evaluate(() => location.pathname + location.search);
    const seen = async (box, what) => {
      const r = await box.boundingBox();
      assert(r && r.x >= 0 && r.y >= 0 && r.x + r.width <= viewport.width && r.y + r.height <= viewport.height, `${what} is cut off at ${name}: ${JSON.stringify(r)}`);
      return r;
    };
    /// Does what the server is to refuse with `code`, which a browser also writes to its console.
    const refused = async (code, act) => {
      const from = errors.length; await act();
      const news = errors.splice(from);
      assert(news.length > 0 && news.every(x => x.includes(String(code))), `expected only ${code}: ${news.join('; ')}`);
    };

    // The board comes with the channel, and its option names it while the name is typed.
    await a.goto(`${base}/chat/hq#new-chat`);
    if (!await a.locator('#new-chat').evaluate(x => x.open)) await a.locator('#new-chat>summary').click();
    const made = a.locator('#chat-stream option[value=new]');
    assert.equal(await made.textContent(), '+ Create new board');
    await a.fill('#chat-slug', 'eng'); assert.equal(await made.textContent(), 'Use the board ENG');
    // A refusal stands in the form.
    const fail = a.locator('#new-chat .chat-error');
    await refused(409, async () => { await a.getByRole('button', { name: 'Create chat' }).click(); await fail.waitFor(); });
    assert.match(await fail.textContent(), /#eng is taken/); assert.equal(await a.locator('[data-chat-say]').textContent(), '');
    await shot(a, `new-chat-refused-${name}`);
    await a.fill('#chat-slug', slug); assert.equal(await fail.count(), 0); assert.equal(await made.textContent(), `+ Create new board (${KEY})`);
    await a.selectOption('#chat-stream', 'new'); await shot(a, `new-board-${name}`);
    await a.getByRole('button', { name: 'Create chat' }).click();
    await a.locator('.chat-main h1', { hasText: `#${slug}` }).waitFor();
    assert.equal(await a.locator('.chat-board').getAttribute('href'), `/s/${KEY}/board`);
    assert((await json(root, ['streams'])).some(x => x.key === KEY), `no stream ${KEY}`);
    ok(`${name}: a channel and its board are made in one step, and a taken name is refused in the form`);

    // Only bots that can act here now are offered, and a new one is made in place.
    await json(root, ['spawn', `leaf-${slug}`, '--under', 'ENG-1', '--rights', 'read,write']);
    const gone = await json(root, ['spawn', `gone-${slug}`, '--rights', 'read,write']); await drip(root, ['revoke', gone.cap]);
    await a.reload(); await pick.locator('>summary').click();
    const names = await pick.locator('.chat-pick-list button').allTextContents();
    assert(names.includes('@agent') && !names.some(x => /leaf|gone/.test(x)), `the picker offers ${names}`);
    assert.equal(await pick.locator('>summary').evaluate(x => x.getClientRects().length), 1);
    await pick.getByText('+ Spawn captain').click(); await seen(pick.locator('.chat-pick'), 'the picker');
    const handle = pick.locator('#spawn-handle');
    assert.equal(await handle.inputValue(), `${slug}-hq`); await shot(a, `captain-${name}`);
    await handle.fill('agent');
    await refused(409, async () => { await pick.getByRole('button', { name: 'Spawn captain' }).click(); await pick.locator('.chat-error').waitFor(); });
    await handle.fill(`${slug}-hq`); await pick.getByRole('button', { name: 'Spawn captain' }).click();
    const pass = a.locator('[data-chat-pass]'), setup = pass.locator('pre');
    await pass.waitFor(); await pick.locator('>summary', { hasText: `Captain: @${slug}-hq` }).waitFor();
    const text = await setup.textContent(), token = text.match(/\ndrip_\S+/)[0].trim();
    assert.match(text, new RegExp(`^drip login --url ${base} --profile bot-${slug}-hq <<'EOF'\n[^\n]+\nEOF\ndrip captain --channel ${slug} --profile bot-${slug}-hq --on-message '`));
    await shot(a, `captain-token-${name}`);
    await a.context().grantPermissions(['clipboard-read', 'clipboard-write']);
    await pass.getByRole('button', { name: 'Copy' }).click(); await pass.getByRole('button', { name: 'Copied' }).waitFor();
    assert.equal((await a.evaluate(() => navigator.clipboard.readText())).replaceAll('\r', ''), text);
    // News does not take the token away, and the bot is who it says, where it says.
    await drip(token, ['chat', 'say', slug, '## The **plan**\n\nFirst line of it\nand a second', '--json']);
    await a.locator('.chat-row', { hasText: 'First line of it' }).waitFor(); assert(await pass.isVisible());
    assert.notEqual((await start(token, ['chat', 'say', 'hq', 'x']).done).code, 0, 'a captain of one stream writes to another channel');
    await pass.getByRole('button', { name: 'Dismiss' }).click(); assert.equal(await setup.textContent(), '');
    ok(`${name}: the picker offers only live bots in scope, and a captain is spawned, set and started with one copy`);

    // The longest names leave each other room.
    const long = `a-channel-with-the-longest-name-there-can-be-${name}`.slice(0, 48);
    await drip(root, ['chat', 'channel', 'new', long, '--title', 'A topic that is longer than any phone is wide, and then some']);
    await a.goto(`${base}/chat/${long}`); await pick.locator('>summary').click(); await pick.getByText('+ Spawn captain').click();
    await handle.fill(`the-captain-with-a-name-just-as-long-${name}`); await pick.getByRole('button', { name: 'Spawn captain' }).click(); await pass.waitFor();
    const head = await headBox(a); assert(head.height < 110, `the head is ${head.height}px high`);
    await shot(a, `long-names-${name}`); await a.goto(`${base}/chat/${slug}`);

    // Quote: out of a message of the channel into its thread, and then out of the thread.
    const mark = async (row, to) => {
      await row.locator('.md').evaluate((md, last) => {
        const r = document.createRange(), end = last ? md.lastElementChild : md;
        r.setStart(md.lastElementChild, 0); r.setEnd(end, end.childNodes.length);
        // As a triple click does, into the next element.
        if (!last) r.setEndAfter(md);
        getSelection().removeAllRanges(); getSelection().addRange(r);
      }, to);
      const b = a.locator('[data-chat-quote]'); await b.waitFor(); await seen(b, 'Quote'); return b;
    };
    const box = side.locator('[data-chat-compose] textarea');
    const first = a.locator('.chat-main .chat-row', { hasText: 'First line of it' });
    let b = await mark(first, false); await shot(a, `quote-${name}`);
    await (phone ? b.tap() : b.click()); await box.waitFor();
    await a.waitForFunction(() => document.activeElement?.closest('[data-chat-drawer]'));
    assert.equal(await box.inputValue(), '> First line of it\n> and a second\n\n'); assert(await b.isHidden());
    await box.press('End'); await box.pressSequentially('Agreed');
    b = await mark(side.locator('.chat-row').first(), true); await (phone ? b.tap() : b.click());
    const both = '> First line of it\n> and a second\n\nAgreed\n\n> First line of it\n> and a second\n\n';
    assert.equal(await box.inputValue(), both);
    // The drafts of both boxes outlive the page.
    await a.reload(); await box.waitFor(); assert.equal(await box.inputValue(), both);
    assert.match(await a.title(), /: The plan \| drip$/);
    ok(`${name}: Quote puts what is selected into the thread, and the draft outlives a reload`);

    // Escape closes the menu first and then the thread; a click elsewhere closes only the menu.
    const menu = side.locator('.chat-save'), at = await addr();
    await menu.locator('summary').click(); await seen(menu.locator('.form'), 'Save as Doc'); await a.keyboard.press('Escape');
    assert(!await menu.evaluate(x => x.open)); assert.equal(await addr(), at); assert(await side.isVisible());
    await menu.locator('summary').click(); await side.locator('.chat-feed').click({ position: { x: 5, y: 5 } });
    assert(!await menu.evaluate(x => x.open)); assert(await side.isVisible());
    // A slug that is taken is refused inside the form.
    await menu.locator('summary').click(); await a.fill('#save-title', `Plan of ${slug}`); await a.fill('#save-slug', `plan-${slug}`);
    await drip(root, ['docs', 'write', `plan-${slug}`, '--title', 'Taken', 'x']);
    await refused(409, async () => { await menu.getByRole('button', { name: 'Save doc' }).click(); await menu.locator('.chat-error').waitFor(); });
    await shot(a, `save-refused-${name}`);
    await a.fill('#save-slug', `plan-of-${slug}`); await menu.getByRole('button', { name: 'Save doc' }).click();
    await a.waitForURL(`**/docs/plan-of-${slug}`); await a.goto(base + at);
    const saved = side.getByRole('link', { name: `Saved as Plan of ${slug}` });
    assert.equal(await saved.getAttribute('href'), `/docs/plan-of-${slug}`); await shot(a, `saved-${name}`);
    await box.focus(); await a.keyboard.press('Escape'); await side.waitFor({ state: 'hidden' }); assert.equal(await addr(), `/chat/${slug}`);
    await pick.locator('>summary').click(); await a.keyboard.press('Escape'); assert(!await pick.evaluate(x => x.open));
    ok(`${name}: Escape closes menus and then the thread, refusals stay in their form, and the thread leads to its doc`);

    // A decision above and messages below what is in sight.
    await write.fill('half a thought');
    const ask = await json(root, ['chat', 'say', slug, 'Work for the agent']);
    const waits = start(agent, ['permit', '--tool', 'Bash', '--cmd', PUSH, '--channel', slug, '--thread', String(ask.id), '--timeout', '40']);
    const ask1 = a.locator('.chat-ask', { hasText: PUSH }); await ask1.waitFor();
    for (let i = 1; i <= 16; i++) await drip(root, ['chat', 'say', slug, `Line ${i} of a talk that goes on below the card`]);
    await a.locator('.chat-row', { hasText: 'Line 16 of' }).waitFor();
    const due = a.locator('[data-chat-due]'), newer = a.locator('[data-chat-newer=main]');
    await due.waitFor(); assert.match(await due.textContent(), /^1 decision waiting/); assert(await newer.isHidden());
    await shot(a, `due-${name}`); await due.click();
    await a.waitForFunction(() => { const c = document.querySelector('.chat-ask[data-key]').getBoundingClientRect(), f = document.querySelector('.chat-feed').getBoundingClientRect(); return c.top >= f.top && c.top < f.bottom; });
    await due.waitFor({ state: 'hidden' });
    await drip(root, ['chat', 'say', slug, 'News from below']); await newer.waitFor(); await shot(a, `newer-${name}`);
    await newer.click(); await newer.waitFor({ state: 'hidden' });
    assert(await a.locator('.chat-main .chat-feed').evaluate(f => f.scrollHeight - f.scrollTop - f.clientHeight < 2));
    await due.click(); await due.waitFor({ state: 'hidden' });
    if (phone) {
      const small = await a.evaluate(() => [...document.querySelectorAll('.chat-main :is(.chat-ask button,.chat-compose button)')].map(x => x.getBoundingClientRect().height).filter(h => h < 44));
      assert.deepEqual(small, [], 'buttons that are too small for a thumb');
    } else {
      const gap = await a.evaluate(() => { const r = [...document.querySelectorAll('.chat-main .chat-row')].at(-1), md = r.querySelector('.md').getBoundingClientRect(); return r.getBoundingClientRect().bottom - md.bottom; });
      assert(gap < 12, `an empty line of ${gap}px is under each message`);
      const row = a.locator('.chat-main .chat-row', { hasText: 'Line 1 of' }), reply = row.locator('.chat-replies');
      await row.hover(); assert.equal(await reply.evaluate(x => getComputedStyle(x).opacity), '1');
    }
    await ask1.getByRole('button', { name: 'Allow once' }).click(); assert.equal((await waits.done).code, 0);
    await a.reload(); assert.equal(await write.inputValue(), 'half a thought');
    // The changes of a thread have one line for each file.
    await a.goto(`${base}${thread}&tab=changes`);
    assert.deepEqual(await side.locator('.diff-file').allTextContents(), ['src/plan.txt']); await shot(a, `diff-${name}`);
    if (phone) { const x = await side.locator('.chat-close').boundingBox(); assert(x.width >= 44 && x.height >= 44); }
    assert(await a.evaluate(() => document.documentElement.scrollWidth - innerWidth) <= 0);
    await a.context().close();
    ok(`${name}: a decision above and messages below the view are a tap away, and a draft of the channel stays`);
  }

  // ---- who is at work
  // Nobody holds a lease up to here, so every channel is quiet.
  const plan = (await json(root, ['new', 'A milestone', '--stream', 'ENG'])).node, leaf = (await json(root, ['new', 'Build the strip that says who is at work, with a title that goes on', '--stream', 'ENG', '--parent', plan])).node;
  const hand = (await json(root, ['spawn', 'claude-worker-with-a-long-name', '--under', leaf, '--rights', 'read,write,claim'])).token;
  for (const [name, viewport, more] of [['desktop', { width: 1440, height: 900 }], ['phone', { width: 390, height: 844 }, { hasTouch: true, isMobile: true }]]) {
    const a = await open(viewport, more), crew = a.locator('.chat-crew'), list = crew.locator('.chat-pick'), captain = a.locator('.chat-main .chat-captain:not(.chat-crew)');
    // The project stands in the rail where there is room, and its channel in the strip where there is not.
    const dot = a.locator('.rail-open,.chat-switch a').filter({ hasText: /eng/i, visible: true }).locator('.chat-live');
    const sum = crew.locator('>summary');
    await a.goto(`${base}/chat/eng`); await a.locator('.chat-row').first().waitFor();
    assert.equal(await crew.count(), 0); assert.equal(await a.locator('.chat-live').count(), 0);
    await shot(a, `crew-none-${name}`);
    // The stream that brings the news has to be open first.
    await a.waitForTimeout(500);
    const lease = await json(hand, ['claim', leaf, '--ttl', '600']);
    await sum.waitFor(); assert.equal(await sum.textContent(), '1 working'); await dot.waitFor();
    await sum.click(); await list.waitFor();
    const box = await list.boundingBox();
    assert(box.x >= 0 && box.x + box.width <= viewport.width && box.y + box.height <= viewport.height, `the workers are cut off at ${name}: ${JSON.stringify(box)}`);
    assert.match(await list.textContent(), new RegExp(`claude-worker-with-a-long-name.*${leaf} Build the strip`));
    assert.equal(await list.locator('.chat-crew-issue').getAttribute('href'), `/n/${leaf}`);
    assert.equal(await list.getByRole('link', { name: `DAG of ${leaf}` }).getAttribute('href'), `/s/ENG/dag/${plan}`);
    // A request turns up in the open list, and goes again.
    const holds = start(hand, ['permit', '--tool', 'Bash', '--cmd', PUSH, '--channel', 'eng', '--issue', leaf, '--timeout', '30']);
    await sum.filter({ hasText: '1 working · 1 waiting' }).waitFor();
    const [asked] = await json(root, ['permit', 'ls', '--channel', 'eng']);
    assert(await list.isVisible(), 'news closed the list'); await list.locator('.chat-held', { hasText: 'waiting' }).waitFor();
    await shot(a, `crew-${name}`);
    const head = await headBox(a); assert(head.height < 110, `the head is ${head.height}px high`);
    assert(await a.evaluate(() => document.documentElement.scrollWidth - innerWidth) <= 0);
    await drip(root, ['permit', 'decide', asked.id, '--allow-once']); assert.equal((await holds.done).code, 0);
    await a.waitForFunction(() => document.querySelector('.chat-crew>summary').textContent === '1 working');
    // Escape, a click elsewhere and the Captain's own menu each close it.
    const shutNow = async what => assert(!await crew.evaluate(x => x.open), `${what} leaves the workers open`);
    await a.keyboard.press('Escape'); await shutNow('Escape');
    await sum.click(); await a.locator('.chat-main .chat-feed').click({ position: { x: 5, y: 5 } }); await shutNow('a click elsewhere');
    await sum.click(); await captain.locator('>summary').click(); await shutNow('the Captain'); assert(await captain.evaluate(x => x.open)); await a.keyboard.press('Escape');
    // The whole workspace is at work there too, and the links lead on.
    await a.goto(`${base}/chat/hq`); await sum.click(); assert.match(await list.textContent(), new RegExp(leaf));
    await list.getByRole('link', { name: `DAG of ${leaf}` }).click(); await a.waitForURL(`**/s/ENG/dag/${plan}`);
    await a.goto(`${base}/chat/eng`); await sum.waitFor(); await a.waitForTimeout(500);
    await drip(hand, ['release', leaf, '--fence', String(lease.claim.fence)]);
    await crew.waitFor({ state: 'detached' }); await dot.waitFor({ state: 'detached' });
    await a.context().close();
    ok(`${name}: the head of a channel says live who is at work and who waits, and is quiet when nobody is`);
  }

  // ---- what bots say is folded, and what a person says is not
  const captain = (await json(root, ['spawn', 'fold-hq', '--stream', 'ENG', '--rights', 'read,write'])).token;
  const smith = (await json(root, ['spawn', `claude-${leaf}`, '--under', leaf, '--rights', 'read,write,claim'])).token;
  await drip(root, ['chat', 'channel', 'new', 'folds', '--stream', 'ENG']);
  const turned = await fetch(`${base}/api/v1/chat/channels/folds`, { method: 'PATCH', headers: { Authorization: `Bearer ${root}`, 'Content-Type': 'application/json' }, body: '{"default_agent":"fold-hq"}' });
  assert.equal(turned.status, 200);
  const essay = who => `## ${who} reports\n\n${[1, 2, 3, 4, 5, 6].map(i => `Paragraph ${i} of ${who}, which goes on for long enough to be wider than a phone is.`).join('\n\n')}\n\n- an item\n\n\`\`\`\nsome code\n\`\`\`\n\nThe end of ${who}.`;
  await drip(root, ['chat', 'say', 'folds', '-'], essay('Person'));
  await drip(captain, ['chat', 'say', 'folds', 'Short and whole']);
  const told = await json(captain, ['chat', 'say', 'folds', '-', '--issue', leaf], essay('Captain'));
  const began = await json(smith, ['chat', 'say', 'folds', `Started claude worker on ${leaf}`, '--issue', leaf]);
  await drip(smith, ['chat', 'reply', 'folds', String(began.id), '-'], essay('Worker'));
  for (const [name, viewport, more] of [['desktop', { width: 1440, height: 900 }], ['phone', { width: 390, height: 844 }, { hasTouch: true, isMobile: true }]]) {
    const a = await open(viewport, more), phone = name === 'phone', press = x => phone ? x.tap() : x.click();
    const main = a.locator('.chat-main .chat-feed'), side = a.locator('[data-chat-drawer]');
    const narrow = async what => {
      const over = await a.evaluate(() => [document.documentElement, ...document.querySelectorAll('.chat-feed,.chat-row')].map(x => x.scrollWidth - x.clientWidth).filter(n => n > 0));
      assert.deepEqual(over, [], `${what} is too wide at ${name}`);
    };
    await a.goto(`${base}/chat/folds`);
    const long = main.locator('.chat-folds'), text = long.locator('.md'), button = long.locator('.chat-more');
    await button.waitFor(); await narrow('the folded feed'); await shot(a, `folds-${name}`);
    assert.equal(await long.count(), 1); assert.equal(await main.locator('.chat-more').count(), 1);
    const high = async x => (await x.boundingBox()).height, folded = await high(text);
    assert(folded > 40 && folded < 100, `a folded message is ${folded}px high at ${name}`);
    const whole = await main.locator('.chat-row', { hasText: 'The end of Person.' }).locator('.md').evaluate(x => x.scrollHeight - x.clientHeight);
    assert(whole <= 0, 'what a person wrote is cut');
    assert.equal(await button.textContent(), 'Show more');
    await press(button); assert.equal(await button.textContent(), 'Show less'); assert.equal(await button.getAttribute('aria-expanded'), 'true');
    const all = await high(text); assert(all > 3 * folded && await text.evaluate(x => x.scrollHeight - x.clientHeight) <= 1, `unfolded it is ${all}px high`);
    await narrow('the unfolded feed'); await shot(a, `unfolded-${name}`);
    // It stays open as its row is drawn anew, here with a reply more.
    await a.waitForTimeout(500);
    await drip(root, ['chat', 'reply', 'folds', String(told.id), `Thanks from ${name}`]);
    await long.locator('.chat-replies', { hasText: phone ? '2 replies' : '1 reply' }).waitFor();
    assert.equal(await button.textContent(), 'Show less'); assert.equal(await high(text), all);
    await press(button); assert.equal(await button.textContent(), 'Show more'); assert.equal(await high(text), folded);
    const top = await long.evaluate(x => x.getBoundingClientRect().top - x.parentNode.getBoundingClientRect().top);
    assert(top >= -1, `the folded message is ${-top}px above what is in sight`);

    // A worker takes one line, which opens its thread; the issue in it leads to the issue.
    const strip = main.locator('.chat-strip'); assert.equal(await strip.count(), 1);
    const line = await high(strip); assert(phone ? line >= 44 && line <= 48 : line <= 32, `the row of a worker is ${line}px high`);
    const tops = await strip.evaluate(x => [...x.children].map(k => { const r = k.getBoundingClientRect(); return (r.top + r.bottom) / 2; }));
    assert(Math.max(...tops) - Math.min(...tops) < 4, `the row of a worker has more than one line: ${tops}`);
    assert.equal(await strip.locator('.chat-open').textContent(), 'Started claude worker'); assert.equal(await strip.locator('.chat-open').getAttribute('title'), `Started claude worker on ${leaf}`);
    assert.match(await strip.locator('.chat-time').textContent(), /^(now|\d+m)$/); assert.equal(await strip.locator('.chat-count').textContent(), '1');
    // Anywhere on the row, here at its right end.
    const wide = (await strip.boundingBox()).width, spot = { x: wide - 4, y: line / 2 };
    await (phone ? strip.tap({ position: spot }) : strip.click({ position: spot }));
    await side.getByText('The end of Worker.').waitFor();
    assert.equal(await a.evaluate(() => location.search), `?thread=${began.id}`);
    assert.equal(await side.locator('.chat-row').count(), 2); assert.equal(await side.locator('.chat-strip,.chat-folds,.chat-more').count(), 0);
    await side.getByRole('link', { name: 'Changes' }).waitFor(); await narrow('the thread of a worker'); await shot(a, `worker-thread-${name}`);
    await press(side.locator('.chat-close')); await side.waitFor({ state: 'hidden' });
    await press(strip.locator('.chat-issue')); await a.waitForURL(`**/n/${leaf}`); await a.goBack(); await strip.waitFor();

    // While a permission waits in its thread the row is a whole message, with the card below it.
    await a.waitForTimeout(500);
    const waits = start(smith, ['permit', '--tool', 'Bash', '--cmd', PUSH, '--channel', 'folds', '--thread', String(began.id), '--timeout', '30']);
    const ask = main.locator('.chat-ask', { hasText: PUSH }); await ask.waitFor();
    assert.equal(await strip.count(), 0); await narrow('the feed with a decision'); await shot(a, `worker-asks-${name}`);
    await press(ask.getByRole('button', { name: 'Allow once' })); assert.equal((await waits.done).code, 0); await strip.waitFor();
    await a.context().close();
    ok(`${name}: a Captain's long message unfolds and folds in place, a worker is one line that opens its thread, and people and decisions stay whole`);
  }

  // ---- the palette
  await p.goto(`${base}/n/ENG-1`);
  await p.keyboard.press('Control+k');
  const rows = p.locator('#palette-results .palette-item');
  await rows.first().waitFor();
  const recent = await rows.evaluateAll(all => all.map(x => x.textContent));
  assert.match(recent[0], /#hq.*Recent chat/); assert(recent.some(t => /Recent thread/.test(t)) && recent.some(t => /Recent issue/.test(t)), recent.join('\n'));
  await shot(p, 'palette-recents');
  await p.fill('#palette-input', 'zanzibar');
  await rows.filter({ hasText: 'Zanzibar import fails' }).first().waitFor();
  // The issue made of the thread quotes the same words.
  const talk = rows.filter({ hasText: '#product-strategy' }).filter({ hasText: 'agent: Zanzibar should come first' }).first();
  await talk.waitFor(); await shot(p, 'palette-search');
  await talk.click(); await drawer.getByText('Zanzibar should come first').waitFor();
  assert.equal(await here(), thread);
  ok('the palette opens on recent pages, and finds issues and chats');

  const after = await json(root, ['log', '--verify']);
  assert(after.ok !== false && before.ok !== false);
  const len = x => x.len ?? x.events ?? x.seq;
  // Promotion wrote the issue, and at each size there came a stream and four bots, one of them revoked.
  // For who is at work there came two issues and a bot, and at each size a lease taken and given back.
  // For what is folded there came two bots.
  // Everything else said and decided wrote nothing.
  assert(Number.isInteger(len(after)) && len(after) - len(before) <= 2 + 2 * (1 + 4 * 2 + 1) + 4 + 2 * 3 + 4, `${JSON.stringify(before)} ${JSON.stringify(after)}`);
  ok(`the log verifies: ${JSON.stringify(after)}`);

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
