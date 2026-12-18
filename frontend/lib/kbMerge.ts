// kb-coedit2: character-level merge helpers for live co-editing of knowledge base pages.
//
// Each block of a page is one Y.Text holding that block's HTML. When the editor changes, the new HTML of a block is
// compared with the shared text and only the changed characters are sent (one delete + one insert at the changed
// spot). Two people typing in the same paragraph therefore both keep their words: Yjs merges the inserts character
// by character. The helpers here have no imports so the node simulation (scripts/kb-coedit-sim.mjs) runs the same code.

// The smallest edit that turns `before` into `after`: delete `remove` characters at `index`, then insert `insert`.
// Never cuts a surrogate pair (emoji) in half.
export type Splice = { index: number; remove: number; insert: string };

const isHigh = (code: number) => code >= 0xd800 && code <= 0xdbff;
const isLow = (code: number) => code >= 0xdc00 && code <= 0xdfff;

export function diffSplice(before: string, after: string): Splice | null {
  if (before === after) return null;
  const max = Math.min(before.length, after.length);
  let start = 0;
  while (start < max && before.charCodeAt(start) === after.charCodeAt(start)) start += 1;
  if (start > 0 && isHigh(before.charCodeAt(start - 1))) start -= 1;
  let endB = before.length;
  let endA = after.length;
  while (endB > start && endA > start && before.charCodeAt(endB - 1) === after.charCodeAt(endA - 1)) { endB -= 1; endA -= 1; }
  if (endB < before.length && isLow(before.charCodeAt(endB))) { endB += 1; endA += 1; }
  return { index: start, remove: endB - start, insert: after.slice(start, endA) };
}


// Every change between `before` and `after`, as splices on `before` sorted from the END to the start (so they can be
// applied one after another without shifting each other). Uses the Myers difference algorithm after trimming the
// common start and end, so two separate edits made within one debounce stay two small edits instead of one big
// replace (a big replace would copy text that someone else is changing at the same moment).
// Falls back to one splice when the two versions are very different (a large paste), to stay fast.
const MAX_EDIT_DISTANCE = 400;

export function diffSplices(before: string, after: string): Splice[] {
  const outer = diffSplice(before, after);
  if (!outer) return [];
  const a = before.slice(outer.index, outer.index + outer.remove);
  const b = outer.insert;
  if (!a.length || !b.length) return [outer];
  const n = a.length;
  const m = b.length;
  const max = Math.min(n + m, MAX_EDIT_DISTANCE);
  const off = max + 1;
  const v = new Int32Array(2 * max + 3);
  const trace: Int32Array[] = [];
  let found = -1;
  for (let dist = 0; dist <= max && found < 0; dist += 1) {
    trace.push(v.slice());
    for (let k = -dist; k <= dist; k += 2) {
      let x = k === -dist || (k !== dist && v[off + k - 1] < v[off + k + 1]) ? v[off + k + 1] : v[off + k - 1] + 1;
      let y = x - k;
      while (x < n && y < m && a.charCodeAt(x) === b.charCodeAt(y)) { x += 1; y += 1; }
      v[off + k] = x;
      if (x >= n && y >= m) { found = dist; break; }
    }
  }
  if (found < 0) return [outer];
  // Walk back through the trace: collect single-character deletes and inserts, then join neighbours
  const ops: { at: number; del: number; ins: string }[] = [];
  let x = n;
  let y = m;
  for (let dist = found; dist > 0; dist -= 1) {
    const vv = trace[dist];
    const k = x - y;
    const prevK = k === -dist || (k !== dist && vv[off + k - 1] < vv[off + k + 1]) ? k + 1 : k - 1;
    const prevX = vv[off + prevK];
    const prevY = prevX - prevK;
    while (x > prevX && y > prevY) { x -= 1; y -= 1; }
    if (x === prevX) { ops.push({ at: x, del: 0, ins: b[prevY] }); } else { ops.push({ at: prevX, del: 1, ins: '' }); }
    x = prevX;
    y = prevY;
  }
  // ops are from the end backwards; merge touching ones
  const merged: Splice[] = [];
  ops.forEach((op) => {
    const last = merged[merged.length - 1];
    if (last && (op.at + op.del === last.index || op.at === last.index)) {
      last.insert = op.ins + last.insert;
      last.remove += op.del;
      last.index = op.at;
    } else {
      merged.push({ index: op.at, remove: op.del, insert: op.ins });
    }
  });
  const fixed = merged.map((s) => ({ ...s, index: s.index + outer.index }));
  // keep surrogate pairs whole: if any splice would cut one, use the single outer splice instead
  const cuts = fixed.some((s) => isLow(before.charCodeAt(s.index)) || isLow(before.charCodeAt(s.index + s.remove)) && s.remove > 0
    || (s.insert && (isLow(s.insert.charCodeAt(0)) || isHigh(s.insert.charCodeAt(s.insert.length - 1)))));
  return cuts ? [outer] : fixed;
}

// What a Y.Text offers (structural, so this file needs no yjs import)
export type TextLike = { toString(): string; insert(index: number, text: string): void; delete(index: number, length: number): void };

// Make the shared text equal `html` with the smallest changes. Returns true when something changed.
export function applyLocal(text: TextLike, html: string): boolean {
  const splices = diffSplices(text.toString(), html);
  splices.forEach((s) => {   // from the end to the start, so earlier positions stay valid
    if (s.remove) text.delete(s.index, s.remove);
    if (s.insert) text.insert(s.index, s.insert);
  });
  return splices.length > 0;
}

// ---------- caret mapping between visible text and the block's HTML ----------
// A caret in the editor is "n visible characters into the block". The shared text is HTML, so tags take no visible
// characters and an entity such as &amp; is one character.

const entityLength = (html: string, i: number) => {
  const m = /^&(#\d{1,7}|#x[0-9a-f]{1,6}|[a-z][a-z0-9]{1,31});/i.exec(html.slice(i, i + 40));
  return m ? m[0].length : 1;
};

// Visible characters before HTML index `index`
export function htmlToText(html: string, index: number): number {
  let count = 0;
  let i = 0;
  const end = Math.min(index, html.length);
  while (i < end) {
    const ch = html[i];
    if (ch === '<') {
      const close = html.indexOf('>', i);
      if (close === -1) break;
      i = close + 1;
    } else if (ch === '&') {
      i += entityLength(html, i);
      count += 1;
    } else {
      i += 1;
      count += 1;
    }
  }
  return count;
}

// HTML index just after the `offset`-th visible character (or before the first one when offset is 0)
export function textToHtml(html: string, offset: number): number {
  let count = 0;
  let i = 0;
  if (offset <= 0) {
    while (i < html.length && html[i] === '<') {
      const close = html.indexOf('>', i);
      if (close === -1) break;
      i = close + 1;
    }
    return i;
  }
  while (i < html.length) {
    const ch = html[i];
    if (ch === '<') {
      const close = html.indexOf('>', i);
      if (close === -1) return html.length;
      i = close + 1;
      continue;
    }
    i += ch === '&' ? entityLength(html, i) : 1;
    count += 1;
    if (count >= offset) return i;
  }
  return html.length;
}

// ---------- re-finding the text a comment is pinned to ----------

export type Anchor = { quote: string; prefix?: string | null; suffix?: string | null; start?: number | null; end?: number | null };

// Where the quoted text is now in `text` (the page's visible text), or null when it is gone.
export function findAnchor(text: string, a: Anchor): { start: number; end: number } | null {
  const quote = a.quote || '';
  if (!quote) return null;
  if (a.start != null && text.slice(a.start, a.start + quote.length) === quote) return { start: a.start, end: a.start + quote.length };
  let best: { start: number; score: number } | null = null;
  let at = text.indexOf(quote);
  while (at !== -1) {
    let score = 0;
    const pre = a.prefix || '';
    const suf = a.suffix || '';
    for (let k = 1; k <= pre.length && at - k >= 0 && text[at - k] === pre[pre.length - k]; k += 1) score += 1;
    for (let k = 0; k < suf.length && text[at + quote.length + k] === suf[k]; k += 1) score += 1;
    if (a.start != null) score -= Math.min(20, Math.abs(at - a.start) / 200);
    if (!best || score > best.score) best = { start: at, score };
    at = text.indexOf(quote, at + 1);
  }
  return best ? { start: best.start, end: best.start + quote.length } : null;
}
