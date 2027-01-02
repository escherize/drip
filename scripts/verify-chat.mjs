#!/usr/bin/env node
//
// Talks in the chats from the CLI and from a real browser at once, against a compiled drip binary
// with a database of its own in a temporary directory: channels, threads, diffs, promotion, the
// permission that holds `drip permit` until a person presses a button, the palette, and Back. Also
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
  // Promotion wrote the issue; everything else said and decided wrote nothing.
  assert(Number.isInteger(len(after)) && len(after) - len(before) <= 2, `${JSON.stringify(before)} ${JSON.stringify(after)}`);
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
