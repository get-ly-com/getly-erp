// kb-coedit2: simulation of N people typing in the SAME paragraph at the same time.
// Runs the real merge code (frontend/lib/kbMerge.ts) with Yjs, an in-memory relay and random delays, then checks:
//   1. every client ends with exactly the same paragraph HTML
//   2. no typed character is lost or duplicated (every insert uses a unique character)
//   3. each person's caret stays right after the character it was after, while remote edits arrive
// Usage: node frontend/scripts/kb-coedit-sim.mjs [N ...]     e.g.  node frontend/scripts/kb-coedit-sim.mjs 2 10 50
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { createRequire } from 'node:module';

const here = dirname(fileURLToPath(import.meta.url));
const require = createRequire(join(here, '..', 'package.json'));
const Y = require('yjs');
let ts;
try { ts = require('typescript'); } catch { ts = createRequire(join(here, '..', '..', 'package.json'))('typescript'); }

const src = readFileSync(join(here, '..', 'lib', 'kbMerge.ts'), 'utf8');
const js = ts.transpileModule(src, { compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2020 } }).outputText;
const { applyLocal, diffSplices, htmlToText, textToHtml } = await import(`data:text/javascript;base64,${Buffer.from(js).toString('base64')}`);

// Small seeded random, so a failing run can be repeated
const rng = (seed) => () => { seed = (seed * 1664525 + 1013904223) >>> 0; return seed / 2 ** 32; };

function run(n, { seed = 42, opsPerClient = 30, maxDelay = 40, debounce = 15 } = {}) {
  const rand = rng(seed + n);
  const BASE = '<p>Hello <b>world</b> and <i>friends</i> &amp; team</p>';
  const BLOCK = 'b0';

  // Starting document, built the same way the page builds it from the saved version
  const seedDoc = new Y.Doc();
  seedDoc.clientID = 1000;
  seedDoc.transact(() => {
    seedDoc.getArray('order2').push([BLOCK]);
    const t = new Y.Text();
    seedDoc.getMap('text2').set(BLOCK, t);
    t.insert(0, BASE);
  });
  const seedUpdate = Y.encodeStateAsUpdate(seedDoc);

  // Virtual clock event queue
  // Virtual clock: a binary min-heap of timed events
  const queue = [];
  let now = 0;
  let seqNo = 0;
  const less = (a, b) => a.time < b.time || (a.time === b.time && a.seq < b.seq);
  const at = (time, fn) => {
    queue.push({ time, fn, seq: seqNo++ });
    let i = queue.length - 1;
    while (i > 0) { const p = (i - 1) >> 1; if (!less(queue[i], queue[p])) break; [queue[i], queue[p]] = [queue[p], queue[i]]; i = p; }
  };
  const pop = () => {
    const top = queue[0];
    const last = queue.pop();
    if (queue.length) {
      queue[0] = last;
      let i = 0;
      for (;;) {
        const l = 2 * i + 1; const r = l + 1; let m = i;
        if (l < queue.length && less(queue[l], queue[m])) m = l;
        if (r < queue.length && less(queue[r], queue[m])) m = r;
        if (m === i) break;
        [queue[i], queue[m]] = [queue[m], queue[i]]; i = m;
      }
    }
    return top;
  };

  const expected = new Set();
  let nextChar = 0x4e00;   // unique characters (CJK block) so each insert can be traced
  let caretChecks = 0;
  let caretMoves = 0;

  const clients = Array.from({ length: n }, (_, id) => {
    const doc = new Y.Doc();
    Y.applyUpdate(doc, seedUpdate, 'seed');
    const text = () => doc.getMap('text2').get(BLOCK);
    const c = { id, doc, dom: text().toString(), pending: false, timer: null, mine: [], caret: 0, left: null };

    doc.on('update', (u, origin) => {
      if (origin === 'remote' || origin === 'seed') return;
      clients.forEach((o) => { if (o !== c) at(now + 1 + rand() * maxDelay, () => o.receive(u)); });
    });

    c.capture = () => {
      c.timer = null;
      if (!c.pending) return;
      c.pending = false;
      doc.transact(() => applyLocal(text(), c.dom), 'local');
    };

    // What the browser code does: keep local typing, apply remote, re-render, put the caret back by relative position
    c.receive = (u) => {
      c.capture();
      const before = text().toString();
      const rel = Y.createRelativePositionFromTypeIndex(text(), textToHtml(before, c.caret), -1);
      Y.applyUpdate(doc, u, 'remote');
      c.dom = text().toString();
      const abs = Y.createAbsolutePositionFromRelativePosition(rel, doc);
      const moved = abs ? htmlToText(c.dom, abs.index) : c.caret;
      if (moved !== c.caret) caretMoves += 1;
      c.caret = moved;
      if (c.left && visible(c.dom).includes(c.left)) {
        caretChecks += 1;
        const plain = visible(c.dom);
        if (plain[c.caret - 1] !== c.left) throw new Error(`client ${c.id}: caret lost its place (expected after ${c.left}, found ${plain[c.caret - 1]})`);
      }
    };

    c.type = () => {
      const plain = visible(c.dom);
      const ownLeft = c.mine.filter((ch) => plain.includes(ch));
      if (ownLeft.length && rand() < 0.2) {
        // delete one of my own characters
        const ch = ownLeft[Math.floor(rand() * ownLeft.length)];
        const t = plain.indexOf(ch);
        const from = textToHtml(c.dom, t);
        const to = textToHtml(c.dom, t + 1);
        c.dom = c.dom.slice(0, from) + c.dom.slice(to);
        expected.delete(ch);
        c.caret = t;
        c.left = c.caret > 0 ? visible(c.dom)[c.caret - 1] : null;
      } else {
        // insert a unique character, usually where my caret is, sometimes elsewhere in the paragraph
        const ch = String.fromCharCode(nextChar++);
        const pos = rand() < 0.7 ? Math.min(c.caret, plain.length) : Math.floor(rand() * (plain.length + 1));
        const h = textToHtml(c.dom, pos);
        c.dom = c.dom.slice(0, h) + ch + c.dom.slice(h);
        c.mine.push(ch);
        expected.add(ch);
        c.caret = pos + 1;
        c.left = ch;
      }
      c.pending = true;
      if (!c.timer) { c.timer = true; at(now + debounce, c.capture); }
    };
    return c;
  });

  clients.forEach((c) => {
    let t = rand() * 20;
    for (let k = 0; k < opsPerClient; k += 1) { t += 1 + rand() * 25; at(t, c.type); }
  });

  let events = 0;
  while (queue.length) {
    const e = pop();
    now = e.time;
    e.fn();
    events += 1;
  }
  clients.forEach((c) => c.capture());   // nothing should be pending, but be sure
  while (queue.length) { const e = pop(); now = e.time; e.fn(); }

  const finals = clients.map((c) => c.doc.getMap('text2').get(BLOCK).toString());
  const same = finals.every((f) => f === finals[0]);
  const plain = visible(finals[0]);
  const missing = [...expected].filter((ch) => !plain.includes(ch));
  const extra = [...plain].filter((ch) => ch.charCodeAt(0) >= 0x4e00 && !expected.has(ch));
  const dup = [...plain].filter((ch, i) => ch.charCodeAt(0) >= 0x4e00 && plain.indexOf(ch) !== i);
  const baseKept = visible(finals[0]).replace(/[一-鿿]/g, '') === 'Hello world and friends & team';
  const ok = same && !missing.length && !extra.length && !dup.length && baseKept;
  return { n, ok, same, inserted: nextChar - 0x4e00, kept: expected.size, missing: missing.length, extra: extra.length, dup: dup.length, baseKept, caretChecks, caretMoves, events, length: finals[0].length };
}

// Visible text of the paragraph (tags removed, &amp; -> &)
function visible(html) { return html.replace(/<[^>]*>/g, '').replace(/&amp;/g, '&'); }

// Self-check of the diff: applying the splices to the old text must give the new text
{
  const r = rng(7);
  const alpha = 'ab<>/p &;\u4e00';
  for (let i = 0; i < 3000; i += 1) {
    const mk = (len) => Array.from({ length: len }, () => alpha[Math.floor(r() * alpha.length)]).join('');
    const a = mk(Math.floor(r() * 40));
    let b = a;
    const edits = Math.floor(r() * 4);
    for (let e = 0; e < edits; e += 1) { const p = Math.floor(r() * (b.length + 1)); b = b.slice(0, p) + mk(Math.floor(r() * 3)) + b.slice(p + Math.floor(r() * 3)); }
    let out = a;
    diffSplices(a, b).forEach((s) => { out = out.slice(0, s.index) + s.insert + out.slice(s.index + s.remove); });
    if (out !== b) { console.log('diff self-check FAILED', JSON.stringify(a), JSON.stringify(b), JSON.stringify(diffSplices(a, b))); process.exit(1); }
  }
  console.log('diff self-check: 3000 random edits PASS');
}

const sizes = process.argv.slice(2).map(Number).filter(Boolean);
let failed = false;
for (const n of sizes.length ? sizes : [2, 10, 50]) {
  for (const seed of [1, 2, 3]) {
    const t0 = Date.now();
    const r = run(n, { seed });
    failed ||= !r.ok;
    console.log(`N=${String(n).padStart(2)} seed=${seed}  ${r.ok ? 'PASS' : 'FAIL'}  converged=${r.same}  typed=${r.inserted} kept=${r.kept} missing=${r.missing} extra=${r.extra} duplicated=${r.dup} original-text-kept=${r.baseKept}  caret checks=${r.caretChecks} (moved by remote edits ${r.caretMoves})  ${Date.now() - t0} ms`);
  }
}
process.exit(failed ? 1 : 0);
