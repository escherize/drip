#!/usr/bin/env node
//
// Walks the docs, a Captain and the floor of a thread in a real browser, on a desktop and on a phone,
// against a compiled drip binary with a database of its own in a temporary directory: the picker and
// whom a message then calls, a thread saved for a stream and for the workspace, the library, reading,
// editing and deleting a doc, the palette, keys in backticks, the control room, and the public files.
// First it goes through the recipe docs/recipes/channel-captains-and-docs.md with the CLI.
//
//   PLAYWRIGHT=/path/to/playwright/index.mjs scripts/verify-docs.mjs --bin ./drip
//
//   --port N      the port of the scratch server (default 14840)
//   --chrome PATH the browser to start (default: the one Playwright installed)
//   --shots DIR   also save screenshots
//
// Any console error, which includes what the content security policy refused, fails the run.

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const args = process.argv.slice(2);
const option = (name, or) => { const at = args.indexOf(name); return at < 0 ? or : args[at + 1]; };
const port = option('--port', '14840'), chrome = option('--chrome'), shots = option('--shots');
if (!option('--bin')) { console.error('verify-docs: --bin is needed'); process.exit(2); }
if (shots) mkdirSync(shots, { recursive: true });
const { chromium } = await import(process.env.PLAYWRIGHT ?? 'playwright');

const work = mkdtempSync(join(tmpdir(), 'verify-docs.')), base = `http://127.0.0.1:${port}`;
const server = spawn(resolve(option('--bin')), ['up', '--db', join(work, 'drip.db'), '--port', port], { cwd: work, env: { HOME: work, USER: 'founder', PATH: process.env.PATH, DRIP_NO_REPO_CONFIG: '1' }, stdio: ['ignore', 'pipe', 'pipe'] });
const running = [server];
process.on('exit', () => running.forEach(x => x.kill()));
for (const s of ['SIGINT', 'SIGTERM']) process.on(s, () => process.exit(130));
let said = '', browser, status = 0;
for (const out of [server.stdout, server.stderr]) out.on('data', d => { said += d; });
const sleep = ms => new Promise(r => setTimeout(r, ms));
const ok = what => console.log(`ok  ${what}`);

const SECTION = 'Words that take up room on the page.\n\n'.repeat(30);
const PLAN = `# How we ship\n\nSee \`DRIP-1\` and run \`drip show DRIP-1\`.\n\n## Before\n\n${SECTION}## The release\n\n${SECTION}### After\n\n${SECTION}`;

try {
  let root;
  for (let i = 0; i < 200 && !root; i++) { await sleep(50); root = said.match(/keep it safe\): (\S+)/)?.[1]; }
  assert(root, `the server did not start: ${said}`);
  const as = token => async (path, body, method = 'POST') => {
    const r = await fetch(`${base}/api/v1${path}`, { method, headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' }, body: body && JSON.stringify(body) });
    assert(r.ok, `${method} ${path}: ${r.status} ${await r.clone().text()}`);
    return r.json();
  };
  const api = as(root), read = path => api(path, undefined, 'GET');
  await api('/streams', { key: 'DRIP', title: 'Drip' });
  await api('/streams/DRIP/nodes', { title: 'The first issue' });
  const review = (await api('/streams/DRIP/nodes', { title: 'Waits for a review', labels: { status: 'in-review', 'needs-human': 'true' } })).node;
  await api(`/nodes/${review}/blocks`, { schema: 'proof@1', body: 'It works.' });
  const hq = await api('/bots', { display: 'drip-hq', scope: '*', rights: ['read', 'write'], max_bot_depth: 0, ttl: 86000 });

  // ---- the public files, without an account
  for (const path of ['skill.md', 'llms-full.txt', 'SETUP.md', 'MCP.md', 'recipes.md', 'recipes/channel-captains-and-docs.md']) {
    const [below, top] = await Promise.all([`/docs/${path}`, `/${path}`].map(p => fetch(base + p, { redirect: 'manual' })));
    assert.equal(below.status, 200, path); assert.equal(await below.text(), await top.text());
  }
  ok('the public files below /docs still answer 200, as they do at the root');

  // ---- the recipe, from the CLI
  const start = (token, argv, input = '') => {
    const x = spawn(resolve(option('--bin')), argv, { cwd: work, env: { HOME: work, PATH: process.env.PATH, DRIP_NO_REPO_CONFIG: '1', DRIP_URL: base, DRIP_TOKEN: token }, stdio: ['pipe', 'pipe', 'pipe'] });
    let out = '';
    for (const from of [x.stdout, x.stderr]) from.on('data', d => { out += d; });
    // A command that reads no input may be gone before this is written.
    x.stdin.on('error', () => {}); x.stdin.end(input); running.push(x);
    return { stop: () => x.kill(), said: () => out, done: new Promise(r => x.once('close', code => r({ code, out }))) };
  };
  const drip = async (argv, input) => { const r = await start(root, argv, input).done; assert.equal(r.code, 0, `drip ${argv.join(' ')}: ${r.out}`); return r.out; };
  const until = async (what, yes) => { for (let i = 0; i < 160; i++) { if (yes()) return; await sleep(50); } assert.fail(what); };
  const heard = join(work, 'heard'), file = () => (existsSync(heard) ? readFileSync(heard, 'utf8') : '');
  await drip(['chat', 'channel', 'set', 'drip', '--captain', 'drip-hq', '--title', 'Drip engineering']);
  const watch = start(hq.token, ['chat', 'watch', 'drip', '--for-me', '--json']);
  const run = start(hq.token, ['captain', '--channel', 'drip', '--on-message', `printf '%s\\n' "$DRIP_CHAT_CHANNEL $DRIP_CHAT_THREAD $DRIP_CHAT_ID $DRIP_CHAT_TEXT" >> '${heard}'`]);
  await sleep(700);
  const asked = JSON.parse(await drip(['chat', 'say', 'drip', 'Who ships; $(this)?', '--json'])).id;
  await until(`the captain heard nothing: ${run.said()}`, () => file().includes('\n')); await until(`the watch showed nothing: ${watch.said()}`, () => watch.said().includes('Who ships'));
  assert.equal(file(), `drip ${asked} ${asked} Who ships; $(this)?\n`);
  await drip(['chat', 'thread', 'owner', String(asked), 'drip-hq']); assert.equal((await read(`/chat/drip/messages?thread=${asked}`))[0].thread_owner, 'drip-hq');
  await drip(['chat', 'thread', 'owner', String(asked), 'none']); assert.equal((await read(`/chat/drip/messages?thread=${asked}`))[0].thread_owner, null);
  await drip(['chat', 'channel', 'set', 'drip', '--captain', 'none']);
  await drip(['chat', 'say', 'drip', 'Nobody in particular']); await sleep(300);
  assert(!file().includes('Nobody') && !watch.said().includes('Nobody'));
  watch.stop(); run.stop();
  await drip(['chat', 'save-doc', String(asked), '--slug', 'rollout', '--title', 'Rollout plan', '--stream', 'DRIP']);
  assert.match(await drip(['docs', 'ls', '--stream', 'DRIP', '--q', 'ships']), /^rollout  Rollout plan\n$/);
  await drip(['docs', 'write', 'rollout', '--title', 'Rollout plan', '--stream', 'DRIP', '-'], '# Steps\n');
  const rolled = JSON.parse(await drip(['docs', 'show', 'rollout', '--json']));
  assert.deepEqual([rolled.body, rolled.revision, rolled.source_thread_id], ['# Steps\n', 2, asked]);
  await drip(['docs', 'write', 'checklist', '--title', 'Checklist', 'Verify the build before release.']); assert.equal((await read('/docs/checklist')).stream_key, null);
  for (const slug of ['checklist', 'rollout']) await drip(['docs', 'rm', slug]);
  assert.deepEqual(await read('/docs'), []);
  ok('the CLI sets a Captain, whose hook and watch hear a message once, moves the floor, and keeps docs');

  browser = await chromium.launch(chrome ? { executablePath: chrome } : { channel: 'chromium' });
  const errors = [];
  const walk = async (name, viewport, more = {}) => {
    const phone = name === 'phone', c = await browser.newContext({ viewport, reducedMotion: 'reduce', ...more });
    c.setDefaultTimeout(8000);
    c.on('page', q => {
      q.on('pageerror', e => errors.push(`${q.url()}: ${e.message}`));
      q.on('console', m => { if (m.type() === 'error') errors.push(`${q.url()}: ${m.text()}`); });
      q.on('response', r => { if (r.status() >= 400) errors.push(`${r.status()} ${r.url()}`); });
    });
    const p = await c.newPage();
    await p.goto(`${base}/signin`); await p.fill('#signin-token', root); await p.click('button[type=submit]');
    await p.waitForURL(u => !u.pathname.startsWith('/signin'));
    const shot = (q, what) => shots && q.screenshot({ path: join(shots, `${what}-${name}.png`) });
    const fits = async q => assert((await q.evaluate(() => document.documentElement.scrollWidth - innerWidth)) <= 0, `${q.url()} is too wide`);
    // What the page sends, with the cookie and the token of its form.
    const sends = async (method, path, act) => {
      const [r] = await Promise.all([p.waitForResponse(x => x.request().method() === method && new URL(x.url()).pathname === `/api/v1${path}`), act()]);
      assert(r.ok(), `${method} ${path}: ${r.status()}`);
      const h = await r.request().allHeaders();
      assert(h.cookie && h['x-csrf-token'] && !h.authorization, `${method} ${path} goes without its cookie or token`);
      return r;
    };
    const say = (body, thread_id) => api('/chat/drip/messages', { body, thread_id });

    // ---- a Captain, seen by another page that is open
    const top = await say(PLAN);
    const q = await c.newPage();
    await q.goto(`${base}/chat/drip?thread=${top.id}`); await p.goto(`${base}/chat/drip`);
    // A tab behind another draws one frame a second, and each click waits for two.
    await p.bringToFront();
    const captain = x => x.locator('.chat-captain > summary');
    await captain(p).getByText('No captain').waitFor();
    assert.deepEqual((await say('Anybody?')).route_to, []);
    await captain(p).click(); await shot(p, 'captain-picker');
    await sends('PATCH', '/chat/channels/drip', () => p.locator('[data-chat-captain] button', { hasText: '@drip-hq' }).click());
    for (const x of [p, q]) await captain(x).getByText('Captain: @drip-hq').waitFor({ state: 'attached' });
    assert.deepEqual((await say('Anybody now?')).route_to, ['drip-hq']);
    ok(`${name}: the picker makes @drip-hq the Captain, both open pages say so, and a message calls it`);

    // ---- the floor
    await p.goto(`${base}/chat/drip?thread=${top.id}`);
    assert.equal(await p.locator('.chat-floor').count(), 0);
    await api(`/chat/threads/${top.id}`, { thread_owner: 'drip-hq' }, 'PATCH');
    await p.locator('.chat-floor').getByText('Floor: @drip-hq').waitFor(); await shot(p, 'floor');
    await sends('PATCH', `/chat/threads/${top.id}`, () => p.getByRole('button', { name: 'Hand back' }).click());
    await p.locator('.chat-floor').waitFor({ state: 'detached' });
    const [first] = await read(`/chat/drip/messages?thread=${top.id}`);
    assert.equal(first.thread_owner, null);
    ok(`${name}: a thread shows who has the floor as it is given, and hands it back`);

    // ---- saved as docs
    const keep = async (stream, slug) => {
      await p.goto(`${base}/chat/drip?thread=${top.id}`);
      await p.getByText('→ Save as Doc').click();
      assert.equal(await p.inputValue('#save-stream'), 'DRIP'); assert.equal(await p.inputValue('#save-title'), 'How we ship');
      await p.selectOption('#save-stream', stream); await p.fill('#save-slug', slug); await shot(p, 'save-as-doc');
      await sends('POST', `/chat/messages/${top.id}/save-doc`, () => p.getByRole('button', { name: 'Save doc' }).click());
      await p.waitForURL(`**/docs/${slug}`);
      return read(`/docs/${slug}`);
    };
    const ours = `ours-${name}`, all = `all-${name}`;
    assert.equal((await keep('DRIP', ours)).stream_key, 'DRIP'); assert.equal((await keep('workspace', all)).stream_key, null);
    ok(`${name}: a thread of #drip becomes a doc of DRIP, and one of the workspace`);

    // ---- the library
    const row = slug => p.locator(`.doc-row[href="/docs/${slug}"]`);
    await p.goto(`${base}/docs`); await fits(p); await row(ours).waitFor(); await row(all).waitFor(); await shot(p, 'library');
    await p.locator('.doc-filters a', { hasText: 'DRIP' }).click(); await p.waitForURL('**/docs?stream=DRIP'); await row(ours).waitFor(); assert.equal(await row(all).count(), 0);
    await p.locator('.doc-filters a', { hasText: 'Workspace' }).click(); await p.waitForURL('**/docs?stream=workspace'); await row(all).waitFor(); assert.equal(await row(ours).count(), 0);
    if (!phone) assert(await p.locator('.rail a[href="/chat/drip"]').isVisible(), 'the rail has no chats');
    // A new one from the form, for the workspace.
    await p.goto(`${base}/docs`); await p.getByText('+ New doc').click();
    await p.fill('#doc-title', `Made on a ${name}`); assert.equal(await p.inputValue('#doc-slug'), `made-on-a-${name}`);
    await p.fill('#doc-body', 'By hand.'); await sends('POST', '/docs', () => p.getByRole('button', { name: 'Create doc' }).click());
    await p.waitForURL(`**/docs/made-on-a-${name}`); assert.equal((await read(`/docs/made-on-a-${name}`)).stream_key, null);
    ok(`${name}: the library lists and filters, and its form makes a doc`);

    // ---- a doc
    await p.goto(`${base}/docs`); await row(ours).click(); await p.waitForURL(`**/docs/${ours}`); await fits(p); await shot(p, 'doc');
    assert.equal(await p.locator('.doc-source').getAttribute('href'), `/chat/drip?thread=${top.id}`);
    assert.equal(await p.locator('.doc-text a[href="/n/DRIP-1"] > code').first().textContent(), 'DRIP-1');
    const plain = p.locator('.doc-text code', { hasText: 'drip show DRIP-1' });
    assert.equal(await plain.count(), 1); assert.equal(await plain.locator('xpath=ancestor::a').count(), 0); assert.equal(await plain.locator('a').count(), 0);
    const toc = p.locator('.doc-toc');
    if (phone) { assert(!(await toc.isVisible()), 'the contents take room on a phone'); } else {
      const link = toc.locator('a', { hasText: 'The release' });
      const before = (await toc.boundingBox()).y;
      await link.click(); await p.waitForFunction(() => scrollY > 300);
      await toc.locator('a[aria-current]', { hasText: 'The release' }).waitFor();
      const box = await toc.boundingBox();
      assert(box.y >= 0 && box.y <= before && box.y < 200, `the contents left the window: ${box.y}`);
      await shot(p, 'doc-scrolled');
    }
    await p.locator('.doc-source').click(); await p.waitForURL(`**/chat/drip?thread=${top.id}`); await p.locator('[data-chat-drawer]').getByText('See').first().waitFor();
    ok(`${name}: a doc links to its thread and to issues in backticks${phone ? '' : ', and its contents stay in sight and follow'}`);

    // ---- edit and delete
    await p.goto(`${base}/docs/${ours}`);
    await p.getByRole('button', { name: 'Edit', exact: true }).click(); await p.locator('.doc-edit textarea').waitFor(); await fits(p); await shot(p, 'doc-edit');
    const text = await p.inputValue('#doc-edit-body');
    await p.fill('#doc-edit-body', `${text}\n\n## Added here\n\nA word like quokka${name}.`);
    await sends('PUT', `/docs/${ours}`, () => p.getByRole('button', { name: 'Save', exact: true }).click());
    await p.locator('.doc-facts', { hasText: 'rev 2' }).waitFor(); await p.locator('.doc-text h2', { hasText: 'Added here' }).waitFor();
    assert.equal((await read(`/docs/${ours}`)).revision, 2);
    ok(`${name}: an edit in place is saved as revision 2`);

    // ---- two writers at once
    const area = p.locator('#doc-edit-body'), bar = p.locator('.doc-tools'), choice = p.locator('[data-doc-conflict]'), edit = p.getByRole('button', { name: 'Edit', exact: true });
    const button = what => bar.getByRole('button', { name: what, exact: true });
    const inSight = async what => { const b = await bar.boundingBox(); assert(b && b.y >= 0 && b.y + b.height <= viewport.height, `the bar is out of sight ${what}: ${JSON.stringify(b)}`); };
    const base2 = await p.inputValue('#doc-edit-body'), mine = `${base2}\n\n${'A paragraph of mine.\n\n'.repeat(60)}The end of mine.`;
    await edit.click(); await area.fill(mine); await p.evaluate(() => scrollTo(0, document.documentElement.scrollHeight)); await p.waitForTimeout(200);
    assert(await p.evaluate(() => scrollY) > 300, 'the text is too short to scroll'); await inSight('at the end of the text');
    await api(`/docs/${ours}`, { body: 'What they wrote.' }, 'PUT');
    const before = errors.length;
    const [refused] = await Promise.all([p.waitForResponse(r => r.request().method() === 'PUT'), button('Save').click()]);
    assert.equal(refused.status(), 409); assert.equal((await refused.json()).error.code, 'revision_conflict');
    await bar.getByText('Not saved: somebody saved revision 3').waitFor(); await choice.waitFor(); await inSight('after the conflict'); await fits(p); await shot(p, 'doc-conflict');
    assert.equal(await area.inputValue(), mine, 'the conflict took the text away'); assert.equal((await read(`/docs/${ours}`)).body, 'What they wrote.');
    const [theirs] = await Promise.all([c.waitForEvent('page'), choice.getByRole('link', { name: 'View theirs' }).click()]);
    await theirs.locator('.doc-text', { hasText: 'What they wrote.' }).waitFor(); await theirs.close(); await p.bringToFront();
    assert.equal(await area.inputValue(), mine);
    await sends('PUT', `/docs/${ours}`, () => choice.getByRole('button', { name: 'Replace theirs' }).click());
    await p.locator('.doc-facts', { hasText: 'rev 4' }).waitFor(); assert.equal((await read(`/docs/${ours}`)).body, mine);
    // The browser logs the refusal, as it should. Nothing else may be wrong.
    for (const e of errors.splice(before)) assert.match(e, /\b409\b/);
    ok(`${name}: a stale save is refused with 409, keeps the text, and the bar in sight offers both ways on`);

    // ---- cancel, the keyboard, and a newer revision under a reader
    await edit.click(); await area.fill(`${mine} More.`);
    p.once('dialog', d => d.dismiss()); await button('Cancel').click(); assert.equal(await area.inputValue(), `${mine} More.`, 'Cancel took the text without leave');
    p.once('dialog', d => d.accept()); await button('Cancel').click(); await area.waitFor({ state: 'hidden' });
    await edit.click(); assert.equal(await area.inputValue(), mine); await area.fill(base2);
    await sends('PUT', `/docs/${ours}`, () => p.keyboard.press('Control+s')); await p.locator('.doc-facts', { hasText: 'rev 5' }).waitFor();
    const news = p.locator('[data-doc-fresh]'); assert(!await news.isVisible());
    await api(`/docs/${ours}`, { body: `${base2}\n\nLater.` }, 'PUT');
    await news.getByText('Revision 6 is available').waitFor(); await fits(p); await news.getByRole('link', { name: 'Reload' }).click();
    await p.locator('.doc-facts', { hasText: 'rev 6' }).waitFor(); await p.locator('.doc-text', { hasText: 'Later.' }).waitFor(); assert(!await news.isVisible());
    if (phone) {
      const fold = p.locator('.doc-fold'), link = fold.locator('a', { hasText: 'The release' });
      assert(!await link.isVisible()); await fold.locator('summary').tap(); await link.waitFor(); await shot(p, 'doc-fold'); await link.tap(); await link.waitFor({ state: 'hidden' });
    }
    ok(`${name}: Cancel asks first, Ctrl+S saves, and a reader hears of a newer revision${phone ? ', and the contents fold' : ''}`);

    // ---- the palette
    await p.goto(`${base}/s/DRIP/board`); await p.keyboard.press('Control+k'); await p.fill('#palette-input', `quokka${name}`);
    const hit = p.locator('#palette-results .palette-item', { hasText: 'DRIP doc' }).first();
    await hit.waitFor(); await shot(p, 'palette'); await hit.click(); await p.waitForURL(`**/docs/${ours}`); await p.locator('.doc-text').waitFor();
    ok(`${name}: the palette finds a doc by a word in it, and opens it`);

    await p.locator('.doc-drop summary').click(); await sends('DELETE', `/docs/${ours}`, () => p.getByRole('button', { name: 'Delete doc' }).click());
    await p.waitForURL('**/docs'); await row(all).waitFor(); assert.equal(await row(ours).count(), 0);
    assert.equal((await fetch(`${base}/api/v1/docs/${ours}`, { headers: { authorization: `Bearer ${root}` } })).status, 404);
    ok(`${name}: a deleted doc is gone from the library and the API`);

    // ---- the same keys in an issue's chat, and the control room
    await p.goto(`${base}/chat/drip`); await p.locator('.chat-feed a[href="/n/DRIP-1"] > code').first().waitFor();
    assert.equal(await p.locator('.chat-feed a code', { hasText: 'drip show' }).count(), 0);
    await p.goto(`${base}/control`); await fits(p);
    const acts = p.locator('.ctl-actions', { has: p.getByRole('link', { name: `Review ${review}` }) }).first();
    await acts.waitFor(); await shot(p, 'control');
    const [main, close] = await acts.evaluate(x => ['a', 'button[value=done]'].map(s => { const e = x.querySelector(s); return { text: e.textContent, fill: getComputedStyle(e).backgroundImage, href: e.getAttribute('href') }; }));
    assert.deepEqual([main.text, close.text, main.href], ['Review', 'Close', `/n/${review}?next=%2Fcontrol`]);
    assert(/gradient/.test(main.fill) && close.fill === 'none', `Review does not stand out: ${main.fill} ${close.fill}`);
    assert.equal(await p.getByText('Mark done').count(), 0);
    ok(`${name}: the control room leads with Review, and Close is quiet`);

    await api('/chat/channels/drip', { default_agent: '' }, 'PATCH');
    await q.locator('.chat-captain > summary').getByText('No captain').waitFor({ state: 'attached' });
    await c.close();
  };
  await walk('desktop', { width: 1440, height: 900 });
  await walk('phone', { width: 390, height: 844 }, { hasTouch: true, isMobile: true });

  assert.notEqual((await read('/verify-log')).ok, false);
  assert.deepEqual(errors, []);
  ok('the log verifies, and there is no console error and nothing that the content security policy refused');
} catch (e) {
  console.error(e); status = 1;
} finally {
  await browser?.close();
  const gone = new Promise(r => server.once('exit', r));
  if (server.exitCode === null) { server.kill('SIGTERM'); await gone; }
  rmSync(work, { recursive: true, force: true });
}
process.exit(status);
