// A company's own wording for ErpJoy's labels, buttons and headings (migration 9140, Setup > Words and language).
//
// The build wraps the wording written in our screens in w('Customer') (scripts/words/scan.js). This looks up what the
// company calls it. Company data is never wrapped, so it never gets here.
//
// The list is kept on this device, so a page draws in the company's words straight away; a newer list from the server
// is used from the next page on, because swapping words under someone who is typing would be worse than a short wait.

export type Word = [area: string, source: string, words: string];
export type LiveWords = { version: number; words: Word[] };

const KEY = 'erpjoy:words:';
const PREVIEW_KEY = 'erpjoy:words-preview';
const EDGES = /^([\s·•:,;.)–—-]*)([\s\S]*?)([\s·•:,;(–—…-]*)$/;

const saved = (tenant: string): LiveWords | null => {
  try {
    return JSON.parse(window.localStorage.getItem(KEY + tenant) || 'null');
  } catch {
    return null;
  }
};
const save = (tenant: string, list: LiveWords) => {
  try {
    window.localStorage.setItem(KEY + tenant, JSON.stringify(list));
  } catch {
    /* storage blocked: asked for again next time */
  }
};

let everywhere = new Map<string, string>();
let modules = new Map<string, Map<string, string>>();
// Whose list is in use. Version numbers start at 1 for every company, so they can't tell companies apart.
let owner = '';
let current: LiveWords | null = null;
let waiting: LiveWords | null = null;
let area = '';
let version = 0;
let previewing = false;
const listeners = new Set<() => void>();

// /dashboard/crm/contacts is 'crm'. Pages outside the app (sign-in, shops, customer portals) have none and keep ErpJoy's wording.
export const areaOf = (path: string): string | null => /^\/dashboard(?:\/([a-z0-9-]+))?/.exec(path)?.[1] ?? null;

const setWords = (list: LiveWords) => {
  current = list;
  everywhere = new Map();
  modules = new Map();
  for (const [where, source, words] of list.words) {
    if (!where) everywhere.set(source, words);
    else modules.set(where, (modules.get(where) || new Map()).set(source, words));
  }
};

let inApp = false;
const enter = (path: string) => {
  const found = areaOf(path);
  inApp = found !== null;
  area = found || '';
};

const lookup = (source: string) => modules.get(area)?.get(source) ?? everywhere.get(source);

/** The company's words for one of ErpJoy's own phrases. Anything that isn't text, or wasn't changed, comes back as it is. */
export function w<T>(source: T, lead?: string, tail?: string): T {
  if (typeof source !== 'string') return source;
  if (lead !== undefined || tail !== undefined)
    return `${lead || ''}${(inApp && lookup(source)) || source}${tail || ''}` as T;
  if (!inApp || (!everywhere.size && !modules.size)) return source;
  const exact = lookup(source);
  if (exact !== undefined) return exact as T;
  const parts = EDGES.exec(source);
  const found = parts && (parts[1] || parts[3]) ? lookup(parts[2]) : undefined;
  return (found === undefined ? source : `${parts![1]}${found}${parts![3]}`) as T;
}

/** ErpJoy's own wording behind a text on screen, for the few places that look for a button by its text */
export const ownWords = (shown: string): string => {
  const lists = [modules.get(area), everywhere];
  for (const list of lists) for (const [source, words] of list || []) if (words === shown) return source;
  // "Create" + an item's name: only the first part is a phrase of ours
  for (const list of lists)
    for (const [source, words] of list || [])
      if (shown.startsWith(`${words} `)) return source + shown.slice(words.length);
  return shown;
};

export const isPreviewing = () => previewing;
export const wordsVersion = () => version;
export const onWords = (listener: () => void) => {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
};

const redraw = () => {
  version += 1;
  listeners.forEach((listener) => listener());
};

/** Start using a list now and redraw the page */
export const applyWords = (tenant: string, list: LiveWords) => {
  save(tenant, list);
  if (previewing && owner === tenant) return;
  owner = tenant;
  waiting = null;
  setWords(list);
  redraw();
};

const valid = (list: any): list is LiveWords =>
  Array.isArray(list?.words) &&
  list.words.every((x: any) => Array.isArray(x) && x.length === 3 && x.every((y) => typeof y === 'string'));

// Signed in to another company in the same tab: drop the last one's words before anything of the new one shows
const switchTo = (tenant: string) => {
  if (owner === tenant) return;
  owner = tenant;
  previewing = false;
  waiting = null;
  const list = saved(tenant);
  const had = Boolean(current?.words.length);
  if (valid(list)) setWords(list);
  else {
    setWords({ version: 0, words: [] });
    current = null;
  }
  if (had || current?.words.length) redraw();
};

/** Read this device's list. Runs before the first page draws. */
export const startWords = (tenant: string, path: string) => {
  enter(path);
  owner = tenant;
  try {
    const draft = JSON.parse(window.sessionStorage.getItem(PREVIEW_KEY) || 'null');
    if (draft?.tenant === tenant && valid(draft)) {
      previewing = true;
      setWords({ version: 0, words: draft.words });
      return;
    }
  } catch {
    /* storage blocked: no preview */
  }
  const list = tenant ? saved(tenant) : null;
  if (valid(list)) setWords(list);
};

export const enterPage = (path: string) => {
  enter(path);
  if (waiting && !previewing) {
    setWords(waiting);
    waiting = null;
  }
};

/** Ask for the newest list. The first time on a device it is used at once; after that, from the next page. */
export const refreshWords = async (tenant: string, fetchWords: () => Promise<LiveWords>) => {
  switchTo(tenant);
  const list = await fetchWords();
  if (!valid(list)) return;
  // The company was changed while this was on its way
  if (owner !== tenant) return save(tenant, list);
  if (!current && list.words.length) return applyWords(tenant, list);
  save(tenant, list);
  if (list.version !== current?.version) waiting = list;
};

/** Show a draft in this browser tab only */
export const startPreview = (tenant: string, words: Word[]) => {
  window.sessionStorage.setItem(PREVIEW_KEY, JSON.stringify({ tenant, words }));
  window.location.assign('/dashboard/today');
};
export const stopPreview = () => {
  window.sessionStorage.removeItem(PREVIEW_KEY);
  window.location.assign('/dashboard/setup/words');
};
