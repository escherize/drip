#!/usr/bin/env node
//
// Records the replay of a real run from a live drip server: dag-replay.mp4 and its poster frame,
// dag-replay.jpg. It only reads the server; the one thing it posts is the sign-in.
//
//   PLAYWRIGHT=/path/to/playwright/index.mjs scripts/record-dag-replay.mjs
//
//   --base URL    the server, on this machine (default http://127.0.0.1:4747)
//   --out DIR     where the video and poster go (default .blood/tmp/dag-replay)
//   --checks DIR  where the check frames and the raw recording go (default .blood/tmp/video-check)
//
// The token comes from ~/.config/drip/config.json. It is sent to POST /session and never printed.
// Sign-in happens outside the page, so it cannot appear in the recording.

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, openSync, readFileSync, readSync, closeSync, rmSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const args = process.argv.slice(2), repo = fileURLToPath(new URL('..', import.meta.url));
const option = (name, or) => { const at = args.indexOf(name); return at < 0 ? or : args[at + 1]; };
const base = option('--base', 'http://127.0.0.1:4747').replace(/\/$/, '');
const out = resolve(option('--out', join(repo, '.blood/tmp/dag-replay'))), checks = resolve(option('--checks', join(repo, '.blood/tmp/video-check')));
const mp4 = join(out, 'dag-replay.mp4'), jpg = join(out, 'dag-replay.jpg'), raw = join(checks, 'raw.webm');
assert(['127.0.0.1', 'localhost', '[::1]'].includes(new URL(base).hostname), 'the token is only sent to this machine');

const PAGE = '/s/DEMO/dag/DEMO-1?at=2235', FIRST = 2178, POSTER = 2193, LAST = 2235;
const SIZE = { width: 1920, height: 1080 }, BEAT = 950, MAX_MB = 8;
const MAX_ZOOM = 1.28, PAD_X = 96, PAD_Y = 56;
// How long to rest on the steps that tell the story, in ms. Every other step gets BEAT.
const HOLD = new Map([
  [2190, 3000], // the whole DAG, with DEMO-2 and DEMO-3 on the Ready Frontier
  [2193, 2600], // claude-DEMO-2 takes its lease
  [2200, 2600], // codex-DEMO-3 takes its lease
  [2212, 2800], // CI fails DEMO-3
  [2224, 2500], // the rework passed, and DEMO-3 closes
  [2225, 2600], // a person approves the gate
  [2235, 3200], // everything is done, and the Merkle root verifies
]);

const { chromium } = await import(process.env.PLAYWRIGHT ?? 'playwright');
const run = (bin, argv) => execFileSync(bin, argv, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] });
const sleep = ms => new Promise(r => setTimeout(r, Math.max(0, ms)));

async function signIn(context) {
  const config = JSON.parse(readFileSync(join(homedir(), '.config/drip/config.json'), 'utf8'));
  let status = 0;
  // Playwright's own error could quote the request, so it is not passed on.
  try { status = (await context.request.post(`${base}/session`, { form: { token: config.profiles[config.default].token }, maxRedirects: 0 })).status(); } catch { }
  assert.equal(status, 303, 'sign-in failed');
}

/// Moves the replay's own slider to `seq`, and waits until that step is drawn and is what it should be.
async function goTo(page, steps, seq) {
  const index = steps.indexOf(seq);
  assert(index >= 0, `${seq} is not a step of this replay`);
  await page.evaluate(i => {
    const range = document.querySelector('.scrub-range');
    range.value = i; range.dispatchEvent(new Event('input', { bubbles: true }));
  }, index);
  await page.waitForFunction(seq => document.querySelector('[data-scrub]')?.dataset.seq === String(seq)
    && document.querySelector('[data-scrub-caption]')?.textContent
    && document.querySelector('.dag-cell:not(.is-hidden)'), seq, { timeout: 5000, polling: 'raf' });
}
const verified = page => page.waitForSelector('.scrub-ok.is-good', { timeout: 5000 });

/// Wraps `dripGraph.replay` so every step smoothly centers all visible cards inside the
/// unobstructed `.dag-wrap` safe box (below the caption pill and above the scrubber) at a
/// readable zoom with generous margins on all four sides.
async function installAutoFrame(page) {
  await page.evaluate(({ maxZoom, padX, padY }) => {
    const root = document.querySelector('[data-dag]');
    const g = root?.dripGraph;
    if (!g?.replay || !g?.setCamera) throw new Error('dripGraph replay API unavailable');
    const fitSafe = () => {
      const view = root.querySelector('.dag-wrap');
      const vr = view.getBoundingClientRect();
      const cap = document.querySelector('[data-scrub-caption]')?.getBoundingClientRect();
      const scrub = document.querySelector('[data-scrub]')?.getBoundingClientRect();
      const safeTop = cap ? Math.max(0, cap.bottom - vr.top) : 0;
      const safeBot = scrub ? Math.min(vr.height, scrub.top - vr.top) : vr.height;
      const cells = [...root.querySelectorAll('.dag-cell:not(.is-hidden,.is-ghost)')];
      if (!cells.length || !vr.width || safeBot <= safeTop) return null;
      let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
      for (const cell of cells) {
        const link = cell.querySelector('.dag-link');
        const toggle = cell.querySelector('.dag-toggle');
        const x = parseFloat(cell.style.left) || Number(cell.dataset.x) || 0;
        const y = parseFloat(cell.style.top) || Number(cell.dataset.y) || 0;
        const w = link?.offsetWidth || 236;
        const h = (link?.offsetHeight || 104) + (toggle ? 16 : 0);
        x0 = Math.min(x0, x); y0 = Math.min(y0, y);
        x1 = Math.max(x1, x + w); y1 = Math.max(y1, y + h);
      }
      const bw = Math.max(1, x1 - x0), bh = Math.max(1, y1 - y0);
      const availW = Math.max(1, vr.width - 2 * padX);
      const availH = Math.max(1, (safeBot - safeTop) - 2 * padY);
      const k = Math.min(maxZoom, availW / bw, availH / bh);
      return {
        x: vr.width / 2 - ((x0 + x1) / 2) * k,
        y: (safeTop + safeBot) / 2 - ((y0 + y1) / 2) * k,
        k,
      };
    };
    const origReplay = g.replay.bind(g);
    g.replay = (doc, opts) => {
      const pair = origReplay(doc, opts);
      if (!pair) return pair;
      const cam = fitSafe();
      if (cam) {
        const delta = Math.abs(pair.wasCam.x - cam.x) + Math.abs(pair.wasCam.y - cam.y) + Math.abs(pair.wasCam.k - cam.k) * 100;
        g.setCamera(delta > 0.5 ? pair.wasCam : cam);
        pair.cam = cam;
      }
      return pair;
    };
    const initial = fitSafe();
    if (initial) g.setCamera(initial);
  }, { maxZoom: MAX_ZOOM, padX: PAD_X, padY: PAD_Y });
}

/// Asserts that every visible card sits comfortably inside `.dag-wrap` without clipping behind
/// the right inspector, top caption pill, or bottom scrubber bar.
async function assertFramed(page, seq) {
  const report = await page.evaluate(() => {
    const root = document.querySelector('[data-dag]');
    const vr = root.querySelector('.dag-wrap').getBoundingClientRect();
    const cap = document.querySelector('[data-scrub-caption]')?.getBoundingClientRect();
    const scrub = document.querySelector('[data-scrub]')?.getBoundingClientRect();
    const capBot = cap ? cap.bottom : vr.top;
    const scrubTop = scrub ? scrub.top : vr.bottom;
    const cards = [...root.querySelectorAll('.dag-cell:not(.is-hidden,.is-ghost) .dag-link')].map(el => {
      const r = el.getBoundingClientRect();
      return {
        key: el.dataset.key,
        left: Math.round(r.left - vr.left),
        right: Math.round(vr.right - r.right),
        top: Math.round(r.top - capBot),
        bottom: Math.round(scrubTop - r.bottom),
      };
    });
    return { cards };
  });
  assert(report.cards.length > 0, `seq ${seq}: no visible cards`);
  for (const c of report.cards) {
    assert(c.left >= 48 && c.right >= 48 && c.top >= 24 && c.bottom >= 24,
      `seq ${seq}: ${c.key} clipped or too close to frame edge (margins L=${c.left} R=${c.right} T=${c.top} B=${c.bottom})`);
  }
}

/// Opens the replay in full view with finished work on show, framed on every step, at FIRST.
async function stage(context) {
  const page = await context.newPage();
  const marks = page.waitForResponse(r => r.url().includes('/api/v1/replay/marks'));
  const shown = await page.goto(base + PAGE);
  assert.equal(shown.status(), 200); assert.equal(new URL(page.url()).pathname, new URL(base + PAGE).pathname, 'not signed in');
  const steps = (await (await marks).json()).steps;
  await page.click('[data-dag-full]');
  await page.click('[data-dag-state="all"]');
  await installAutoFrame(page);
  await page.evaluate(() => document.activeElement?.blur());
  await page.mouse.move(0, 0);
  // Visit the first and last steps too, so that names and events are loaded before the take.
  for (const seq of [LAST, FIRST]) { await goTo(page, steps, seq); await verified(page); }
  await sleep(900);
  return { page, steps };
}

const look = { viewport: SIZE, deviceScaleFactor: 1, colorScheme: 'dark', reducedMotion: 'no-preference' };
mkdirSync(out, { recursive: true }); mkdirSync(checks, { recursive: true });
const browser = await chromium.launch();
let skip, length;
try {
  // The poster has a page of its own: taking a screenshot can make a recording stutter.
  const still = await browser.newContext(look);
  await signIn(still);
  const posed = await stage(still);
  await goTo(posed.page, posed.steps, POSTER); await verified(posed.page); await sleep(1000);
  await assertFramed(posed.page, POSTER);
  await posed.page.screenshot({ path: jpg, type: 'jpeg', quality: 92 });
  await still.close();

  const context = await browser.newContext({ ...look, recordVideo: { dir: checks, size: SIZE } });
  await signIn(context);
  const { page, steps } = await stage(context);
  // Comments, bodies and proofs being attached change nothing in the graph, so the take passes over them.
  const seen = await page.evaluate(async after => (await (await fetch(`/api/v1/events?after=${after}`)).json()).events.map(e => [e.seq, e.kind]), FIRST - 1);
  const kinds = new Map(seen);
  const take = steps.filter(seq => seq >= FIRST && seq <= LAST && kinds.get(seq) !== 'BlockAppended');
  for (const seq of [FIRST, ...HOLD.keys()]) assert(take.includes(seq), `${seq} is missing from the take`);

  const began = Date.now();
  let due = began;
  for (const seq of take) {
    if (seq !== FIRST) await goTo(page, steps, seq);
    if (seq === LAST) await verified(page);
    const says = await page.locator('[data-scrub-caption]').textContent();
    console.log(`${((Date.now() - began) / 1000).toFixed(1).padStart(5)}s  ${seq}  ${says}`);
    due = Math.max(due, Date.now() - 250) + (HOLD.get(seq) ?? BEAT);
    await sleep(due - Date.now());
    await assertFramed(page, seq);
  }
  assert.equal(await page.locator('.dag-cell:not(.is-hidden) .dag-link[data-state="done"]').count(), 5, 'the run does not end with all five issues done');
  const ended = Date.now(), video = page.video();
  await context.close();
  const closed = Date.now();
  rmSync(raw, { force: true });
  await video.saveAs(raw); await video.delete();
  // The recording ends as the page closes, so the take is found from the end.
  const whole = Number(run('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', raw]));
  length = (ended - began) / 1000;
  skip = Math.max(0, whole - length - Math.min(0.2, (closed - ended) / 1000));
  console.log(`raw ${whole.toFixed(2)}s, take from ${skip.toFixed(2)}s for ${length.toFixed(2)}s`);
} finally { await browser.close(); }

// CRF 21, not 17: the moving grain that hides banding costs 19 MB at 17, and text looks the same at 21.
// Playwright records in BT.601 without saying so, and browsers take untagged HD video for BT.709.
// The scaler's default rounding, and noise of an even strength, each make the dark theme darker than the page.
run('ffmpeg', ['-v', 'error', '-y', '-ss', skip.toFixed(3), '-i', raw, '-t', length.toFixed(3),
  '-c:v', 'libx264', '-crf', '21', '-preset', 'slow', '-pix_fmt', 'yuv420p', '-movflags', '+faststart',
  '-x264-params', 'aq-mode=3:chroma_qp_offset=-2:no-dct-decimate=1:deblock=-1,-1', '-vf', 'scale=in_color_matrix=bt601:out_color_matrix=bt709:flags=bicubic+accurate_rnd+full_chroma_int+full_chroma_inp,noise=alls=3:allf=t+u',
  '-colorspace', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'bt709', '-color_range', 'tv', '-an', mp4]);

/// The names of the top-level boxes of an MP4, in order. Faststart means moov comes before mdat.
function boxes(file) {
  const fd = openSync(file, 'r'), size = statSync(file).size, head = Buffer.alloc(16), names = [];
  for (let at = 0; at + 8 <= size;) {
    readSync(fd, head, 0, 16, at);
    const n = head.readUInt32BE(0), span = n === 1 ? Number(head.readBigUInt64BE(8)) : n || size - at;
    assert(span >= 8, 'broken MP4 box');
    names.push(head.toString('latin1', 4, 8)); at += span;
  }
  closeSync(fd);
  return names;
}
const probe = file => JSON.parse(run('ffprobe', ['-v', 'error', '-show_streams', '-show_format', '-of', 'json', file]));
const film = probe(mp4), v = film.streams[0], seconds = Number(film.format.duration), order = boxes(mp4), poster = probe(jpg).streams[0];
assert.equal(film.streams.length, 1);
assert.deepEqual([v.codec_name, v.pix_fmt, v.width, v.height], ['h264', 'yuv420p', 1920, 1080]);
assert.deepEqual([poster.width, poster.height], [1920, 1080]);
assert(order.indexOf('moov') < order.indexOf('mdat'), 'not faststart');
for (const [name, at] of [['start', 0], ['middle', seconds / 2], ['end', seconds - 0.2]]) {
  run('ffmpeg', ['-v', 'error', '-y', '-ss', at.toFixed(3), '-i', mp4, '-frames:v', '1', '-update', '1', join(checks, `${name}.png`)]);
}
const bytes = f => statSync(f).size;
console.log(`${mp4}: ${seconds.toFixed(2)}s, ${v.width}x${v.height}, ${v.codec_name} ${v.pix_fmt}, ${v.avg_frame_rate} fps, ${bytes(mp4)} bytes, boxes ${order.join(' ')}`);
console.log(`${jpg}: ${poster.width}x${poster.height}, ${bytes(jpg)} bytes`);
assert(seconds >= 25 && seconds <= 45, 'the video should run for 25 to 45 seconds');
assert(bytes(mp4) < MAX_MB * 1e6, `the video should be under ${MAX_MB} MB`);
