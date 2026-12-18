// kb-mobile: offline reading for the knowledge base, kept in this browser's IndexedDB.
//
// Scope: one store per browser, owned by ONE person in ONE company (meta.owner = user id + tenant id).
//  - When a different person or company opens it, everything saved is wiped first (ensureOwner).
//  - Signing out wipes it (watchSignOut, via Supabase's auth events), so a shared phone keeps nothing.
//  - Only pages the person could read are saved: everything is fetched as the signed-in person, so page roles,
//    space view rules (RLS on docs.kb_pages) and picture rules (8477 storage policy) apply.
//  - Every sync re-asks the server for each saved page; a page that no longer comes back (access lost, deleted,
//    moved to a space they cannot see) is removed, with its pictures.
// Only page HTML (cleaned) and its pictures are stored. No API or auth answers are cached (the service worker never
// touches /api/ or Supabase), and nothing here is sent anywhere.
import { cleanHtml } from '@/components/DocsUi';
import { KB_IMAGE_BUCKET } from '@/components/KbEditorKit';
import { savedCompanyId } from '@/lib/api';
import { currentTenantId } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';

const DB_NAME = 'erpjoy-kb-offline';
const DB_VERSION = 1;
const RECENT_KEEP = 10;
const SPACE_PAGE_LIMIT = 300;
const IMAGE_RE = /data-kb-image="([0-9a-f-]{36}\/[0-9a-f-]{36}\.(?:png|jpe?g|gif|webp))"/gi;

export type OfflineReason = 'saved' | 'favourite' | 'recent' | `space:${string}`;
export type OfflinePage = {
  id: string; title: string; icon: string; space_id: string | null; parent_id: string | null; version: number;
  updated_at: string; html: string; images: string[]; reasons: OfflineReason[]; saved_at: string;
};
type Owner = { user: string; tenant: string };
type Meta = { owner?: Owner; lastSynced?: string; spaces?: string[] };

// ---------- IndexedDB plumbing ----------

let dbPromise: Promise<IDBDatabase> | null = null;
function openDb(): Promise<IDBDatabase> {
  if (typeof indexedDB === 'undefined') return Promise.reject(new Error('This browser cannot keep pages offline.'));
  dbPromise = dbPromise || new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, DB_VERSION);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains('meta')) db.createObjectStore('meta');
      if (!db.objectStoreNames.contains('pages')) db.createObjectStore('pages', { keyPath: 'id' });
      if (!db.objectStoreNames.contains('images')) db.createObjectStore('images');
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => { dbPromise = null; reject(req.error || new Error('Offline storage did not open.')); };
  });
  return dbPromise;
}

function run<T>(store: string, mode: IDBTransactionMode, fn: (s: IDBObjectStore) => IDBRequest | void): Promise<T> {
  return openDb().then((db) => new Promise<T>((resolve, reject) => {
    const tx = db.transaction(store, mode);
    const req = fn(tx.objectStore(store));
    tx.oncomplete = () => resolve(req ? (req.result as T) : (undefined as T));
    tx.onerror = () => reject(tx.error || new Error('Offline storage failed.'));
    tx.onabort = () => reject(tx.error || new Error('Offline storage is full or blocked.'));
  }));
}

const getMeta = () => run<Meta | undefined>('meta', 'readonly', (s) => s.get('meta')).then((m) => m || {});
const putMeta = (meta: Meta) => run<void>('meta', 'readwrite', (s) => s.put(meta, 'meta'));

export async function wipeOffline(): Promise<void> {
  await Promise.all(['meta', 'pages', 'images'].map((name) => run<void>(name, 'readwrite', (s) => s.clear()))).catch(() => undefined);
}

// ---------- owner ----------

export async function currentOwner(): Promise<Owner | null> {
  const { data } = await getSupabase().auth.getSession();
  const user = data.session?.user?.id || '';
  if (!user) return null;
  const tenant = savedCompanyId() || (typeof navigator !== 'undefined' && navigator.onLine ? await currentTenantId().catch(() => '') : '');
  if (tenant) return { user, tenant };
  // Offline with no company remembered in this tab: use the one the store belongs to, if it is this person's
  const meta = await getMeta().catch(() => ({} as Meta));
  return meta.owner && meta.owner.user === user ? meta.owner : null;
}

// Wipes the store when it belongs to someone else or another company. Returns false when nobody is signed in.
export async function ensureOwner(): Promise<Owner | null> {
  const owner = await currentOwner();
  if (!owner) { await wipeOffline(); return null; }
  const meta = await getMeta();
  if (!meta.owner || meta.owner.user !== owner.user || meta.owner.tenant !== owner.tenant) {
    await wipeOffline();
    await putMeta({ owner });
  }
  return owner;
}

let watching = false;
export function watchSignOut(): void {
  if (watching || typeof window === 'undefined') return;
  watching = true;
  getSupabase().auth.onAuthStateChange((event) => { if (event === 'SIGNED_OUT') wipeOffline(); });
}

// ---------- reading ----------

export const listOffline = () => run<OfflinePage[]>('pages', 'readonly', (s) => s.getAll()).then((l) => l || []);
export const getOffline = (id: string) => run<OfflinePage | undefined>('pages', 'readonly', (s) => s.get(id));
export const offlineMeta = getMeta;

// Shows saved pictures: data-kb-image paths become local blob links. Returns a function that frees them.
export async function hydrateOfflineImages(root: HTMLElement | null): Promise<() => void> {
  const urls: string[] = [];
  if (!root) return () => undefined;
  const imgs = Array.from(root.querySelectorAll<HTMLImageElement>('img[data-kb-image]'));
  await Promise.all(imgs.map(async (img) => {
    const blob = await run<Blob | undefined>('images', 'readonly', (s) => s.get(img.dataset.kbImage || '')).catch(() => undefined);
    if (blob) { const url = URL.createObjectURL(blob); urls.push(url); img.src = url; }
    else img.alt = 'This picture was not saved for offline';
  }));
  return () => urls.forEach((u) => URL.revokeObjectURL(u));
}

// ---------- saving ----------

type Row = { id: string; title: string; icon: string; space_id: string | null; parent_id: string | null; version: number; updated_at: string; body_html: string };
const ROW_COLUMNS = 'id,title,icon,space_id,parent_id,version,updated_at,body_html';

const pathsIn = (html: string) => Array.from(new Set(Array.from(html.matchAll(IMAGE_RE)).map((m) => m[1])));

async function storeImages(paths: string[]): Promise<void> {
  for (const path of paths) {
    const have = await run<Blob | undefined>('images', 'readonly', (s) => s.get(path)).catch(() => undefined);
    if (have) continue;
    // Downloaded as the signed-in person: the picture read rule (8477) applies
    const { data } = await getSupabase().storage.from(KB_IMAGE_BUCKET).download(path);
    if (data) await run<void>('images', 'readwrite', (s) => s.put(data, path));
  }
}

async function removePages(ids: string[]): Promise<void> {
  if (!ids.length) return;
  await run<void>('pages', 'readwrite', (s) => { ids.forEach((id) => s.delete(id)); });
  await pruneImages();
}

async function pruneImages(): Promise<void> {
  const used = new Set((await listOffline()).flatMap((p) => p.images));
  const keys = await run<IDBValidKey[]>('images', 'readonly', (s) => s.getAllKeys());
  const drop = (keys || []).filter((k) => !used.has(String(k)));
  if (drop.length) await run<void>('images', 'readwrite', (s) => { drop.forEach((k) => s.delete(k)); });
}

async function putRow(row: Row, reasons: OfflineReason[], previous?: OfflinePage): Promise<void> {
  const html = cleanHtml(row.body_html || '');
  const images = pathsIn(html);
  await storeImages(images);
  const page: OfflinePage = {
    id: row.id, title: row.title, icon: row.icon || '', space_id: row.space_id, parent_id: row.parent_id, version: row.version,
    updated_at: row.updated_at, html, images, reasons: Array.from(new Set([...(previous?.reasons || []), ...reasons])),
    saved_at: new Date().toISOString()
  };
  await run<void>('pages', 'readwrite', (s) => s.put(page));
}

async function fetchRows(build: (q: any) => any): Promise<Row[]> {
  const owner = await ensureOwner();
  if (!owner) throw new Error('Sign in to keep pages offline.');
  const base = getSupabase().schema('docs').from('kb_pages').select(ROW_COLUMNS).eq('tenant_id', owner.tenant).is('deleted_at', null);
  const { data, error } = await build(base);
  if (error) throw new Error(error.message || 'That did not load.');
  return (data || []) as Row[];
}

export async function savePageOffline(id: string, reason: OfflineReason = 'saved'): Promise<void> {
  const [row] = await fetchRows((q) => q.eq('id', id).limit(1));
  if (!row) throw new Error('That page was not found.');
  await putRow(row, [reason], await getOffline(id));
}

export async function saveSpaceOffline(spaceId: string): Promise<number> {
  const rows = await fetchRows((q) => q.eq('space_id', spaceId).is('archived_at', null).limit(SPACE_PAGE_LIMIT));
  for (const row of rows) await putRow(row, [`space:${spaceId}`], await getOffline(row.id));
  const meta = await getMeta();
  await putMeta({ ...meta, spaces: Array.from(new Set([...(meta.spaces || []), spaceId])) });
  return rows.length;
}

// Removes one reason; the page goes when no reason is left
export async function forgetOffline(id: string, reason: OfflineReason = 'saved'): Promise<void> {
  const page = await getOffline(id);
  if (!page) return;
  const reasons = reason === 'saved' ? [] : page.reasons.filter((r) => r !== reason);
  if (reasons.length === 0) await removePages([id]);
  else await run<void>('pages', 'readwrite', (s) => s.put({ ...page, reasons }));
}

export async function forgetSpaceOffline(spaceId: string): Promise<void> {
  const reason: OfflineReason = `space:${spaceId}`;
  for (const page of await listOffline()) if (page.reasons.includes(reason)) await forgetOffline(page.id, reason);
  const meta = await getMeta();
  await putMeta({ ...meta, spaces: (meta.spaces || []).filter((s) => s !== spaceId) });
}

// ---------- sync: refresh, add favourites and recently viewed, purge what the person can no longer read ----------

let syncing: Promise<{ kept: number; removed: number }> | null = null;
export function syncOffline(extra: { favourites?: string[]; recent?: string[] } = {}): Promise<{ kept: number; removed: number }> {
  if (typeof navigator !== 'undefined' && !navigator.onLine) return Promise.resolve({ kept: 0, removed: 0 });
  syncing = syncing || doSync(extra).finally(() => { syncing = null; });
  return syncing;
}

async function doSync(extra: { favourites?: string[]; recent?: string[] }): Promise<{ kept: number; removed: number }> {
  const owner = await ensureOwner();
  if (!owner) return { kept: 0, removed: 0 };
  const meta = await getMeta();
  const saved = await listOffline();
  const byId = new Map(saved.map((p) => [p.id, p]));
  const want = new Map<string, OfflineReason[]>();
  const add = (id: string, r: OfflineReason) => want.set(id, [...(want.get(id) || []), r]);
  // Auto-keep favourites and the last few viewed: replace those reasons with today's lists
  (extra.favourites || []).forEach((id) => add(id, 'favourite'));
  (extra.recent || []).slice(0, RECENT_KEEP).forEach((id) => add(id, 'recent'));
  saved.forEach((p) => p.reasons
    .filter((r) => (r !== 'favourite' || !extra.favourites) && (r !== 'recent' || !extra.recent))
    .forEach((r) => add(p.id, r)));
  // New pages added to a saved space
  for (const space of meta.spaces || []) {
    const rows = await fetchRows((q) => q.eq('space_id', space).is('archived_at', null).limit(SPACE_PAGE_LIMIT)).catch(() => [] as Row[]);
    rows.forEach((r) => add(r.id, `space:${space}`));
  }
  const ids = Array.from(want.keys());
  // Asked as the signed-in person: anything not returned is no longer readable (or was deleted) and is purged
  const rows: Row[] = [];
  for (let i = 0; i < ids.length; i += 100) rows.push(...await fetchRows((q) => q.in('id', ids.slice(i, i + 100))));
  const readable = new Set(rows.map((r) => r.id));
  for (const row of rows) {
    const prev = byId.get(row.id);
    const reasons = want.get(row.id) || [];
    if (prev && prev.version === row.version && prev.updated_at === row.updated_at) {
      await run<void>('pages', 'readwrite', (s) => s.put({ ...prev, reasons: Array.from(new Set(reasons)), title: row.title, icon: row.icon || '', space_id: row.space_id }));
    } else {
      await putRow(row, reasons, prev ? { ...prev, reasons: [] } : undefined);
    }
  }
  const gone = saved.map((p) => p.id).filter((id) => !readable.has(id));
  await removePages(gone);
  await pruneImages();
  await putMeta({ ...(await getMeta()), lastSynced: new Date().toISOString() });
  return { kept: rows.length, removed: gone.length };
}
