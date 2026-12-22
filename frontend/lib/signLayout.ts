// Where things sit on a page being prepared for signing. Pure sums only: no PDF library, no screen.
// Positions are fractions of the page measured from its top-left corner, the same as docs.sign_fields.

export type FieldKind = 'signature' | 'initials' | 'date' | 'text' | 'checkbox';
export type Box = { page: number; x: number; y: number; w: number; h: number };
// signer is the person's key, not their position, so changing the order never moves a field to someone else
export type SignField = Box & { id: string; kind: FieldKind; signer: string | null; required: boolean; label: string };
export type PageFont = 'sans' | 'serif' | 'mono';
export type Align = 'left' | 'center' | 'right';
export type ListKind = 'none' | 'bullet' | 'number';
export type PageText = {
  id: string; page: number; x: number; y: number; w: number; text: string; size: number; font: PageFont;
  bold: boolean; italic: boolean; underline: boolean; align: Align; list: ListKind;
};
export type Prep = { blanks: number; texts: PageText[] };
export type Person = { key: string; name: string; email: string; phone: string; role: 'signer' | 'copy'; verify: boolean };

export const MAX_PAGES = 20;
export const MAX_PEOPLE = 10;
export const MAX_FIELDS = 300;
export const LINE_HEIGHT = 1.35;
export const FONT_SIZES = [8, 9, 10, 11, 12, 14, 16, 18, 24, 32];
const MIN_SIZE = 0.012;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

export const FIELD_KINDS: { kind: FieldKind; label: string; w: number; h: number }[] = [
  { kind: 'signature', label: 'Signature', w: 0.28, h: 0.055 },
  { kind: 'initials', label: 'Initials', w: 0.1, h: 0.045 },
  { kind: 'date', label: 'Date', w: 0.18, h: 0.03 },
  { kind: 'text', label: 'Text', w: 0.26, h: 0.03 },
  { kind: 'checkbox', label: 'Checkbox', w: 0.026, h: 0.02 }
];
export const kindInfo = (kind: FieldKind) => FIELD_KINDS.find((k) => k.kind === kind) || FIELD_KINDS[0];

const clamp = (value: number, min: number, max: number) => Math.min(Math.max(value, min), Math.max(min, max));
const round = (value: number) => Math.round(value * 100000) / 100000;

// Keeps a box fully on its page
export function keepOnPage<T extends Box>(box: T): T {
  const w = clamp(box.w, MIN_SIZE, 1);
  const h = clamp(box.h, MIN_SIZE, 1);
  return { ...box, w: round(w), h: round(h), x: round(clamp(box.x, 0, 1 - w)), y: round(clamp(box.y, 0, 1 - h)) };
}

export const resizeBox = <T extends Box>(box: T, w: number, h: number): T =>
  ({ ...box, w: round(clamp(w, MIN_SIZE, 1 - box.x)), h: round(clamp(h, MIN_SIZE, 1 - box.y)) });

// A new field with its middle at the place it was dropped
export function newField(kind: FieldKind, page: number, x: number, y: number, signer: string | null, id: string): SignField {
  const { label, w, h } = kindInfo(kind);
  return keepOnPage({ id, kind, page, x: x - w / 2, y: y - h / 2, w, h, signer, required: kind !== 'checkbox', label });
}

export type PageRect = { page: number; left: number; top: number; width: number; height: number };

// Which page is under the pointer, and where on it. The nearest page wins between two pages.
export function pageAt(rects: PageRect[], clientX: number, clientY: number): { page: number; x: number; y: number } | null {
  let best: PageRect | null = null;
  let bestGap = Infinity;
  for (const r of rects) {
    const gap = clientY < r.top ? r.top - clientY : clientY > r.top + r.height ? clientY - r.top - r.height : 0;
    if (gap < bestGap) { best = r; bestGap = gap; }
  }
  if (!best) return null;
  return { page: best.page, x: clamp((clientX - best.left) / best.width, 0, 1), y: clamp((clientY - best.top) / best.height, 0, 1) };
}

export const removePerson = (people: Person[], fields: SignField[], key: string) => ({
  people: people.filter((p) => p.key !== key),
  fields: fields.map((f) => (f.signer === key ? { ...f, signer: null } : f))
});

export function movePerson(people: Person[], from: number, to: number): Person[] {
  if (from === to || from < 0 || to < 0 || from >= people.length || to >= people.length) return people;
  const list = people.filter((_, i) => i !== from);
  return [...list.slice(0, to), people[from], ...list.slice(to)];
}

// Removing the last added blank page also removes what was put on it
export function removeBlank(prep: Prep, fields: SignField[], pageCount: number) {
  if (prep.blanks < 1) return { prep, fields };
  return {
    prep: { blanks: prep.blanks - 1, texts: prep.texts.filter((t) => t.page < pageCount) },
    fields: fields.filter((f) => f.page < pageCount)
  };
}

export function problems(people: Person[], fields: SignField[], title: string): string[] {
  const out: string[] = [];
  const signers = people.filter((p) => p.role === 'signer');
  if (!title.trim()) out.push('Give the request a title.');
  if (!signers.length) out.push('Add at least one person who signs.');
  people.forEach((p, n) => {
    const who = p.name.trim() || `person ${n + 1}`;
    if (!p.name.trim()) out.push(`Add a name for person ${n + 1}.`);
    // A signer without an email gets the link from you; a copy or an emailed code has nowhere else to go
    if (!p.email.trim() && (p.role === 'copy' || p.verify)) out.push(`Add an email address for ${who}.`);
    else if (p.email.trim() && !EMAIL.test(p.email.trim())) out.push(`Check the email address for ${who}.`);
  });
  const loose = fields.filter((f) => !signers.some((s) => s.key === f.signer)).length;
  if (loose) out.push(`${loose} ${loose === 1 ? 'field has' : 'fields have'} nobody to fill ${loose === 1 ? 'it' : 'them'} in. Choose a signer.`);
  for (const s of signers) {
    if (!fields.some((f) => f.signer === s.key && (f.kind === 'signature' || f.kind === 'initials'))) {
      out.push(`Place a signature or initials field for ${s.name.trim() || 'each signer'}.`);
    }
  }
  return out;
}

// What the database stores: signers in order, people who get a copy apart, fields by signer position
export function toRequest(people: Person[], fields: SignField[]) {
  const signers = people.filter((p) => p.role === 'signer');
  const position = new Map(signers.map((s, n) => [s.key, n + 1]));
  return {
    signers: signers.map((s) => ({ name: s.name.trim(), email: s.email.trim(), phone: s.phone.trim(), verify: s.verify })),
    copies: people.filter((p) => p.role === 'copy').map((p) => ({ name: p.name.trim(), email: p.email.trim() })),
    fields: fields.filter((f) => f.signer && position.has(f.signer)).map((f) => ({
      signer: position.get(f.signer as string), kind: f.kind, page: f.page, x: f.x, y: f.y, w: f.w, h: f.h, required: f.required, label: f.label
    }))
  };
}

// Breaks text into lines that fit. Words longer than the line are cut, so nothing runs off the page.
export function wrapText(text: string, width: number, measure: (s: string) => number): string[] {
  const out: string[] = [];
  for (const paragraph of text.replace(/\r/g, '').split('\n')) {
    let line = '';
    for (const word of paragraph.split(/(\s+)/)) {
      if (!word) continue;
      if (measure(line + word) <= width) { line += word; continue; }
      if (line.trim()) { out.push(line.trimEnd()); line = ''; }
      if (/^\s+$/.test(word)) continue;
      let rest = word;
      while (measure(rest) > width && rest.length > 1) {
        let cut = rest.length - 1;
        while (cut > 1 && measure(rest.slice(0, cut)) > width) cut -= 1;
        out.push(rest.slice(0, cut));
        rest = rest.slice(cut);
      }
      line = rest;
    }
    out.push(line.trimEnd());
  }
  return out;
}

export const listMark = (list: ListKind, n: number) => (list === 'bullet' ? '•' : list === 'number' ? `${n + 1}.` : '');

const isText = (t: any): t is PageText => !!t && typeof t.id === 'string' && typeof t.text === 'string'
  && [t.page, t.x, t.y, t.w, t.size].every((n) => Number.isFinite(n));

// Reads back what was saved with a draft; anything unexpected is dropped
export function readPrep(value: any): Prep {
  const blanks = Number.isInteger(value?.blanks) ? clamp(value.blanks, 0, MAX_PAGES) : 0;
  return { blanks, texts: Array.isArray(value?.texts) ? value.texts.filter(isText) : [] };
}
