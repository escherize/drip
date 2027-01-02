#!/usr/bin/env node
//
// Measures every page at six window sizes in a real browser, against a compiled drip binary with a
// database of its own in a temporary directory, filled with long names, URLs, leases and gates.
//
//   PLAYWRIGHT=/path/to/playwright/index.mjs scripts/verify-layout.mjs --bin ./drip
//
//   --port N      the port of the scratch server (default 14803)
//   --sizes LIST  only these sizes, such as 1280x800,390x844; several runs can share the work
//   --shots DIR   also save a full-page screenshot of every page at every size
//
// It reports, for each page and size:
//   page     the document is wider than the window
//   outside  a box or a line of text pokes out of a box around it that has a border or a background
//   cut      content is clipped with nothing to say so: no ellipsis and no way to scroll
//   scroll   a box scrolls sideways that is not one of SCROLLERS
//   squeezed text with an ellipsis has no room left for even a few letters
//   wrapped  an issue key or a pill, one line high, breaks over two
//   overlap  two neighbours of a row or a grid, or their text, lie on top of each other
// It exits 1 if there is any. First it must find each kind in a page broken on purpose.

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const args = process.argv.slice(2);
const option = (name, or) => { const at = args.indexOf(name); return at < 0 ? or : args[at + 1]; };
const bin = option('--bin'), port = option('--port', '14803'), shots = option('--shots');
if (!bin) { console.error('verify-layout: --bin is needed'); process.exit(2); }
if (shots) mkdirSync(shots, { recursive: true });
const { chromium } = await import(process.env.PLAYWRIGHT ?? 'playwright');

const SIZES = option('--sizes')?.split(',').map(s => s.split('x').map(Number)) ?? [[768, 1024], [822, 1040], [960, 900], [1280, 800], [1440, 900], [390, 844]];
// Boxes made to scroll sideways, or that a reader pans.
const SCROLLERS = '.board,.lens-bar .dag-levels,.ms-row,.chat-switch,.ctl-streams,.table-wrap,.md-code pre,.diff-view,.dag-wrap,.tl-scroll,.tl-tabs,.rail,.rail *,input,textarea,select';

const work = mkdtempSync(join(tmpdir(), 'verify-layout.')), base = `http://127.0.0.1:${port}`;
const server = spawn(resolve(bin), ['up', '--db', join(work, 'drip.db'), '--port', port], { env: { HOME: work, PATH: process.env.PATH }, stdio: ['ignore', 'pipe', 'pipe'] });
process.on('exit', () => server.kill());
for (const s of ['SIGINT', 'SIGTERM']) process.on(s, () => process.exit(130));
let said = '', browser, status = 0;
for (const out of [server.stdout, server.stderr]) out.on('data', d => { said += d; });
const sleep = ms => new Promise(r => setTimeout(r, ms));

const URL_LONG = 'https://ci.example.com/artifacts/builds/2026-12-26/linux-x86_64/9f3c1a7be2d84c60b1f5/reports/coverage/index.html?run=184467440737095516&attempt=3#packages/web/src/agents_live.blood';
const WORD = 'packages/web/src/agents_live_delegation_tree_holding_lines_and_capability_pills.blood';
const TITLE = 'Audit and fix the responsive layout across every page at half-screen and split-screen widths, with the nested bots, holding cards and capability pills';
const BODY = `The previous audit only looked at two widths, so everything in between was never measured, and nested holding cards ran off the side of their card.

See ${URL_LONG} and \`${WORD}\` for the details.

- a list item with \`${WORD}::render_agents_view_at_every_width\`
- [a link](${URL_LONG})

> A quote about ${WORD}

\`\`\`sh
drip block DRIP-103 --schema proof@1 --body-file ./proof.md --idempotency-key 9f3c1a7be2d84c60b1f59f3c1a7be2d84c60b1f5 && echo a very long line that has to scroll inside its own box
\`\`\`

\`\`\`diff
--- a/${WORD}
+++ b/${WORD}
@@ -118,2 +118,2 @@
 let held = holding_lines(world, principal)
-let label = "a very long line that has to scroll inside its own box, before the change to \${held.len()} leases"
+let label = "a very long line that has to scroll inside its own box, after the change to \${held.len()} leases"
\`\`\``;

/// Fills the workspace. Answers the pages to measure, as `[name, path, what to do there first]`.
const seed = async root => {
  const as = token => async (path, body, method = 'POST') => {
    const r = await fetch(`${base}/api/v1${path}`, { method, headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' }, body: body && JSON.stringify(body) });
    assert(r.ok, `${path}: ${r.status} ${await r.clone().text()}`);
    return r.json();
  };
  const api = as(root), all = ['read', 'write', 'claim', 'spawn_issue', 'spawn_bot'];
  await api('/streams', { key: 'ENG', title: 'Engine, layout and everything else that has a rather long stream title' });
  await api('/streams', { key: 'INFRASTRUC', title: WORD });
  const wide = (await api('/streams/INFRASTRUC/nodes', { title: TITLE, labels: { priority: '1', area: 'web' } })).node;
  await api(`/nodes/${wide}/claim`, { ttl: 3500 });
  const make = async (title, labels = {}, parent) => (await api('/streams/ENG/nodes', { title, labels, parent })).node;
  const write = (key, schema, body) => api(`/nodes/${key}/blocks`, { schema, body });
  const wait = (key, from) => api(`/nodes/${key}/edges`, { kind: 'blocks', from });

  for (const kind of ['decision', 'finding']) await make(TITLE, { kind: 'doc', doc_kind: kind, slug: `a-doc-with-a-long-slug-about-${kind}s-in-the-layout`, area: 'web', confidence: 'confirmed', paths: `${WORD},packages/web/**,docs/**` });
  const mile = await make(`Milestone: ${TITLE}`, { area: 'web' });
  for (const n of [2, 3, 4]) await make(`Work of release ${n}`, {}, await make(`Release ${n} with a long name for a small card`));
  const epic = await make('Delegation and leases', { area: 'web', priority: '2' }, mile);
  const main = await make(TITLE, { priority: '1', area: 'web', component: 'delegation-tree-and-capability-pills', owner: 'the-responsive-layout-working-group', sprint: '2026-W52-the-long-one', reviewer: 'grace' }, epic);
  const held = [main];
  for (let i = 0; i < 5; i++) held.push(await make(i % 2 ? `${WORD} is too wide` : `${TITLE} (part ${i})`, { priority: String(i % 5), area: 'web' }, i % 2 ? epic : main));
  for (const key of held) await write(key, 'body@1', BODY);
  const states = ['backlog', 'todo', 'in-progress', 'in-review', 'done', 'cancelled'];
  for (const [i, s] of states.entries()) {
    const key = await make(`An issue that is ${s}: ${i % 2 ? URL_LONG : TITLE}`, { status: s, priority: String(i % 5), area: 'server', sprint: '2026-W52-the-long-one' }, epic);
    // With a proof, the control room asks for its review.
    if (s === 'in-review') await write(key, 'proof@1', BODY);
  }
  for (const s of ['comment', 'finding', 'decision', 'handoff', 'proof', 'custom-schema-of-the-full-length']) await write(main, `${s}@1`, BODY);
  await write(main, 'result@1', JSON.stringify({ file: WORD, url: URL_LONG, nested: { list: [WORD, { deep: URL_LONG }] } }));
  await wait(main, held[2]); await wait(held[3], held[2]); await wait(held[4], held[3]);
  const gates = [];
  for (const t of [`Approve: ${TITLE}`, `Approve ${WORD}`]) {
    const g = await make(t, { kind: 'gate', area: 'release' }, mile);
    await write(g, 'body@1', BODY); await write(g, 'proof@1', BODY); await write(g, 'finding@1', BODY);
    gates.push(g);
  }
  const shut = await make('Rejected gate', { kind: 'gate' }, mile);
  await write(shut, 'body@1', BODY);
  const open = await api('/gates', undefined, 'GET');
  await api(`/gates/${shut}/decide`, { approve: false, subject_seq: open.find(g => g.key === shut).subject_seq, comment: BODY });

  const spawn = (token, display, scope, depth) => as(token)('/bots', { display, scope, rights: depth ? all : ['read', 'write', 'claim'], max_bot_depth: depth, ttl: 86000 });
  const b1 = await spawn(root, 'coordinator-for-the-responsive-layout-audit', 'stream:ENG', 4);
  const b2 = await spawn(b1.token, 'planner', `subtree:${mile}`, 3);
  const b3 = await spawn(b2.token, 'worker-drip-103-with-a-name-that-goes-on-and-on-without-a-space', `subtree:${epic}`, 2);
  const b4 = await spawn(b3.token, 'verifier', `subtree:${main}`, 1);
  const b5 = await spawn(b4.token, 'leaf-bot', `subtree:${main}`, 0);
  const free = [[b2, held[2]], [b3, held[5]], [b3, held[1]], [b5, held[1]]];
  for (const [b, key] of free) await as(b.token)(`/nodes/${key}/claim`, { ttl: 3500 }).catch(e => { if (!/409/.test(e.message)) throw e; });
  // Two holders who say how they are doing, for as long as this runs: the server forgets it after 30 s.
  const say = async () => {
    for (const { node, fence, holder } of (await api('/pulse', undefined, 'GET')).leases) {
      const b = [b2, b3, b5].find(x => x.principal === holder);
      if (b) await as(b.token)(`/nodes/${node}/presence`, b === b2 ? { fence, state: 'blocked', detail: `Which of these may I delete? ${WORD}` } : { fence, state: 'working', detail: `running ${WORD}` });
    }
  };
  await say();
  setInterval(() => say().catch(() => {}), 10000).unref();
  const gone = await spawn(root, 'revoked-bot', 'stream:ENG', 0);
  await api(`/principals/${gone.principal ?? gone.id}/revoke`, {}).catch(e => { throw new Error(`${e.message} ${Object.keys(gone)}`); });

  for (const layout of ['board', 'list', 'dag', 'agents', 'log']) {
    await api('/views', { slug: `every-${layout}-with-a-long-slug`, title: `${TITLE} as ${layout}`, layout, stream: 'ENG', group_by: layout === 'board' ? 'status' : null, columns: ['area', 'component', 'owner', 'sprint'], filter: ['area!=nothing-at-all-like-this'], under_node: null, has_schema: null, sort: ['-number'], ready_only: false });
  }
  // Chats: long names and words, both shapes of tool calls, a thread with a diff, and permissions.
  const talk = 'a-channel-with-the-longest-name-there-can-be-here';
  await api('/chat/channels', { slug: talk.slice(0, 48), title: TITLE });
  await api('/chat/channels', { slug: 'nothing-said-yet' });
  const post = (body, more = {}, channel = 'hq', token = root) => as(token)(`/chat/${channel}/messages`, { body, ...more });
  const tools = [{ title: `Ran ${WORD}`, body: BODY }, { label: `Read ${URL_LONG}`, detail: '' }];
  const head = await post(BODY, { tools, issue_key: main });
  for (const t of [`${WORD} ${URL_LONG}`, BODY]) await post(t, { thread_id: head.id, tools });
  await post(`See #${main} and #${gates[0]}`, { issue_key: gates[0] });
  await post(BODY, { tools }, 'eng', b1.token);
  await post(TITLE, {}, talk.slice(0, 48));
  await api(`/chat/threads/${head.id}/diff`, { diff_text: BODY.split('```diff\n')[1].split('\n```')[0], files_summary: `1 file: ${WORD}` }, 'PUT');
  const mayI = (more = {}) => as(b1.token)('/permissions', { channel: 'eng', tool_name: 'Bash', command: `cat ${WORD} && curl ${URL_LONG}\n${BODY}`, cwd: `/home/somebody/${WORD}`, reason: TITLE, ...more });
  await api(`/permissions/${(await mayI()).id}/decide`, { decision: 'deny', note: BODY });
  await mayI();
  for (const thread_id of [undefined, head.id]) await api('/permissions', { channel: 'hq', tool_name: 'a_tool_with_quite_a_long_name', command: `git push ${URL_LONG}`, thread_id });
  // Docs: a long title, every kind of block, headings for the contents, and one saved from a thread.
  const slug = 'a-doc-with-the-longest-address-that-a-doc-can-have-in-the-layout';
  await api('/docs', { slug, title: `${TITLE} in ${WORD}`, stream_key: 'ENG', body: `${BODY}\n\n## ${TITLE}\n\n${BODY}\n\n### \`${WORD}\`\n\n${BODY}\n\n## Short\n\nThe end.` });
  await api('/docs', { slug: 'empty', title: 'Nothing yet', body: '' });
  const saved = await api(`/chat/messages/${head.id}/save-doc`, { slug: 'saved-thread', stream_key: '' });
  await api('/chat/channels/hq', { default_agent: 'worker-drip-103-with-a-name-that-goes-on-and-on-without-a-space' }, 'PATCH');
  await api(`/chat/threads/${head.id}`, { thread_owner: 'worker-drip-103-with-a-name-that-goes-on-and-on-without-a-space' }, 'PATCH');
  const { seq } = await api(`/verify-log`, undefined, 'GET').then(x => ({ seq: x.seq ?? x.events ?? 40 }));
  const at = Math.max(2, seq - 6);
  // All at once, and again for those inside: a list of the closed ones changes as they open.
  const opened = p => p.evaluate(() => {
    for (let depth = 0; depth < 4; depth++) for (const d of [...document.querySelectorAll('main details:not([open])')]) if (d.checkVisibility()) d.open = true;
  });
  return [
    ['home', '/'], ['streams', '/s'], ['board', '/s/ENG/board'], ['list', '/s/ENG/list'], ['dag', '/s/ENG/dag'], ['dag-milestone', `/s/ENG/dag/${mile}`],
    ['dag-chosen', '/s/ENG/dag', async p => { await p.locator(`.dag-link[data-key="${main}"]`).dispatchEvent('click'); await p.waitForTimeout(150); }],
    ['dag-menu', '/s/ENG/dag', p => p.locator('[data-dag-menu]').click()],
    ['dag-hidden', '/s/ENG/dag', async p => { await p.locator('[data-dag-menu]').click(); await p.getByRole('menuitem', { name: 'Hide this node' }).click(); await p.locator('[data-dag-unhide]').waitFor(); }],
    ['timeline', '/s/ENG/dag?view=timeline'], ['timeline-issue', `/s/ENG/dag/${mile}?view=timeline`], ['timeline-replay', `/s/ENG/dag?view=timeline&at=${at}`],
    ['dag-replay', `/s/ENG/dag?at=${at}`], ['agents-replay', `/v/agents?at=${at}`],
    ['issue', `/n/${main}`, opened], ['milestone', `/n/${mile}`], ['subtree-tree', `/n/${mile}`, p => p.locator('.subtree input[value="tree"]').evaluate(e => { e.click(); })],
    ['gate', `/n/${gates[0]}`, opened], ['gate-word', `/n/${gates[1]}`], ['gate-shut', `/n/${shut}`],
    ['people', '/agents', opened], ['agents', '/v/agents', opened], ['agents-revoked', '/v/agents?show_revoked=1', opened], ['control', '/control', opened], ['log', '/log'], ['docs', '/s/ENG/docs'], ['views', '/views'], ['views-delete', '/views', p => p.locator('.view-drop>summary').last().click()], ['view-delete', '/v/every-list-with-a-long-slug', p => p.locator('.view-drop>summary').click()], ['settings', '/settings', opened],
    ...['board', 'list', 'dag', 'agents', 'log'].map(l => [`view-${l}`, `/v/every-${l}-with-a-long-slug`]),
    ['list-filtered', `/s/ENG/list?filter=area!%3Dnothing-at-all-like-this&filter=owner!%3D${WORD}&updated=6h`],
    ['chat', '/chat'], ['chat-hq', '/chat/hq', opened], ['chat-thread', `/chat/hq?thread=${head.id}`, opened], ['chat-changes', `/chat/hq?thread=${head.id}&tab=changes`],
    ['chat-stream', '/s/ENG/chat', opened], ['chat-long', `/chat/${talk.slice(0, 48)}`, opened], ['chat-empty', '/chat/nothing-said-yet'],
    ['library', '/docs'], ['library-form', '/docs', opened], ['library-stream', '/docs?stream=ENG'], ['library-none', `/docs?q=${WORD}-nowhere`],
    ['doc', `/docs/${slug}`], ['doc-delete', `/docs/${slug}`, opened], ['doc-edit', `/docs/${slug}`, p => p.locator('button[data-doc-toggle]').first().click()], ['doc-empty', '/docs/empty'], ['doc-saved', `/docs/${saved.slug}`],
    ['key-board', '/s/INFRASTRUC/board'], ['key-list', '/s/INFRASTRUC/list'], ['key-dag', '/s/INFRASTRUC/dag'], ['key-issue', `/n/${wide}`],
    ['dag-full', '/s/ENG/dag', p => p.getByRole('button', { name: 'Full view' }).click()],
    ['palette', '/s/ENG/list', async p => { await p.locator('[data-palette-open]').click(); await p.locator('.palette-item').first().waitFor(); }],
    ['shortcuts', '/control', async p => { await p.keyboard.press('?'); await p.locator('#shortcuts[open]').waitFor(); }],
    ['spawned', '/agents', async p => { await opened(p); await p.fill('#spawn-name', 'another-bot-with-a-rather-long-name'); await Promise.all([p.waitForEvent('framenavigated'), p.locator('form:has(#spawn-name) button[type=submit]').click()]); await p.waitForLoadState(); }],
  ];
};

/// Runs in the page.
const measure = SCROLLERS => {
  const ONE_LINE = '.issue-key:not(.issue-row--view>*),.pill,.di-key,.k,.chip,.crumbs *';
  const found = [], seen = new Set(), EPS = 1.5;
  const css = new Map(), style = e => { let s = css.get(e); if (!s) css.set(e, s = getComputedStyle(e)); return s; };
  const name = e => e.localName + (e.getAttribute('class') ? '.' + e.getAttribute('class').trim().split(/\s+/).slice(0, 2).join('.') : '');
  const say = (kind, e, box, by) => {
    const line = `${kind} ${name(e)}${box ? ` in ${name(box)}` : ''}`;
    if (!seen.has(line)) { seen.add(line); found.push(`${line} by ${Math.round(by)}px "${(e.textContent ?? '').trim().replace(/\s+/g, ' ').slice(0, 40)}"`); }
  };
  const root = document.documentElement;
  if (root.scrollWidth > innerWidth) say('page', document.body.firstElementChild, null, root.scrollWidth - innerWidth);
  const clear = c => c === 'transparent' || /^rgba\(.*, 0\)$/.test(c);
  // A box a reader can see the edge of.
  const boxed = s => (s.borderRightStyle !== 'none' && parseFloat(s.borderRightWidth) > 0 && parseFloat(s.borderTopWidth) > 0 && !clear(s.borderRightColor)) || !clear(s.backgroundColor);
  const shown = e => e.checkVisibility({ opacityProperty: false, visibilityProperty: true });
  const speck = e => { const s = style(e); return s.clipPath !== 'none' || (s.position === 'absolute' && e.offsetWidth <= 1); };
  const all = [...document.body.querySelectorAll('*')].filter(e => !e.closest('script,style,svg svg,datalist') && !(e.closest('svg') && e.localName !== 'svg') && shown(e));
  const check = (e, rects, from) => {
    for (const r of rects) {
      if (r.width < 1 || r.height < 1) continue;
      let left = r.left, right = r.right, top = r.top, bottom = r.bottom, p = from, floats = false;
      let pos = from === e.parentElement ? style(e).position : 'static';
      for (; p && p !== document.body; p = p.parentElement) {
        const s = style(p);
        if (pos === 'fixed') return;
        // Something placed by hand over a box is not flow that got out of it.
        if (pos === 'absolute') { if (s.position === 'static') continue; pos = s.position; floats = true; }
        const b = p.getBoundingClientRect();
        if (s.overflowX !== 'visible' || s.overflowY !== 'visible') { left = Math.max(left, b.left); right = Math.min(right, b.right); top = Math.max(top, b.top); bottom = Math.min(bottom, b.bottom); if (right <= left || bottom <= top) break; }
        else if (!floats && boxed(s) && s.display !== 'inline' && s.display !== 'contents') {
          const by = Math.max(right - b.right, b.left - left, bottom - b.bottom, b.top - top);
          if (by > EPS) say('outside', e, p, by);
        }
        if (s.position === 'absolute' || s.position === 'fixed') pos = s.position;
      }
      if (!p || p === document.body) { const by = Math.max(right - innerWidth, -left); if (by > EPS && !floats) say('outside', e, document.body, by); }
    }
  };
  for (const e of all) {
    if (speck(e) || e.closest('.dag-voice')) continue;
    const s = style(e);
    if (s.display !== 'contents') check(e, [e.getBoundingClientRect()], e.parentElement);
    for (const t of e.childNodes) {
      if (t.nodeType !== 3 || !t.nodeValue.trim() || e.closest('select,textarea,svg')) continue;
      const range = document.createRange(); range.selectNodeContents(t);
      // A line box is taller than its glyphs or shorter; only its width says something here.
      check(e, [...range.getClientRects()].map(r => { const mid = (r.top + r.bottom) / 2, half = Math.min(4, r.height / 4); return { left: r.left, right: r.right, top: mid - half, bottom: mid + half, width: r.width, height: 8 }; }), e);
      if (e.matches(ONE_LINE) && new Set([...range.getClientRects()].map(r => Math.round(r.top))).size > 1) say('wrapped', e, null, 0);
    }
    const wide = e.scrollWidth - e.clientWidth;
    if (s.display !== 'inline' && e.clientWidth > 0 && wide > 1 && !e.matches(SCROLLERS)) {
      const x = s.overflowX;
      if (x === 'auto' || x === 'scroll') say('scroll', e, null, wide);
      else if ((x === 'hidden' || x === 'clip') && s.textOverflow !== 'ellipsis') say('cut', e, null, wide);
    }
    if (s.textOverflow === 'ellipsis' && s.overflowX !== 'visible' && wide > 1 && e.clientWidth < 32) say('squeezed', e, null, wide);
    if (/flex|grid/.test(s.display) && !e.closest('svg')) {
      const kids = [...e.children].filter(k => shown(k) && !/absolute|fixed|sticky/.test(style(k).position) && style(k).display !== 'contents').map(k => {
        // What runs out of a neighbour's own box counts as part of it.
        const r = k.getBoundingClientRect(), z = style(k);
        const more = z.overflowX === 'visible' && !/^inline$/.test(z.display) && k.offsetWidth ? Math.max(0, k.scrollWidth - k.clientWidth) * r.width / k.offsetWidth : 0;
        return [k, { left: r.left, right: r.right + (more > EPS ? more : 0), top: r.top, bottom: r.bottom, width: r.width, height: r.height }];
      }).filter(([, r]) => r.width > 1 && r.height > 1);
      for (let i = 0; i < kids.length; i++) for (let j = i + 1; j < Math.min(kids.length, i + 8); j++) {
        const [a, x] = kids[i], [b, y] = kids[j];
        const w = Math.min(x.right, y.right) - Math.max(x.left, y.left), h = Math.min(x.bottom, y.bottom) - Math.max(x.top, y.top);
        if (w > EPS && h > EPS) say('overlap', b, a, Math.min(w, h));
      }
    }
  }
  return found;
};

try {
  let root;
  for (let i = 0; i < 100 && !root; i++) { await sleep(100); root = said.match(/keep it safe\): (\S+)/)?.[1]; }
  assert(root, `the server did not start: ${said}`);
  const pages = await seed(root);
  browser = await chromium.launch({ channel: 'chromium' });

  // The measure has to be able to fail.
  const lab = await browser.newPage({ viewport: { width: 400, height: 400 } });
  const box = 'border:1px solid red;width:100px';
  for (const [kind, html] of [
    ['page', '<p style="width:600px">x</p>'], ['outside', `<div style="${box}"><i style="display:block;width:150px;height:9px">x</i></div>`],
    ['outside', `<div style="${box}">averylongwordwithoutanyspacesinit</div>`], ['outside', `<div style="${box};height:20px"><p>one two three four five six seven</p></div>`],
    ['cut', `<div style="${box};overflow:hidden">averylongwordwithoutanyspacesinit</div>`], ['scroll', `<div style="${box};overflow:auto">averylongwordwithoutanyspacesinit</div>`],
    ['overlap', '<div style="display:flex;width:100px"><b style="flex:0 0 60px">x</b><b style="flex:0 0 60px;margin-left:-20px">y</b></div>'],
    ['overlap', '<div style="display:grid;grid-template-columns:50px 50px"><b>averylongword</b><b>next</b></div>'],
    ['squeezed', '<div style="width:9px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">some title</div>'], ['wrapped', '<div class="issue-key" style="width:30px">ENG- 12</div>'],
    ['', `<div style="${box};overflow:hidden;text-overflow:ellipsis">averylongwordwithoutanyspacesinit</div><div style="${box}">short</div>`],
  ]) {
    await lab.setContent(`<!DOCTYPE html><body style="margin:0">${html}`);
    const got = await lab.evaluate(measure, SCROLLERS);
    assert(kind ? got.some(x => x.startsWith(kind)) : !got.length, `the measure missed ${kind || 'that this is fine'}: ${html} ${got}`);
  }
  await lab.close();
  console.log('ok  the measure finds every kind of fault in a page broken on purpose');

  let faults = 0, measured = 0;
  await Promise.all(SIZES.map(async ([width, height]) => {
    const c = await browser.newContext({ viewport: { width, height }, reducedMotion: 'reduce', hasTouch: width < 500, isMobile: width < 500 });
    c.setDefaultTimeout(10_000);
    const s = await c.newPage();
    await s.goto(`${base}/signin`); await s.fill('#signin-token', root); await s.click('button[type=submit]');
    await s.waitForURL(u => !u.pathname.startsWith('/signin'));
    await s.close();
    const left = [...pages];
    const lane = async () => {
      for (let next; (next = left.shift());) {
        const [at, path, first] = next, p = await c.newPage(), bad = [];
        p.on('pageerror', e => bad.push(`script ${e.message}`));
        const r = await p.goto(base + path);
        if (r.status() !== 200) bad.push(`status ${r.status()}`);
        await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(250);
        if (first) await first(p);
        bad.push(...await p.evaluate(measure, SCROLLERS));
        if (shots) await p.screenshot({ path: join(shots, `${at}-${width}.png`), fullPage: true });
        await p.close();
        measured++; faults += bad.length;
        for (const b of bad) console.log(`BAD ${width} ${at}: ${b}`);
      }
    };
    await Promise.all([lane(), lane()]);
    await c.close();
  }));
  console.log(`${faults ? 'verify-layout: ' : 'ok  '}${measured} pages measured (${pages.length} pages, ${SIZES.map(s => s.join('x')).join(' ')}), ${faults} faults`);
  if (faults) status = 1;
} catch (e) {
  console.error(e); status = 1;
} finally {
  await browser?.close();
  const gone = new Promise(r => server.once('exit', r));
  if (server.exitCode === null) { server.kill('SIGTERM'); await gone; }
  rmSync(work, { recursive: true, force: true });
}
process.exit(status);
