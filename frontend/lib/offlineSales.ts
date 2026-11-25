import { currentTenantId, rpc } from './db';
import { idbAll, idbDelete, idbPut, idbWorks } from './offlineStore';

// Register sales that must not be lost when the internet drops. Each sale gets an id made on this
// device. If it can't be sent it waits here, in this browser's IndexedDB, and is sent again when the
// connection is back. commerce.register_sale_once remembers every id it has applied, so a sale
// that did reach the server before the connection dropped is never rung up twice.
// The functions stay synchronous for the till: a copy of the list is kept in memory and written to
// IndexedDB behind it. Sales queued by older versions in localStorage are moved across once.

export type QueuedSale = { id: string; tenant: string; data: Record<string, unknown>; at: string; total: number; tries: number; problem?: string };

const KEY = 'getly.offline-sales.v1';
const DATA_KEY = 'getly.register-data.v1';

let rows: QueuedSale[] | null = null;
let idbOk = false;
let hydrating: Promise<void> | null = null;
const removed = new Set<string>();

const readLegacy = (): QueuedSale[] => {
  try {
    const value = JSON.parse(localStorage.getItem(KEY) || '[]');
    return Array.isArray(value) ? value : [];
  } catch {
    return [];
  }
};

const changed = () => {
  if (typeof window !== 'undefined') window.dispatchEvent(new Event('getly-offline-sales'));
};

// Joins what IndexedDB holds with anything in memory or the old localStorage list
function hydrate(): Promise<void> {
  if (hydrating) return hydrating;
  hydrating = (async () => {
    const stored = await idbAll<QueuedSale>('sales');
    const byId = new Map<string, QueuedSale>();
    for (const row of [...stored, ...readLegacy(), ...(rows || [])]) if (row?.id && !removed.has(row.id)) byId.set(row.id, row);
    rows = Array.from(byId.values()).sort((a, b) => a.at.localeCompare(b.at));
    idbOk = await idbWorks();
    for (const row of rows) await idbPut('sales', row);
    if (idbOk) {
      try { localStorage.removeItem(KEY); } catch { /* blocked storage */ }
    }
    changed();
  })();
  return hydrating;
}

const read = (): QueuedSale[] => {
  if (typeof window === 'undefined') return [];
  if (rows === null) {
    rows = readLegacy();
    hydrate();
  }
  return rows;
};

const write = (next: QueuedSale[]) => {
  const before = read();
  rows = next;
  const keep = new Set(next.map((row) => row.id));
  for (const row of before) if (!keep.has(row.id)) { removed.add(row.id); idbDelete('sales', row.id); }
  for (const row of next) idbPut('sales', row);
  // Until IndexedDB is known to work, keep a copy in localStorage too, so nothing is lost on a reload
  if (!idbOk) {
    try { localStorage.setItem(KEY, JSON.stringify(next)); } catch { /* storage full or blocked */ }
  }
  changed();
};

export const newSaleId = () => {
  const bytes = new Uint8Array(12);
  crypto.getRandomValues(bytes);
  return `s${Date.now().toString(36)}${Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('')}`.slice(0, 40);
};

// True when the failure was the network, not a rule the database refused
export const isNetworkError = (err: any) =>
  (typeof navigator !== 'undefined' && navigator.onLine === false) || /failed to fetch|networkerror|load failed|network request failed|fetch failed/i.test(String(err?.message || err));

export const queuedSales = (tenant?: string) => read().filter((row) => !tenant || row.tenant === tenant);

export const queueSale = (sale: Omit<QueuedSale, 'tries'>) => write([...read(), { ...sale, tries: 0 }]);

// The last register data (items, prices, settings, open shift), so the till still opens offline
export const cacheRegister = (tenant: string, data: unknown) => {
  try { localStorage.setItem(`${DATA_KEY}:${tenant}`, JSON.stringify(data)); } catch { /* ignore */ }
};
export const cachedRegister = (tenant: string) => {
  try { return JSON.parse(localStorage.getItem(`${DATA_KEY}:${tenant}`) || 'null'); } catch { return null; }
};

let flushing = false;

// Sends what is waiting, oldest first. Stops at the first network failure; a sale the database
// refuses (the till was closed, an item was deleted) stays in the list with the reason, for a person to look at.
export async function flushSales(): Promise<{ sent: number; left: number }> {
  read();
  await hydrate();
  if (flushing) return { sent: 0, left: read().length };
  flushing = true;
  let sent = 0;
  try {
    const tenant = await currentTenantId().catch(() => '');
    for (const sale of read().filter((row) => row.tenant === tenant)) {
      try {
        await rpc('commerce', 'restaurant_sale_once', { p_client_id: sale.id, p_data: sale.data, p_rung_at: sale.at });
        write(read().filter((row) => row.id !== sale.id));
        sent += 1;
      } catch (err: any) {
        if (isNetworkError(err)) break;
        write(read().map((row) => (row.id === sale.id ? { ...row, tries: row.tries + 1, problem: err.message } : row)));
      }
    }
  } finally {
    flushing = false;
  }
  return { sent, left: read().length };
}

export const dropSale = (id: string) => write(read().filter((row) => row.id !== id));
