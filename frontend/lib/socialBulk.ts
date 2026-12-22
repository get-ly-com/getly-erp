// Bulk scheduling for social posts: reads a pasted or uploaded CSV, matches the account words the same
// way social.import_posts does, and finds the problems before anything is saved. Pure.

import { PLATFORM_LIMITS, textProblem } from './socialText';

export const BULK_MAX_ROWS = 200;

const each = <T,>(pick: (info: { name: string; limit: number }) => T): Record<string, T> =>
  Object.fromEntries(Object.entries(PLATFORM_LIMITS).map(([id, info]) => [id, pick(info)]));
export const LIMITS = each((info) => info.limit);
const NAMES = each((info) => info.name);

export type BulkAccount = { id: string; platform: string; handle: string; is_active?: boolean };
export type BulkRow = { title: string; text: string; accounts: string; scheduled_at: string; link_url: string; campaign: string; tags: string; notes: string };
export type CheckedRow = BulkRow & { line: number; when: string | null; matched: BulkAccount[]; errors: string[]; warnings: string[] };

// Header words people use, mapped to our columns
const ALIASES: Record<keyof BulkRow, string[]> = {
  title: ['title', 'name', 'post', 'post name'],
  text: ['text', 'body', 'caption', 'message', 'content', 'copy'],
  accounts: ['accounts', 'account', 'platforms', 'platform', 'networks', 'network', 'channels', 'channel'],
  scheduled_at: ['scheduled_at', 'date', 'when', 'time', 'date and time', 'schedule', 'scheduled', 'publish at'],
  link_url: ['link', 'link_url', 'url', 'video', 'video url', 'video link'],
  campaign: ['campaign'],
  tags: ['tags', 'hashtags', 'labels'],
  notes: ['notes', 'note']
};


// Splits CSV text into rows of cells. Handles quotes, "" inside quotes, CRLF, and comma, semicolon or tab.
export function parseCsv(input: string): string[][] {
  const text = (input || '').replace(/^﻿/, '');
  const firstLine = text.split(/\r?\n/, 1)[0] || '';
  const best = [',', ';', '\t'].map((d) => ({ d, n: firstLine.split(d).length })).sort((a, b) => b.n - a.n)[0];
  const delimiter = best.n > 1 ? best.d : ',';
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') { cell += '"'; i++; }
      else if (ch === '"') quoted = false;
      else cell += ch;
      continue;
    }
    if (ch === '"' && cell === '') quoted = true;
    else if (ch === delimiter) { row.push(cell); cell = ''; }
    else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i++;
      row.push(cell); cell = '';
      if (row.some((c) => c.trim() !== '')) rows.push(row);
      row = [];
    } else cell += ch;
  }
  row.push(cell);
  if (row.some((c) => c.trim() !== '')) rows.push(row);
  return rows;
}

// The first row is the header. Unknown columns are ignored; a missing "text" column is an error.
export function rowsFromCsv(input: string): { rows: BulkRow[]; error: string | null; ignored: string[] } {
  const all = parseCsv(input);
  if (all.length < 2) return { rows: [], error: 'Paste a header row and at least one post.', ignored: [] };
  const header = all[0].map((h) => h.trim().toLowerCase().replace(/[_-]+/g, ' ').replace(/\s+/g, ' '));
  const index: Partial<Record<keyof BulkRow, number>> = {};
  const ignored: string[] = [];
  header.forEach((h, i) => {
    const key = (Object.keys(ALIASES) as (keyof BulkRow)[]).find((k) => ALIASES[k].some((a) => a.replace(/_/g, ' ') === h));
    if (key && index[key] === undefined) index[key] = i;
    else if (h) ignored.push(all[0][i].trim());
  });
  if (index.text === undefined && index.title === undefined) return { rows: [], error: 'The header needs a "text" column (or "title").', ignored };
  if (index.accounts === undefined) return { rows: [], error: 'The header needs an "accounts" column.', ignored };
  if (all.length - 1 > BULK_MAX_ROWS) return { rows: [], error: `Import up to ${BULK_MAX_ROWS} posts at a time. This has ${all.length - 1}.`, ignored };
  const get = (cells: string[], key: keyof BulkRow) => (index[key] === undefined ? '' : (cells[index[key]!] ?? ''));
  const rows = all.slice(1).map((cells) => ({
    title: get(cells, 'title').trim(), text: get(cells, 'text'), accounts: get(cells, 'accounts').trim(),
    scheduled_at: get(cells, 'scheduled_at').trim(), link_url: get(cells, 'link_url').trim(), campaign: get(cells, 'campaign').trim(),
    tags: get(cells, 'tags').trim(), notes: get(cells, 'notes').trim()
  }));
  return { rows, error: null, ignored };
}

// "2026-12-24 09:30" is read in the browser's time zone; a full ISO time with a zone is kept as it is.
// Returns the ISO time, '' for no date, or null when it can't be read.
export function parseWhen(value: string): string | null {
  const v = (value || '').trim();
  if (!v) return '';
  const local = /^(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{1,2}):(\d{2}))?$/.exec(v);
  if (local) {
    const [, y, m, d, hh = '9', mm = '0'] = local;
    const date = new Date(Number(y), Number(m) - 1, Number(d), Number(hh), Number(mm));
    if (date.getFullYear() !== Number(y) || date.getMonth() !== Number(m) - 1 || date.getDate() !== Number(d) || Number(hh) > 23) return null;
    return date.toISOString();
  }
  if (/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})$/.test(v)) {
    const date = new Date(v);
    return Number.isNaN(date.getTime()) ? null : date.toISOString();
  }
  return null;
}

// Same rule as social.import_posts: a handle (with or without @), a platform id, or a platform name
export function matchAccounts(words: string, accounts: BulkAccount[]): { matched: BulkAccount[]; unknown: string[] } {
  const list = Array.from(new Set((words || '').split(/[,;|]/).map((w) => w.trim().toLowerCase()).filter(Boolean)));
  const active = accounts.filter((a) => a.is_active !== false);
  const matched = new Map<string, BulkAccount>();
  const unknown: string[] = [];
  for (const w of list) {
    const hits = active.filter((a) => {
      const h = a.handle.toLowerCase();
      return h === w || h.replace(/^@+/, '') === w.replace(/^@+/, '') || a.platform === w || (NAMES[a.platform] || '').toLowerCase() === w;
    });
    if (!hits.length) unknown.push(w);
    hits.forEach((a) => matched.set(a.id, a));
  }
  return { matched: Array.from(matched.values()), unknown };
}

export function checkRows(rows: BulkRow[], accounts: BulkAccount[], now: Date = new Date()): CheckedRow[] {
  return rows.map((row, i) => {
    const errors: string[] = [];
    const warnings: string[] = [];
    const title = (row.title || row.text.trim().split('\n')[0] || '').trim();
    if (!title) errors.push('Give the post a title or some text');
    const { matched, unknown } = matchAccounts(row.accounts, accounts);
    if (!row.accounts.trim()) errors.push('Say which accounts to post to');
    unknown.forEach((w) => errors.push(`No active account matches "${w}"`));
    if (matched.length > 10) errors.push('A post can go to up to 10 accounts');
    const when = parseWhen(row.scheduled_at);
    if (when === null) errors.push('Write the date as 2026-12-24 09:30');
    else if (when && new Date(when) < now) errors.push('This date has passed');
    if (row.link_url && !/^https:\/\/\S+$/i.test(row.link_url)) errors.push('Links must start with https://');
    // The same rule as the planner, so a row that passes here also passes when it is posted
    for (const p of Array.from(new Set(matched.map((a) => a.platform)))) {
      const problem = textProblem(p, { body: row.text, link: row.link_url });
      if (problem) errors.push(problem);
    }
    const platforms = new Set(matched.map((a) => a.platform));
    if (platforms.has('youtube') && !row.link_url) warnings.push('YouTube needs the link to a video file, so this stays a draft');
    if (platforms.has('tiktok') && !row.link_url) warnings.push('TikTok needs a video link (or an image added later), so this stays a draft');
    if (platforms.has('instagram') || platforms.has('pinterest')) warnings.push('Instagram and Pinterest need an image: add it to the post afterwards, so this stays a draft');
    if (!when && !errors.length) warnings.push('No date: saved as a draft');
    return { ...row, line: i + 2, when: when || null, matched, errors, warnings };
  });
}

// What social.import_posts receives
export const toImportRows = (rows: CheckedRow[]) => rows.filter((r) => !r.errors.length).map((r) => ({
  title: r.title, text: r.text, accounts: r.accounts, scheduled_at: r.when || '', link_url: r.link_url, campaign: r.campaign, tags: r.tags, notes: r.notes
}));

export const BULK_SAMPLE = [
  'title,text,accounts,date,link,campaign,tags',
  'Winter menu,"Our winter menu is here, with soup every day.","x, linkedin",2026-12-24 09:30,https://example.com/menu,Winter,"menu, food"',
  'Opening hours,Open late on Fridays from next week.,facebook,2026-12-26 18:00,,,'
].join('\n');
