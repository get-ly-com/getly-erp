// A small IndexedDB store for everything kept on the device for offline use: the waiting queue of
// changes, till sales, the read cache (jobs, price book, van stock), photos and signatures taken with
// no signal, and changes that clashed with the office. IndexedDB survives reloads and holds far more
// than localStorage. If the browser blocks IndexedDB (some private windows), it falls back to memory,
// so the page still works for this visit.

export type StoreName = 'ops' | 'sales' | 'cache' | 'files' | 'conflicts';

const DB_NAME = 'getly-offline';
const VERSION = 1;
const STORES: StoreName[] = ['ops', 'sales', 'cache', 'files', 'conflicts'];

let opening: Promise<IDBDatabase | null> | null = null;
const memory: Record<string, Map<string, any>> = {};
const mem = (store: StoreName) => (memory[store] ||= new Map());

function open(): Promise<IDBDatabase | null> {
  if (opening) return opening;
  opening = new Promise((resolve) => {
    try {
      if (typeof indexedDB === 'undefined') return resolve(null);
      const req = indexedDB.open(DB_NAME, VERSION);
      req.onupgradeneeded = () => {
        const db = req.result;
        for (const name of STORES) if (!db.objectStoreNames.contains(name)) db.createObjectStore(name, { keyPath: 'id' });
      };
      req.onsuccess = () => {
        const db = req.result;
        // Another tab upgraded the database: let go so it can, and reopen next time
        db.onversionchange = () => { db.close(); opening = null; };
        resolve(db);
      };
      req.onerror = () => resolve(null);
      req.onblocked = () => resolve(null);
    } catch {
      resolve(null);
    }
  });
  return opening;
}

// True when the browser really keeps things in IndexedDB (not just in memory for this visit)
export const idbWorks = () => open().then((db) => !!db);

function run<T>(store: StoreName, mode: IDBTransactionMode, work: (s: IDBObjectStore) => IDBRequest | void): Promise<T> {
  return open().then((db) => new Promise<T>((resolve, reject) => {
    if (!db) return reject(new Error('no-idb'));
    let result: any;
    try {
      const tx = db.transaction(store, mode);
      const req = work(tx.objectStore(store));
      if (req) req.onsuccess = () => { result = req.result; };
      tx.oncomplete = () => resolve(result);
      tx.onerror = () => reject(tx.error);
      tx.onabort = () => reject(tx.error);
    } catch (err) {
      reject(err);
    }
  }));
}

export async function idbAll<T = any>(store: StoreName): Promise<T[]> {
  try {
    return (await run<T[]>(store, 'readonly', (s) => s.getAll())) || [];
  } catch {
    return Array.from(mem(store).values());
  }
}

export async function idbGet<T = any>(store: StoreName, id: string): Promise<T | undefined> {
  try {
    return await run<T>(store, 'readonly', (s) => s.get(id));
  } catch {
    return mem(store).get(id);
  }
}

export async function idbPut<T extends { id: string }>(store: StoreName, value: T): Promise<void> {
  mem(store).set(value.id, value);
  try {
    await run(store, 'readwrite', (s) => s.put(value));
  } catch {
    // Kept in memory for this visit
  }
}

export async function idbDelete(store: StoreName, id: string): Promise<void> {
  mem(store).delete(id);
  try {
    await run(store, 'readwrite', (s) => s.delete(id));
  } catch {
    // Already gone from memory
  }
}

// Ids made on the device, so the server can tell a retry from a new change
export const newId = () => {
  const c = globalThis.crypto;
  if (c && 'randomUUID' in c) return c.randomUUID();
  const bytes = new Uint8Array(16);
  c.getRandomValues(bytes);
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
};

// Reads an old localStorage list once and removes it, so nothing already queued on a phone is lost
export function takeLegacy<T = any>(key: string): T[] {
  try {
    if (typeof window === 'undefined') return [];
    const raw = window.localStorage.getItem(key);
    if (!raw) return [];
    const value = JSON.parse(raw);
    return Array.isArray(value) ? value : [];
  } catch {
    return [];
  }
}

export function dropLegacy(key: string) {
  try {
    window.localStorage.removeItem(key);
  } catch {
    // Blocked storage: nothing to drop
  }
}
