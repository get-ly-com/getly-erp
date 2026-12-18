import { strToU8, unzipSync, zipSync, strFromU8 } from 'fflate';

// Tracked changes for contracts (Ironclad gap plan, phase 3; migration 8520).
// A suggestion is "replace this exact passage (anchor) with that text" plus where the passage started when it was made
// (`at`, counted in characters the way the database counts them: Unicode code points, 0-based). Insert = an anchor that
// is kept and extended; delete = empty new text. The same rules decide where a suggestion lands here (to draw it) and
// in the database (to apply it): at the remembered place if the text there still matches, otherwise the one and only
// place the passage appears. Nothing here talks to the server, so all of it is unit tested.

export type Suggestion = { id: string; anchor: string; at: number | null; suggestion: string; author?: string; created_at?: string };
export type Segment =
  | { kind: 'text'; text: string }
  | { kind: 'change'; id: string; old: string; new: string; author?: string; created_at?: string };

// UTF-16 index (JS) <-> code point index (Postgres)
export const toCodePoints = (s: string, utf16: number) => Array.from(s.slice(0, utf16)).length;
export function toUtf16(s: string, cp: number) {
  let i = 0;
  for (let n = 0; n < cp && i < s.length; n++) i += (s.codePointAt(i)! > 0xffff ? 2 : 1);
  return i;
}

const count = (body: string, part: string) => {
  if (!part) return 0;
  let n = 0;
  for (let i = body.indexOf(part); i !== -1; i = body.indexOf(part, i + 1)) n++;
  return n;
};

// Where a suggestion's passage is now (UTF-16 start), or -1 if it can't be placed for sure
export function locate(body: string, anchor: string, at: number | null): number {
  if (!anchor) return -1;
  if (at !== null && at >= 0) {
    const i = toUtf16(body, at);
    if (body.slice(i, i + anchor.length) === anchor) return i;
  }
  return count(body, anchor) === 1 ? body.indexOf(anchor) : -1;
}

const isWord = (ch: string | undefined) => !!ch && /[\p{L}\p{N}_'’-]/u.test(ch);

// Grows [start, end) to whole words, then outwards word by word, until the passage appears only once in the text.
// Gives up (returns the whole-word passage) after 40 words.
export function uniqueAnchor(body: string, start: number, end: number): { anchor: string; start: number; end: number } {
  let s = Math.max(0, Math.min(start, body.length));
  let e = Math.max(s, Math.min(end, body.length));
  while (s > 0 && isWord(body[s - 1]) && (s === e || isWord(body[s]))) s--;
  while (e < body.length && isWord(body[e]) && (s === e || isWord(body[e - 1]))) e++;
  const grow = (dir: -1 | 1) => {
    if (dir < 0) { while (s > 0 && !isWord(body[s - 1])) s--; while (s > 0 && isWord(body[s - 1])) s--; }
    else { while (e < body.length && !isWord(body[e])) e++; while (e < body.length && isWord(body[e])) e++; }
  };
  if (s === e) grow(-1);
  if (s === e) grow(1);
  for (let step = 0; step < 40 && count(body, body.slice(s, e)) !== 1; step++) {
    const before = [s, e];
    grow(step % 2 ? 1 : -1);
    if (s === before[0] && e === before[1]) grow(step % 2 ? -1 : 1);
  }
  return { anchor: body.slice(s, e), start: s, end: e };
}

// Body with open suggestions drawn in. Suggestions that overlap one placed earlier, or can't be placed, are left out
// and returned in `unplaced`.
export function segments(body: string, list: Suggestion[]): { segments: Segment[]; unplaced: Suggestion[] } {
  const placed: { s: Suggestion; start: number; end: number }[] = [];
  const unplaced: Suggestion[] = [];
  for (const s of list) {
    const start = locate(body, s.anchor, s.at);
    const end = start + s.anchor.length;
    if (start < 0 || placed.some((p) => start < p.end && end > p.start)) { unplaced.push(s); continue; }
    placed.push({ s, start, end });
  }
  placed.sort((a, b) => a.start - b.start);
  const out: Segment[] = [];
  let i = 0;
  for (const p of placed) {
    if (p.start > i) out.push({ kind: 'text', text: body.slice(i, p.start) });
    out.push({ kind: 'change', id: p.s.id, old: p.s.anchor, new: p.s.suggestion, author: p.s.author, created_at: p.s.created_at });
    i = p.end;
  }
  if (i < body.length) out.push({ kind: 'text', text: body.slice(i) });
  return { segments: out, unplaced };
}

// The smallest differing middle of a replacement, so "net 60 days" -> "net 45 days" shows as 60 -> 45
export function trimChange(oldText: string, newText: string) {
  let a = 0;
  while (a < oldText.length && a < newText.length && oldText[a] === newText[a]) a++;
  let b = 0;
  while (b < oldText.length - a && b < newText.length - a && oldText[oldText.length - 1 - b] === newText[newText.length - 1 - b]) b++;
  return { before: oldText.slice(0, a), del: oldText.slice(a, oldText.length - b), ins: newText.slice(a, newText.length - b), after: oldText.slice(oldText.length - b) };
}

// ---------- Word (.docx) with real tracked changes ----------

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
// Word drops control characters; keep tabs
const clean = (s: string) => s.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, '');
const run = (text: string, deleted = false) => {
  const tag = deleted ? 'w:delText' : 'w:t';
  return text.split('\t').map((piece, i) => `${i ? '<w:r><w:tab/></w:r>' : ''}${piece ? `<w:r><${tag} xml:space="preserve">${esc(clean(piece))}</${tag}></w:r>` : ''}`).join('');
};

// One paragraph per line of the contract. Each open suggestion becomes a Word deletion + insertion by its author.
export function buildDocx(title: string, body: string, list: Suggestion[], now = new Date()): Uint8Array {
  const { segments: segs } = segments(body, list);
  const paras: string[][] = [[]];
  let id = 1;
  const push = (xml: string) => paras[paras.length - 1].push(xml);
  const date = (iso?: string) => (iso ? new Date(iso) : now).toISOString().replace(/\.\d{3}Z$/, 'Z');
  for (const seg of segs) {
    if (seg.kind === 'text') {
      seg.text.split('\n').forEach((line, i) => { if (i) paras.push([]); if (line) push(run(line)); });
      continue;
    }
    const t = trimChange(seg.old, seg.new);
    const who = esc((seg.author || 'Reviewer').slice(0, 100));
    const at = date(seg.created_at);
    if (t.before) push(run(t.before));
    t.del.split('\n').forEach((line, i) => { if (i) paras.push([]); if (line) push(`<w:del w:id="${id++}" w:author="${who}" w:date="${at}">${run(line, true)}</w:del>`); });
    t.ins.split('\n').forEach((line, i) => { if (i) paras.push([]); if (line) push(`<w:ins w:id="${id++}" w:author="${who}" w:date="${at}">${run(line)}</w:ins>`); });
    if (t.after) t.after.split('\n').forEach((line, i) => { if (i) paras.push([]); if (line) push(run(line)); });
  }
  const doc = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    + '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>'
    + paras.map((p) => `<w:p>${p.join('')}</w:p>`).join('')
    + '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr>'
    + '</w:body></w:document>';
  const files: Record<string, Uint8Array> = {
    '[Content_Types].xml': strToU8('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>'),
    '_rels/.rels': strToU8('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/></Relationships>'),
    'docProps/core.xml': strToU8(`<?xml version="1.0" encoding="UTF-8" standalone="yes"?><cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>${esc(title.slice(0, 200))}</dc:title></cp:coreProperties>`),
    'word/document.xml': strToU8(doc)
  };
  return zipSync(files, { level: 6 });
}

export type DocxChange = { start: number; end: number; old: string; new: string; author: string | null };

const unesc = (s: string) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'")
  .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n))).replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCodePoint(parseInt(n, 16))).replace(/&amp;/g, '&');

// Text inside one run-holder (a <w:r>, or everything in a <w:ins>/<w:del>)
function runText(xml: string): string {
  let out = '';
  const re = /<w:(t|delText)(?:\s[^>]*)?>([\s\S]*?)<\/w:\1>|<w:(tab|br|cr)\b[^>]*\/>/g;
  for (let m = re.exec(xml); m; m = re.exec(xml)) out += m[3] ? (m[3] === 'tab' ? '\t' : '\n') : unesc(m[2]);
  return out;
}

// Reads word/document.xml: `base` is the text with every tracked change rejected (what we sent), `changes` the tracked
// changes as replacements of base[start, end). A deletion next to an insertion by the same author is one replacement.
export function readTrackedChanges(documentXml: string): { base: string; changes: DocxChange[] } {
  const body = documentXml.match(/<w:body\b[^>]*>([\s\S]*)<\/w:body>/)?.[1] || '';
  const paragraphs = body.match(/<w:p\b[^>]*\/>|<w:p\b[^>]*>[\s\S]*?<\/w:p>/g) || [];
  let base = '';
  const changes: DocxChange[] = [];
  paragraphs.forEach((p, pi) => {
    if (pi) base += '\n';
    const re = /<w:(ins|del)\b([^>]*)>([\s\S]*?)<\/w:\1>|<w:r\b[^>]*>[\s\S]*?<\/w:r>/g;
    for (let m = re.exec(p); m; m = re.exec(p)) {
      if (!m[1]) { base += runText(m[0]); continue; }
      const text = runText(m[3]);
      if (!text) continue;
      const author = m[2].match(/w:author="([^"]*)"/)?.[1] ?? null;
      const last = changes[changes.length - 1];
      const touching = last && last.end === base.length && last.author === (author && unesc(author));
      if (m[1] === 'del') {
        if (touching && last.new === '') { last.old += text; last.end += text.length; base += text; continue; }
        if (touching && last.old === '' ) { last.old = text; last.end += text.length; base += text; continue; }
        changes.push({ start: base.length, end: base.length + text.length, old: text, new: '', author: author && unesc(author) });
        base += text;
      } else {
        if (touching) { last.new += text; continue; }
        changes.push({ start: base.length, end: base.length, old: '', new: text, author: author && unesc(author) });
      }
    }
  });
  return { base, changes };
}

export function readDocxFile(bytes: Uint8Array) {
  const files = unzipSync(bytes, { filter: (f) => f.name === 'word/document.xml' });
  const xml = files['word/document.xml'];
  if (!xml) throw new Error('That isn’t a Word document we can read');
  return readTrackedChanges(strFromU8(xml));
}

// Turns tracked changes from a returned Word file into suggestions on the current contract text.
// Each change gets an anchor that appears only once; changes we can't place for sure are returned as `skipped`.
export function changesToSuggestions(body: string, read: { base: string; changes: DocxChange[] }) {
  const out: { anchor: string; at: number; suggestion: string; author: string | null }[] = [];
  const skipped: DocxChange[] = [];
  const sameText = read.base === body;
  for (const c of read.changes) {
    const u = uniqueAnchor(read.base, c.start, c.end);
    if (!u.anchor || u.anchor.length > 1000) { skipped.push(c); continue; }
    const suggestion = read.base.slice(u.start, c.start) + c.new + read.base.slice(c.end, u.end);
    const where = sameText ? u.start : locate(body, u.anchor, null);
    if (where < 0) { skipped.push(c); continue; }
    out.push({ anchor: u.anchor, at: toCodePoints(body, where), suggestion, author: c.author });
  }
  return { suggestions: out, skipped };
}
