#!/usr/bin/env node
//
// Plays the timeline in a real browser, against a compiled drip binary with a database of its own in
// a temporary directory: that the playhead glides over events of the same second, that Graph |
// Timeline and the landing page's DAG | Timeline keep their place, and that idle lanes fold away. Also that a drag over
// the chrome of a page selects nothing, while issue text, code, keys and fields can be selected.
//
//   PLAYWRIGHT=/path/to/playwright/index.mjs scripts/verify-timeline.mjs --bin ./drip
//
//   --port N      the port of the scratch server (default 14807)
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
const bin = option('--bin'), port = option('--port', '14807'), shots = option('--shots'), exported = option('--page');
if (!bin) { console.error('verify-timeline: --bin is needed'); process.exit(2); }
if (shots) mkdirSync(shots, { recursive: true });
const { chromium } = await import(process.env.PLAYWRIGHT ?? 'playwright');

const work = mkdtempSync(join(tmpdir(), 'verify-timeline.')), base = `http://127.0.0.1:${port}`;
const server = spawn(resolve(bin), ['up', '--db', join(work, 'drip.db'), '--port', port], { env: { HOME: work, USER: 'founder', PATH: process.env.PATH }, stdio: ['ignore', 'pipe', 'pipe'] });
process.on('exit', () => server.kill());
for (const s of ['SIGINT', 'SIGTERM']) process.on(s, () => process.exit(130));
let said = '', browser, status = 0;
for (const out of [server.stdout, server.stderr]) out.on('data', d => { said += d; });
const sleep = ms => new Promise(r => setTimeout(r, ms));
const ok = what => console.log(`ok  ${what}`);
const BOTS = 10;
const LONG = 'Milestone: ÅÉ long titles with gjpqy below the line never clip, however many lines the Timeline header needs for them in a narrow window or a wide one';

/// Bots that work one after the other, nearly all of it within a few seconds, and hand on to the next.
const seed = async root => {
  const as = token => async (path, body, method = 'POST') => {
    const r = await fetch(`${base}/api/v1${path}`, { method, headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' }, body: JSON.stringify(body) });
    assert(r.ok, `${path}: ${r.status} ${await r.clone().text()}`);
    return r.json();
  };
  const api = as(root);
  await api('/streams', { key: 'REL', title: 'Release' });
  const make = async (title, parent) => (await api('/streams/REL/nodes', { title, labels: {}, parent })).node;
  const top = await make('Ship v1'), keys = [];
  for (let i = 0; i < BOTS; i++) {
    keys.push(await make(`Part ${i}`, top));
    if (i) await api(`/nodes/${keys[i]}/edges`, { kind: 'blocks', from: keys[i - 1] });
  }
  for (const [i, key] of keys.entries()) {
    const bot = as((await api('/bots', { display: `bot-${i}`, scope: `subtree:${key}`, rights: ['read', 'write', 'claim'], max_bot_depth: 0, ttl: 86000 })).token);
    const lease = await bot(`/nodes/${key}/claim`, { ttl: 3500 }), { fence } = lease.claim;
    for (let n = 0; n < 12; n++) await bot(`/nodes/${key}/blocks`, { schema: 'comment@1', body: `note ${n}`, fence });
    await bot(`/nodes/${key}/blocks`, { schema: 'proof@1', body: 'It works.', fence });
    await bot(`/nodes/${key}`, { labels: { status: 'done' }, fence }, 'PATCH');
  }
  // In a stream of its own, so that the timeline of REL stays as it is.
  await api('/streams', { key: 'DOC', title: 'Words' });
  const prose = (await api('/streams/DOC/nodes', { title: LONG, labels: { status: 'todo' } })).node;
  await api(`/nodes/${prose}/blocks`, { schema: 'body@1', body: 'Prose to copy.\n\n```sh\ndrip show DOC-1\n```' });
  await api(`/nodes/${prose}/blocks`, { schema: 'proof@1', body: 'Proof to copy.' });
  return { top, keys, prose };
};

// ---- what a page shows

const at = p => new URL(p.url()).searchParams.get('at');
const shown = p => p.locator('[data-scrub]').getAttribute('data-seq');
const calm = p => p.locator('.scrub:not([aria-busy="true"])').waitFor();
const tab = (p, name) => p.locator('.view-tabs a', { hasText: name });
/// Steps the scrubber with one of its buttons, and waits until the page is there.
const step = async (p, by) => {
  const was = await shown(p);
  await p.locator(`[data-scrub-step="${by}"]`).click();
  await p.waitForFunction(x => document.querySelector('[data-scrub]').getAttribute('data-seq') !== x, was);
  await calm(p);
};
/// Where the element `find` names is in every frame for `ms`: what `read` makes of it, as a number.
const film = (p, read, ms) => p.evaluate(([code, ms]) => new Promise(done => {
  const read = new Function(`return ${code}`), out = [], began = performance.now();
  requestAnimationFrame(function next(t) { out.push([t, read()]); if (t - began < ms) requestAnimationFrame(next); else done(out); });
}), [read, ms]);
/// Asserts that a filmed playhead only ever goes forward, in small moves, and never rests for long.
const glides = (frames, { leap, rest }, what) => {
  let still = 0, longest = 0, most = 0;
  for (let i = 1; i < frames.length; i++) {
    const [t, x] = frames[i], [t0, x0] = frames[i - 1];
    assert(x >= x0 - 0.01, `${what}: went back from ${x0} to ${x}`);
    // A frame the browser skipped may hold as much as the frames it stands for.
    most = Math.max(most, (x - x0) / Math.max(1, (t - t0) / 17));
    still = x - x0 < 1e-4 ? still + t - t0 : 0;
    longest = Math.max(longest, still);
  }
  const way = frames.at(-1)[1] - frames[0][1];
  assert(way > 0, `${what}: did not move`);
  assert(most <= leap, `${what}: leapt by ${most.toFixed(2)}, more than ${leap}`);
  assert(longest <= rest, `${what}: stood still for ${longest.toFixed(0)} ms, more than ${rest}`);
  return `${way.toFixed(1)} in ${frames.length} frames, at most ${most.toFixed(2)} a frame, longest rest ${longest.toFixed(0)} ms`;
};
const HEAD = `parseFloat(document.querySelector('[data-tl-head]').getAttribute('x'))`;
/// The lanes as they are drawn. Checks that names, rows, ticks and the ends of arcs agree.
const lanes = p => p.evaluate(() => {
  const near = (a, b) => Math.abs(a - b) < 1.5, box = el => el.getBoundingClientRect(), faults = [];
  const names = [...document.querySelectorAll('.tl-name')], bands = [...document.querySelectorAll('[data-tl-band]')];
  const view = box(document.querySelector('.tl-scroll')), open = [];
  const seen = el => getComputedStyle(el).visibility !== 'hidden';
  names.forEach((n, i) => {
    if (n.hidden) { if (box(bands[i]).height > 0.5) faults.push(`row ${i} is open without a name`); return; }
    if (!near(box(n).top, box(bands[i]).top) || !near(box(n).height, box(bands[i]).height)) faults.push(`name and row ${i} are apart`);
    const marks = [...document.querySelectorAll(`[data-tl-on="${i}"] :is(.tl-bar,.tl-lease)`)];
    for (const m of marks) if (box(m).top < box(bands[i]).top - 1 || box(m).bottom > box(bands[i]).bottom + 1) faults.push(`a mark has left row ${i}`);
    open.push({ name: n.querySelector('b').textContent, busy: marks.some(m => box(m).right >= view.left - 3 && box(m).left <= view.right + 3) });
  });
  const shut = i => names[i].hidden;
  for (const a of document.querySelectorAll('.tl-arc')) {
    const e = a.getAttribute('data-tl-ends').split(' ').map(Number);
    if (seen(a) === (shut(e[0]) || shut(e[3]))) faults.push(`arc ${a.getAttribute('data-tl-arc')} is ${seen(a) ? 'drawn to' : 'missing between'} lanes ${e[0]} and ${e[3]}`);
    if (!seen(a)) continue;
    const d = a.querySelector('.tl-arc-line').getAttribute('d').match(/[\d.]+/g).map(Number), top = box(document.querySelector('.tl-svg')).top;
    for (const [seq, y] of [[a.getAttribute('data-tl-from'), d[1]], [a.getAttribute('data-tl-seq'), d.at(-1)]]) {
      const bar = box(document.querySelector(`.tl-tick[data-tl-seq="${seq}"] .tl-bar`));
      if (!near(bar.top + bar.height / 2 - top, y)) faults.push(`an arc misses event ${seq}`);
    }
  }
  const pill = document.querySelector('[data-tl-idle]');
  return { faults, open, all: names.length, pill: pill.hidden ? '' : pill.textContent };
});

const DRAWN = `(function(){var r=document.querySelector('.rp-line').getBoundingClientRect(),t=document.querySelector('.rp-thumb').getBoundingClientRect();return (t.left+t.width/2-r.left)/r.width*100;})()`;

try {
  let root;
  for (let i = 0; i < 100 && !root; i++) { await sleep(100); root = said.match(/keep it safe\): (\S+)/)?.[1]; }
  assert(root, `the server did not start: ${said}`);
  const k = await seed(root);
  browser = await chromium.launch({ channel: 'chromium' });
  const faults = [];
  const context = async more => {
    const c = await browser.newContext({ viewport: { width: 1440, height: 1000 }, ...more });
    c.setDefaultTimeout(10_000);
    c.on('page', p => {
      p.on('pageerror', e => faults.push(`${p.url()}: ${e.message}`));
      p.on('console', m => { if (/Content.Security.Policy|Refused to/i.test(m.text())) faults.push(`${p.url()}: ${m.text()}`); });
    });
    const p = await c.newPage();
    await p.goto(`${base}/signin`); await p.fill('#signin-token', root); await p.click('button[type=submit]');
    await p.waitForURL(u => !u.pathname.startsWith('/signin'));
    return [c, p];
  };
  const shot = async (p, name) => { if (shots) await p.screenshot({ path: join(shots, `${name}.png`) }); };

  const places = async () => {
    const [c, p] = await context();
    for (const path of ['/s/REL/dag?sort=created', `/s/REL/dag/${k.keys[2]}?sort=created`]) {
      await p.goto(base + path);
      await p.locator('[data-scrub-open]').click();
      await p.locator('.scrub.is-replay').waitFor(); await calm(p);
      await step(p, '-10'); await step(p, '-1');
      for (const [name, by] of [['Timeline', '-1'], ['Graph', '+1'], ['Timeline', null]]) {
        const seq = await shown(p);
        await tab(p, name).click();
        await p.waitForURL(u => (u.searchParams.get('view') === 'timeline') === (name === 'Timeline'));
        await calm(p);
        assert.equal(await shown(p), seq, `${path}: ${name} kept the moment`);
        assert.equal(at(p), seq); assert.equal(new URL(p.url()).searchParams.get('sort'), 'created');
        assert.equal(new URL(p.url()).pathname, path.split('?')[0]);
        if (by) await step(p, by);
      }
    }
    ok('app: Graph | Timeline keep the moment, the focus and the lens, both ways');

    // Dragged, and left before the page could follow.
    await p.goto(`${base}/s/REL/dag?at=60`); await calm(p);
    await p.waitForFunction(() => Number(document.querySelector('[data-scrub-range]').max) > 100);
    const aim = await p.evaluate(() => {
      const r = document.querySelector('[data-scrub-range]');
      r.value = 90; r.dispatchEvent(new Event('input', { bubbles: true })); r.dispatchEvent(new Event('change', { bubbles: true }));
      const to = [...document.querySelectorAll('.view-tabs a')].map(a => new URL(a.href).searchParams.get('at'));
      document.querySelectorAll('.view-tabs a')[1].click();
      return to;
    });
    await p.waitForURL(u => u.searchParams.get('view') === 'timeline'); await calm(p);
    assert(aim[0] === aim[1] && Number(aim[0]) > 60); assert.equal(await shown(p), aim[0]);
    // Left while it plays.
    await p.locator('[data-scrub-play]').click(); await sleep(2500);
    const going = Number(await shown(p));
    await tab(p, 'Graph').click(); await p.waitForURL(u => !u.searchParams.has('view')); await calm(p);
    assert(going > Number(aim[0]) && Number(await shown(p)) >= going && Number(await shown(p)) <= going + 2);
    ok('app: the links follow a drag and the playback at once');

    // What was chosen goes along, both ways.
    await p.goto(`${base}/s/REL/dag?at=120`); await calm(p);
    await p.locator(`.dag-link[data-key="${k.keys[7]}"]`).click();
    await tab(p, 'Timeline').click(); await p.waitForURL(u => u.searchParams.get('view') === 'timeline');
    assert.equal(await p.locator('.tl-detail.is-on').getAttribute('data-tl-node'), k.keys[7]);
    await p.locator(`[data-tl-row]:has-text("${k.keys[8]}") a`).first().click();
    await tab(p, 'Graph').click(); await p.waitForURL(u => !u.searchParams.has('view'));
    await p.locator(`.is-chosen .dag-link[data-key="${k.keys[8]}"]`).waitFor();
    assert.equal(await shown(p), '120');
    ok('app: the chosen issue goes along');
    await c.close();
  };

  const playback = async () => {
    const [c, p] = await context();
    await p.goto(`${base}/s/REL/dag?view=timeline&at=40`); await calm(p); await sleep(500);
    const wide = await p.locator('.tl-svg').getAttribute('width');
    for (const speed of ['1', '4']) {
      await p.locator(`[data-scrub-speed="${speed}"]`).click();
      await p.locator('[data-scrub-play]').click(); await sleep(1200);
      const from = Number(await shown(p)), frames = await film(p, `[${HEAD},Number(document.querySelector('[data-scrub-range]').value)]`, 4000);
      const steps = Number(await shown(p)) - from;
      assert(steps >= 3, `only ${steps} steps in 4 s at ${speed}x`);
      const told = glides(frames.map(([t, x]) => [t, x[0]]), { leap: 0.3, rest: 250 }, `playhead at ${speed}x`);
      glides(frames.map(([t, x]) => [t, x[1]]), { leap: 0.6, rest: 250 }, `handle at ${speed}x`);
      ok(`app: the playhead glides at ${speed}x over ${steps} steps: ${told}`);
      await p.locator('[data-scrub-play]').click(); await calm(p); await sleep(300);
      const [head, newest, grain] = await p.evaluate(() => [parseFloat(document.querySelector('[data-tl-head]').getAttribute('x')), Math.max(...[...document.querySelectorAll('.tl-tick .tl-bar')].map(b => parseFloat(b.getAttribute('x')))), document.querySelector('[data-scrub-range]').step]);
      // Not every step has a tick: after such a one it stands a little further on.
      assert(head >= newest - 0.01 && head < newest + 1, `paused, the playhead stands at ${head}, and the newest event at ${newest}`);
      assert.equal(grain, '1');
    }
    assert.equal(await p.locator('.tl-svg').getAttribute('width'), wide, 'the drawing keeps its width');
    await shot(p, 'replay');

    // In place, on the live page.
    await p.goto(`${base}/s/REL/dag?view=timeline`);
    await p.locator('[data-tl-play]').click();
    const told = glides(await film(p, HEAD, 4000), { leap: 0.3, rest: 120 }, 'live playhead');
    await p.locator('[data-tl-play]').click();
    const seq = await p.locator('.tl-row[aria-current]').getAttribute('data-tl-seq');
    await tab(p, 'Graph').click(); await p.waitForURL(u => !u.searchParams.has('view'));
    assert.equal(at(p), seq);
    ok(`app: a live timeline glides in place, and its moment goes along to the graph: ${told}`);
    await c.close();
  };

  const folding = async () => {
    const [c, p] = await context();
    for (const url of ['/s/REL/dag?view=timeline', '/s/REL/dag?view=timeline&at=190']) {
      await p.goto(base + url); await sleep(700);
      for (const part of [1, 0, 0.5]) {
        await p.evaluate(x => { const s = document.querySelector('.tl-scroll'); s.scrollLeft = (s.scrollWidth - s.clientWidth) * x; }, part);
        await sleep(900);
        const l = await lanes(p);
        assert.deepEqual(l.faults, [], `${url} at ${part}`);
        // Where nothing has happened yet, the lanes stay as they were.
        assert(l.open.length > 0 && l.open.length < l.all && (l.open.every(x => x.busy) || l.open.every(x => !x.busy)), `${url} at ${part}: ${JSON.stringify(l)}`);
        const gone = l.all - l.open.length;
        assert.equal(l.pill, `${gone} idle ${gone === 1 ? 'lane' : 'lanes'} hidden · Show all`);
      }
      await shot(p, url.includes('at=') ? 'folded-replay' : 'folded');
      await p.locator('[data-tl-idle]').click(); await sleep(400);
      let l = await lanes(p);
      assert.deepEqual(l.faults, []); assert.equal(l.open.length, l.all); assert.equal(l.pill, 'Hide idle');
      await shot(p, 'unfolded');
      await p.reload(); await sleep(700);
      assert.equal((await lanes(p)).open.length, l.all, 'Show all outlives a reload');
      await p.locator('[data-tl-idle]').click(); await sleep(400);
      l = await lanes(p);
      assert.deepEqual(l.faults, []); assert(l.open.length < l.all);
    }
    // Steps of a replay neither open every lane nor lose their place.
    await p.locator('[data-scrub-speed="4"]').click(); await p.locator('[data-scrub-play]').click();
    for (let i = 0; i < 12; i++) { await sleep(150); const n = await p.evaluate(() => [...document.querySelectorAll('.tl-name')].filter(x => !x.hidden).length); assert(n > 0 && n < 9, `${n} lanes open while it plays`); }
    await p.locator('[data-scrub-play]').click(); await sleep(1000);
    assert.deepEqual((await lanes(p)).faults, []);
    ok('app: idle lanes fold away, with names, rows and arcs in line, and Show all brings them back');
    await c.close();
  };

  const less = async () => {
    const [c, p] = await context({ reducedMotion: 'reduce' });
    await p.goto(`${base}/s/REL/dag?view=timeline&at=40`); await calm(p); await sleep(300);
    await p.locator('[data-scrub-play]').click();
    const seen = new Set((await film(p, HEAD, 3500)).map(x => x[1]));
    assert(seen.size > 1 && seen.size < 8, `it stood at ${[...seen]}`);
    await p.goto(`${base}/`);
    await p.locator('[data-rp-play]').click();
    const thumb = new Set((await film(p, DRAWN, 3000)).map(x => x[1].toFixed(1)));
    assert(thumb.size <= 3, `the thumb stood at ${[...thumb]}`);
    ok('with reduced motion the playhead and the thumb only stand on steps');
    await c.close();
  };

  const selecting = async () => {
    const [c, p] = await context();
    const selected = () => p.evaluate(() => String(getSelection()));
    /// What a drag over the whole of the first visible `what` selects, from just inside its left edge.
    const drag = async what => {
      await p.evaluate(() => getSelection().removeAllRanges());
      const el = p.locator(what).filter({ visible: true }).first();
      await el.scrollIntoViewIfNeeded();
      const r = await el.boundingBox();
      await p.mouse.move(r.x + 1, r.y + r.height / 2); await p.mouse.down();
      await p.mouse.move(r.x + r.width / 2, r.y + r.height / 2, { steps: 4 }); await p.mouse.move(r.x + r.width - 1, r.y + r.height / 2, { steps: 4 });
      const got = await selected();
      await p.mouse.up();
      return got;
    };
    // The time axis, from the first tick to the last one in view.
    for (const url of ['/s/REL/dag?view=timeline', '/s/REL/dag?view=timeline&at=120']) {
      await p.goto(base + url); await sleep(500);
      // Where the axis begins there is always a tick.
      await p.evaluate(() => { document.querySelector('.tl-scroll').scrollLeft = 0; }); await sleep(500);
      const axis = async () => {
        await p.evaluate(() => getSelection().removeAllRanges());
        const [x0, x1, y, n] = await p.evaluate(() => {
          const view = document.querySelector('.tl-scroll').getBoundingClientRect();
          const at = [...document.querySelectorAll('.tl-mark')].map(m => m.getBoundingClientRect()).filter(r => r.left >= view.left && r.right <= view.right);
          return [Math.min(...at.map(r => r.left)) + 1, Math.max(...at.map(r => r.right)) - 1, at[0].top + at[0].height / 2, at.length];
        });
        assert(n > 0, 'a tick is in view');
        await p.mouse.move(x0, y); await p.mouse.down(); await p.mouse.move(x1, y, { steps: 12 });
        const got = await selected();
        await p.mouse.up();
        return got;
      };
      assert.equal(await axis(), '', `${url}: a drag along the time axis`);
      // The same drag does select when the rule is gone, so it can tell.
      const rule = on => p.evaluate(x => { document.querySelector('.tl-frame').style.userSelect = x; }, on);
      await rule('text');
      assert.notEqual(await axis(), '', 'without the rule the drag selects the ticks');
      await rule('');
      for (const what of ['.tl-legend', '.view-tabs .dag-levels', '.topbar .crumbs', '.rail-section']) assert.equal(await drag(what), '', `${url}: a drag over ${what}`);
    }
    for (const what of ['.scrub-tools .scrub-group', '.scrub-track']) assert.equal(await drag(what), '', `a drag over ${what}`);
    await p.goto(`${base}/s/REL/dag`); await sleep(500);
    for (const what of ['.dag-legend', '.view-tabs .dag-levels']) assert.equal(await drag(what), '', `graph: a drag over ${what}`);
    await p.goto(`${base}/s/DOC/board`);
    assert.equal(await drag('.col-head'), '', 'a drag over the head of a board column');
    assert.equal((await drag('.card-top span')).trim(), k.prose, 'the key on a card');
    assert.notEqual(await p.locator('.card-title a').evaluate(x => getComputedStyle(x).userSelect), 'none', 'the title on a card');

    await p.goto(`${base}/n/${k.prose}`);
    for (const [what, text] of [['.detail-title', 'Milestone'], ['.detail-key', k.prose], ['.md p:has-text("Prose to copy.")', 'Prose to copy'], ['.md-code pre code', 'drip show DOC-1'], ['.block--proof .md p', 'Proof to copy']]) {
      const got = what === '.detail-title' ? await p.evaluate(() => { const t = document.querySelector('.detail-title'); getSelection().selectAllChildren(t); return String(getSelection()); }) : await drag(what);
      assert(got.includes(text), `a drag over ${what} selected ${JSON.stringify(got)}`);
    }
    const shut = await p.evaluate(() => [...document.querySelectorAll('input:not([type="hidden"]),textarea,select')].filter(x => getComputedStyle(x).userSelect === 'none').map(x => x.outerHTML));
    assert.deepEqual(shut, [], 'every field can be selected in');
    ok('a drag over the time axis, legends, tabs, rail, crumbs and board heads selects nothing; titles, keys, prose, code and fields can be selected');

    const live = `${base}/s/DOC/dag/${k.prose}?view=timeline`;
    await p.goto(live);
    const past = await p.locator('.tl-detail.is-on .tl-from').evaluate(a => a.href);
    for (const width of [1440, 900, 390]) for (const url of [live, past]) {
      await p.setViewportSize({ width, height: 900 });
      await p.goto(url); await sleep(300);
      const r = await p.evaluate(() => {
        const box = x => document.querySelector(x).getBoundingClientRect(), h = document.querySelector('.page-head h1'), head = box('.page-head');
        return { over: h.scrollHeight - h.clientHeight, lines: h.clientHeight / parseFloat(getComputedStyle(h).lineHeight), above: h.getBoundingClientRect().top - head.top, below: head.bottom - h.getBoundingClientRect().bottom, bar: head.top - Math.max(box('.topbar').bottom, document.querySelector('.scrub')?.getBoundingClientRect().bottom ?? 0) };
      });
      assert(r.lines > 1.5 && r.over <= 0 && r.above >= 8 && r.below >= 8 && r.bar >= 0, `the header at ${width}, ${url}: ${JSON.stringify(r)}`);
    }
    ok('a long milestone title stands whole in the Timeline header at 1440, 900 and 390 px');
    await c.close();
  };

  const landing = async (where, url) => {
    const [c, p] = await context();
    await p.goto(url);
    const now = () => p.locator('[data-rp-rail]').getAttribute('aria-valuenow').then(Number);
    const look = () => p.evaluate(read => ({
      now: document.querySelector('[data-rp-rail]').getAttribute('aria-valuenow'), say: document.querySelector('.rp-step.is-now .rp-say').textContent,
      play: document.querySelector('[data-rp-play]').textContent, thumb: new Function(`return ${read}`)(),
    }), DRAWN);
    const flip = name => p.evaluate(id => document.getElementById(id).click(), name === 'DAG' ? 'tab-rp-dag' : 'tab-rp-time');
    await p.locator('.rp-views').scrollIntoViewIfNeeded();
    // At rest.
    for (const n of [1, 2]) { await p.locator('[data-rp-on]').click(); await sleep(350); }
    for (const name of ['Timeline', 'DAG', 'Timeline']) {
      const was = await look(); await flip(name); await sleep(60);
      assert.deepEqual(await look(), was, `${where}: ${name} at rest`);
    }
    const seqs = () => p.evaluate(() => [document.querySelector('.rp-step.is-now').getAttribute('data-seq'), [...document.querySelectorAll('.rp-time [data-tl-row]:not(.is-after)')].at(-1).getAttribute('data-tl-row')]);
    assert.equal(...await seqs());
    // Going.
    await p.locator('[data-rp-back]').click(); await p.keyboard.press('Home');
    await p.locator('[data-rp-rail]').focus(); await p.keyboard.press('Home'); await sleep(300);
    await p.locator('[data-rp-play]').click(); await sleep(200);
    const filming = film(p, `[${DRAWN},${HEAD}]`, 7000);
    for (const name of ['DAG', 'Timeline', 'DAG', 'Timeline']) {
      await sleep(900);
      const was = await look(); await flip(name); const is = await look();
      assert(is.play === 'Pause' && was.play === 'Pause', `${where}: it goes on playing`);
      assert(Number(is.now) - Number(was.now) <= 1 && is.now >= was.now && is.thumb >= was.thumb - 0.01 && is.thumb - was.thumb < 2, `${where}: ${JSON.stringify([was, is])}`);
    }
    const frames = await filming;
    assert(await now() >= 4); assert.equal(...await seqs());
    const told = glides(frames.map(([t, x]) => [t, x[0]]), { leap: 0.5, rest: 150 }, `${where}: thumb`);
    glides(frames.slice(-120).map(([t, x]) => [t, x[1]]), { leap: 0.8, rest: 150 }, `${where}: playhead`);
    await shot(p, `${where}-timeline`);
    await p.locator('[data-rp-play]').click(); await sleep(350);
    const held = await look(); assert.equal(held.play, 'Play');
    await flip('DAG'); await sleep(300); await shot(p, `${where}-dag`);
    assert.deepEqual(await look(), held);
    const cards = await p.evaluate(() => { const w = document.querySelector('.rp .dag-wrap').getBoundingClientRect(); return [...document.querySelectorAll('.rp .dag-cell:not(.is-hidden)')].filter(x => { const r = x.getBoundingClientRect(); return r.width > 20 && r.left < w.right && r.right > w.left && r.top < w.bottom && r.bottom > w.top; }).length; });
    assert(cards >= 5, `${where}: ${cards} cards in view after coming back`);
    ok(`${where}: DAG | Timeline keep the step, the thumb and the playback, and it glides: ${told}`);
    await c.close();
  };

  const runs = [places, playback, folding, less, selecting, () => landing('landing', `${base}/`)];
  if (exported) runs.push(() => landing('exported', pathToFileURL(resolve(exported)).href));
  for (const r of await Promise.allSettled(runs.map(f => f()))) if (r.status === 'rejected') { console.error(r.reason); status = 1; }
  assert.deepEqual(faults, []);
  ok('no script failed and the content security policy refused nothing');
} catch (e) {
  console.error(e); status = 1;
} finally {
  await browser?.close();
  const gone = new Promise(r => server.once('exit', r));
  if (server.exitCode === null) { server.kill('SIGTERM'); await gone; }
  rmSync(work, { recursive: true, force: true });
}
process.exit(status);
