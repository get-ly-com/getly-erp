// Stock counts on a phone, with or without signal.
// The count (items, barcodes, what is expected) is kept on the phone, and every tally made here is
// saved on the phone first, then sent with inventory.count_sync. Each tally has an id made on the
// phone, so sending it twice never counts twice. Uses the shared IndexedDB store (lib/offlineStore).

import { savedCompanyId } from './api';
import { idbAll, idbGet, idbPut, newId } from './offlineStore';
import { getSupabase } from './supabase';

export type PackItem = {
  id: string; name: string; sku: string; unit: string | null; barcode: string | null; barcodes: string[];
  on_sheet: boolean; expected: number | null; counted: number | null; recount: boolean; recount_at: string | null;
};
export type CountPack = {
  id: string; number: number; status: string; blind: boolean; hidden: boolean; manager: boolean;
  sections: string[]; note: string | null; location: { id: string; name: string }; category: string | null;
  at: string; items: PackItem[];
};
// One phone's tally for one item (or unknown barcode) in one section
export type Tally = {
  id: string; key: string; item_id: string | null; barcode: string | null; link?: boolean; section: string;
  counted: number; started_at: string; counted_at: string; version: number; sent: number; problem?: string;
};
type Saved = { id: string; tenant: string; pack: CountPack; saved_at: number };
type Tallies = { id: string; tallies: Tally[] };

const packKey = (count: string) => `stockcount:pack:${count}`;
const talliesKey = (count: string) => `stockcount:tallies:${count}`;

export const tallyKey = (itemId: string | null, barcode: string | null, section: string) =>
  `${itemId || `code:${barcode}`}|${section || ''}`;

export function deviceName(): string {
  try {
    let id = window.localStorage.getItem('getly-device-id');
    if (!id) { id = newId(); window.localStorage.setItem('getly-device-id', id); }
    return `${navigator.userAgent.includes('Mobile') ? 'phone' : 'device'} ${id.slice(0, 8)}`;
  } catch {
    return 'device';
  }
}

export async function tenantForCount(): Promise<string> {
  const saved = savedCompanyId();
  if (saved) return saved;
  throw new Error('Open the company once with signal first');
}

const inventoryRpc = async <T = any>(name: string, args: Record<string, unknown>): Promise<T> => {
  const { data, error } = await getSupabase().schema('inventory').rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work');
  return data as T;
};

// Gets the count from the server and keeps it on the phone
export async function refreshPack(tenant: string, count: string): Promise<CountPack> {
  const pack = await inventoryRpc<CountPack>('count_pack', { p_tenant: tenant, p_count: count });
  await idbPut<Saved>('cache', { id: packKey(count), tenant, pack, saved_at: Date.now() });
  return pack;
}

export async function savedPack(count: string): Promise<Saved | undefined> {
  return idbGet<Saved>('cache', packKey(count));
}

// Counts kept on this phone, newest first (for the list when there is no signal)
export async function savedPacks(): Promise<Saved[]> {
  const rows = await idbAll<any>('cache');
  return rows.filter((row) => typeof row.id === 'string' && row.id.startsWith('stockcount:pack:'))
    .sort((a, b) => b.saved_at - a.saved_at);
}

export async function loadTallies(count: string): Promise<Tally[]> {
  return (await idbGet<Tallies>('cache', talliesKey(count)))?.tallies || [];
}

async function storeTallies(count: string, tallies: Tally[]) {
  await idbPut<Tallies>('cache', { id: talliesKey(count), tallies });
}

// Changes to tallies run one after another, so quick scans never overwrite each other
let chain: Promise<unknown> = Promise.resolve();
const serial = <T>(work: () => Promise<T>): Promise<T> => {
  const run = chain.then(work, work);
  chain = run.catch(() => undefined);
  return run;
};

type TallyItem = { id: string | null; barcode: string | null; recount_at?: string | null; link?: boolean };

// Updates this phone's own tally for an item (or unknown barcode) in a section. `next` gets what
// that tally holds now and what the phone's other live tallies for it in this section hold, and
// returns the new value. A recount ordered after a tally began starts a fresh tally.
function updateTally(count: string, item: TallyItem, section: string, next: (own: number, others: number) => number): Promise<Tally[]> {
  return serial(async () => {
    const tallies = await loadTallies(count);
    const key = tallyKey(item.id, item.id ? null : item.barcode, section);
    const now = new Date().toISOString();
    const mine = (t: Tally) => (item.id ? t.item_id === item.id : !t.item_id && t.barcode === item.barcode) && t.section === section && live(t, item.recount_at);
    let tally = tallies.find((row) => row.key === key);
    if (tally && !live(tally, item.recount_at)) {
      tallies.splice(tallies.indexOf(tally), 1);
      tally = undefined;
    }
    const own = tally?.counted || 0;
    const others = tallies.filter((t) => mine(t) && t !== tally).reduce((n, t) => n + t.counted, 0);
    if (!tally) {
      tally = { id: newId(), key, item_id: item.id, barcode: item.barcode, section, counted: 0, started_at: now, counted_at: now, version: 0, sent: 0 };
      tallies.push(tally);
    }
    // The barcode is linked to the item on the server when this tally is sent
    if (item.link && item.id && item.barcode) { tally.link = true; tally.barcode = item.barcode; }
    tally.counted = Math.max(0, Math.min(999999999, Math.round(next(own, others))));
    tally.counted_at = now;
    tally.version += 1;
    delete tally.problem;
    await storeTallies(count, tallies);
    return tallies;
  });
}

// One more (or less) of the item in this section
export const addToTally = (count: string, item: TallyItem, section: string, delta: number) =>
  updateTally(count, item, section, (own, others) => own + Math.max(delta, -own));

// Sets how many of the item this phone counted in this section in total
export const setSectionTotal = (count: string, item: TallyItem, section: string, total: number) =>
  updateTally(count, item, section, (_own, others) => Math.max(0, total - others));

// Turns an unknown barcode's tally into a tally for the chosen item; the barcode is linked when sent
export function linkTally(count: string, barcode: string, itemId: string): Promise<Tally[]> {
  return serial(async () => {
  const tallies = await loadTallies(count);
  for (const row of tallies) {
    if (!row.item_id && row.barcode === barcode) {
      row.item_id = itemId;
      row.link = true;
      row.key = `${itemId}|code:${barcode}|${row.section}`;
      row.version += 1;
    }
  }
  await storeTallies(count, tallies);
  return tallies;
  });
}

// A tally started before a recount was asked for no longer counts
export const live = (t: Tally, recountAt: string | null | undefined) => !recountAt || t.started_at >= recountAt;

export const unsent = (tallies: Tally[]) => tallies.filter((row) => row.version > row.sent && !row.problem);

// Sends tallies not yet on the server. Returns how many were sent.
let sending: Promise<number> | null = null;
export function sendTallies(tenant: string, count: string): Promise<number> {
  if (sending) return sending;
  sending = (async () => {
    try {
      const tallies = await loadTallies(count);
      const waiting = unsent(tallies);
      if (!waiting.length) return 0;
      const sentAt = new Date().toISOString();
      const versions = new Map(waiting.map((row) => [row.id, row.version]));
      const result = await inventoryRpc<{ saved: number; problems: { id: string; error: string }[] }>('count_sync', {
        p_tenant: tenant,
        p_count: count,
        p_entries: waiting.map((row) => ({
          id: row.id, item_id: row.item_id, barcode: row.barcode, link: !!row.link, section: row.section || null,
          counted: row.counted, started_at: row.started_at, counted_at: row.counted_at, sent_at: sentAt, device: deviceName()
        }))
      });
      // Changes made while sending stay waiting
      const latest = await loadTallies(count);
      const problems = new Map((result.problems || []).map((row) => [row.id, row.error]));
      for (const row of latest) {
        if (!versions.has(row.id)) continue;
        if (problems.has(row.id)) row.problem = problems.get(row.id);
        else row.sent = Math.max(row.sent, versions.get(row.id)!);
      }
      await storeTallies(count, latest);
      return waiting.length - problems.size;
    } finally {
      sending = null;
    }
  })();
  return sending;
}

export const countRpc = inventoryRpc;
