#!/usr/bin/env node
//
// Talks in the chats from the CLI and from a real browser at once, against a compiled drip binary
// with a database of its own in a temporary directory: channels, threads, diffs, promotion, the
// permission that holds `drip permit` until a person presses a button, the palette, and Back.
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
  p.stdin.end(input);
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

try {
  let root;
  for (let i = 0; i < 200 && !root; i++) { await sleep(50); root = said.match(/keep it safe\): (\S+)/)?.[1]; }
  assert(root, `the server did not start: ${said}`);

  // ---- from the CLI
  await drip(root, ['stream', 'ENG', 'Engineering']);
  await drip(root, ['new', 'Zanzibar import fails', '--stream', 'ENG']);
  const agent = (await json(root, ['spawn', 'agent', '--rights', 'read,write'])).token;
  await drip(root, ['chat', 'channel', 'new', 'product-strategy']);
  const top = (await json(root, ['chat', 'say', 'product-strategy', 'First brainstorm'])).id;
  await drip(agent, ['chat', 'reply', 'product-strategy', String(top), 'Zanzibar should come first']);
  await drip(agent, ['chat', 'diff', String(top), '--file', '-', '--summary', 'The plan'], DIFF);
  await drip(root, ['chat', 'say', 'eng', 'Engines only']);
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
      assert.equal(r.status(), 200); assert.equal(r.request().redirectedFrom(), null, `${path} redirects`);
      await p.locator('.chat').getByText(text).filter({ visible: true }).first().waitFor();
      const over = await p.evaluate(() => document.documentElement.scrollWidth - innerWidth);
      assert(over <= 0, `${path} is ${over}px too wide at ${viewport.width}`);
      await shot(p, `${at}-${name}`);
    }
    await p.context().close();
    ok(`every chat page opens at ${viewport.width}x${viewport.height}, no wider than the window`);
  }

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
