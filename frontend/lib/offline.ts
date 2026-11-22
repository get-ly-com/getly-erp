import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { ApiError } from './api';
import { currentTenantId } from './db';
import { dropLegacy, idbAll, idbDelete, idbGet, idbPut, idbWorks, newId, takeLegacy } from './offlineStore';
import { getSupabase } from './supabase';

// Changes that must work with no signal: clocking in or out, and everything a field technician does
// on a job (on my way, arrived, completed, checklist, notes, time, parts, photos, signature).
// Each change gets an id made on the device and waits here, in IndexedDB, until it is sent.
// The database remembers ids it has applied, so a retry never counts twice.
// Changes are sent oldest first. When the network is still down, the next try waits a little longer
// each time (2 s, 4 s, 8 s … up to 5 minutes). Coming back online, or the service worker saying so,
// tries again at once.
// If the office changed the same thing while the phone was offline, nothing is overwritten:
// the change is kept as a "problem" for the person to decide (keep mine, or keep the office's).

export type OfflineKind = 'clock' | 'job' | 'field';
export type OfflineOp = {
  id: string;
  kind: OfflineKind;
  tenant: string;
  args: Record<string, unknown>;
  at: string;
  label: string;
  tries: number;
  nextAt?: number;
  seq?: number; // keeps changes made in the same millisecond in order
  job?: string; // the field job it belongs to
  file?: string; // a photo or signature waiting in the files store
};

// A change that reached the server and was not applied: refused by a rule, or clashed with the office
export type OfflineProblem = {
  id: string;
  type: 'conflict' | 'refused';
  op: OfflineOp;
  message: string;
  clashes?: any[];
  at: string;
  job?: string;
};

const LEGACY_QUEUE = 'getly-offline-ops';
const CACHE = 'getly-offline-cache:';
const SYNC_KEY = 'getly-offline-last-sync';
const MAX_WAIT = 5 * 60 * 1000;

let queue: OfflineOp[] = [];
let problems: OfflineProblem[] = [];
let loaded: Promise<void> | null = null;
const listeners = new Set<() => void>();
const tell = () => listeners.forEach((listener) => listener());

// Loads the queue from IndexedDB once, and moves anything left in the old localStorage queue across
export function offlineReady(): Promise<void> {
  if (typeof window === 'undefined') return Promise.resolve();
  if (loaded) return loaded;
  loaded = (async () => {
    const stored = await idbAll<OfflineOp>('ops');
    const legacy = takeLegacy<OfflineOp>(LEGACY_QUEUE).filter((op) => op && op.id && !stored.some((row) => row.id === op.id));
    for (const op of legacy) await idbPut('ops', { ...op, tries: op.tries || 0 });
    // Only forget the old copy once IndexedDB really holds it
    if (await idbWorks()) dropLegacy(LEGACY_QUEUE);
    const byId = new Map<string, OfflineOp>();
    for (const op of [...stored, ...legacy, ...queue]) byId.set(op.id, op);
    queue = Array.from(byId.values()).sort(order);
    problems = (await idbAll<OfflineProblem>('conflicts')).sort((a, b) => a.at.localeCompare(b.at));
    tell();
  })();
  return loaded;
}

// Changes made in the same millisecond still keep their order
let seq = 0;
const order = (a: OfflineOp, b: OfflineOp) => a.at.localeCompare(b.at) || (a.seq || 0) - (b.seq || 0);

const addOp = async (op: OfflineOp) => {
  op.seq = ++seq + Date.now() * 1000;
  queue = [...queue, op];
  tell();
  await idbPut('ops', op);
};

const removeOp = async (id: string) => {
  queue = queue.filter((row) => row.id !== id);
  tell();
  await idbDelete('ops', id);
};

const updateOp = async (op: OfflineOp) => {
  queue = queue.map((row) => (row.id === op.id ? op : row));
  await idbPut('ops', op);
};

const addProblem = async (problem: OfflineProblem) => {
  problems = [...problems, problem];
  tell();
  await idbPut('conflicts', problem);
};

export const pendingOps = () => (typeof window === 'undefined' ? [] : queue);
export const offlineProblems = () => problems;

const looksOffline = (message: string) => /failed to fetch|networkerror|network request failed|load failed|fetch failed|timed? ?out|jwt expired/i.test(message);

class NetworkDown extends Error {}

const rpcName = (op: OfflineOp) => (op.kind === 'clock' ? ['marketing', 'sync_clock'] : op.kind === 'job' ? ['marketing', 'sync_job'] : ['field', 'offline_sync']);

// A photo or signature saved on the device goes to storage first, at a path made from the change's id,
// so sending it twice lands on the same file
async function uploadFile(op: OfflineOp) {
  if (!op.file) return;
  const saved = await idbGet<{ id: string; blob: Blob }>('files', op.file);
  if (!saved?.blob) return; // already sent and cleaned up on an earlier try
  const path = String((op.args.p_data as any)?.path || '');
  let response;
  try {
    response = await getSupabase().storage.from('field-photos').upload(path, saved.blob, { contentType: saved.blob.type || undefined, upsert: true });
  } catch (err: any) {
    throw new NetworkDown(err?.message || 'offline');
  }
  const { error } = response;
  if (error) {
    if (/exists|duplicate/i.test(error.message)) return;
    if (looksOffline(error.message) || (typeof navigator !== 'undefined' && navigator.onLine === false)) throw new NetworkDown(error.message);
    throw new ApiError(error.message.includes('row-level') ? 'You can’t add pictures to this job' : 'The picture didn’t upload', 400);
  }
}

async function send(op: OfflineOp) {
  await uploadFile(op);
  const [schema, name] = rpcName(op);
  let response;
  try {
    response = await getSupabase().schema(schema).rpc(name, { p_tenant: op.tenant, p_op: op.id, p_at: op.at, ...op.args });
  } catch (err: any) {
    throw new NetworkDown(err?.message || 'offline');
  }
  const { data, error } = response;
  if (error) {
    if ((!error.code || error.code === 'PGRST301') && looksOffline(error.message || '')) throw new NetworkDown(error.message);
    if (typeof navigator !== 'undefined' && navigator.onLine === false) throw new NetworkDown(error.message);
    throw new ApiError(error.code === 'P0001' ? error.message : 'That didn’t go through. Please try again.', 400);
  }
  if (op.file) await idbDelete('files', op.file);
  return data;
}

const askBackgroundSync = async () => {
  try {
    const registration: any = await navigator.serviceWorker?.ready;
    await registration?.sync?.register('getly-offline');
  } catch {
    // Not every browser has background sync; the page also retries when it comes back online
  }
};

const tenantNow = async () => {
  try {
    return await currentTenantId();
  } catch {
    return '';
  }
};

// Runs the action now, or keeps it for later if there is no connection.
// Business errors ("this job is already completed") are thrown as usual.
export async function runOrQueue(kind: OfflineKind, args: Record<string, unknown>, label: string): Promise<{ queued: boolean; result?: any }> {
  await offlineReady();
  const tenant = await tenantNow();
  if (!tenant) throw new ApiError('Open the app once while online to choose your company', 400);
  const op: OfflineOp = { id: newId(), kind, tenant, args, at: new Date().toISOString(), label, tries: 0 };
  if (kind === 'job' && typeof args.p_job === 'string') op.job = args.p_job;
  // Anything still waiting goes first, so changes land in the order they were made
  if ((typeof navigator !== 'undefined' && navigator.onLine === false) || queue.length) {
    await addOp(op);
    askBackgroundSync();
    if (navigator.onLine !== false) flushOffline();
    return { queued: true };
  }
  try {
    const result = await send(op);
    announce(op, result);
    return { queued: false, result };
  } catch (err) {
    if (err instanceof NetworkDown) {
      await addOp(op);
      askBackgroundSync();
      scheduleRetry(op);
      return { queued: true };
    }
    throw err;
  }
}

// A field technician's change. It is always saved on the device first, then sent straight away if
// there is signal, so the screen looks the same online and offline.
export async function queueField(job: string, action: string, data: Record<string, unknown>, label: string, file?: Blob): Promise<OfflineOp> {
  await offlineReady();
  const tenant = await tenantNow();
  if (!tenant) throw new ApiError('Open the app once while online to choose your company', 400);
  const op: OfflineOp = { id: newId(), kind: 'field', tenant, args: { p_job: job, p_action: action, p_data: data }, at: new Date().toISOString(), label, tries: 0, job };
  if (file) {
    const ext = file.type === 'image/png' ? 'png' : file.type === 'image/webp' ? 'webp' : 'jpg';
    const path = `${tenant}/${job}/${action === 'sign' ? 'signature' : 'photo'}-${op.id}.${ext}`;
    op.args.p_data = { ...data, path };
    op.file = op.id;
    await idbPut('files', { id: op.id, blob: file, job, at: op.at });
  }
  await addOp(op);
  askBackgroundSync();
  if (typeof navigator === 'undefined' || navigator.onLine !== false) flushOffline();
  return op;
}

// Tells the rest of the app a change landed, so screens and the read cache can update
const announce = (op: OfflineOp, result: any) => {
  try {
    window.localStorage.setItem(SYNC_KEY, String(Date.now()));
  } catch {
    // Not important
  }
  window.dispatchEvent(new CustomEvent('getly-offline-synced', { detail: { op, result } }));
};

let timer: ReturnType<typeof setTimeout> | null = null;
const scheduleRetry = (op: OfflineOp) => {
  const wait = Math.min(MAX_WAIT, 2000 * 2 ** Math.min(op.tries, 10));
  op.nextAt = Date.now() + wait;
  updateOp(op);
  if (timer) clearTimeout(timer);
  timer = setTimeout(() => { timer = null; flushOffline(); }, wait);
};

let flushing: Promise<number> | null = null;

// Sends what is waiting, oldest first. Stops at the first sign the network is still down.
// force: try now even if the last try asked to wait (the connection just came back).
export function flushOffline(force = false): Promise<number> {
  if (flushing) return flushing;
  flushing = (async () => {
    await offlineReady();
    let done = 0;
    let refused = 0;
    let clashed = 0;
    for (const op of [...queue]) {
      if (!queue.some((row) => row.id === op.id)) continue;
      if (!force && op.nextAt && op.nextAt > Date.now()) break;
      try {
        const result = await send(op);
        await removeOp(op.id);
        if (result?.conflict) {
          clashed += 1;
          await addProblem({ id: op.id, type: 'conflict', op, message: clashMessage(result.clashes || []), clashes: result.clashes || [], at: new Date().toISOString(), job: op.job });
        } else {
          done += 1;
        }
        announce(op, result);
      } catch (err: any) {
        if (err instanceof NetworkDown) {
          scheduleRetry({ ...op, tries: op.tries + 1 });
          break;
        }
        // It reached the server and was refused, so trying again won't help. Keep it where the person can see why.
        refused += 1;
        await removeOp(op.id);
        await addProblem({ id: op.id, type: 'refused', op, message: err.message || 'It was refused', at: new Date().toISOString(), job: op.job });
        announce(op, null);
      }
    }
    if (done) toast.success(done === 1 ? 'Your offline update is saved' : `${done} offline updates are saved`, { detail: 'Everything is up to date again.' });
    if (clashed) toast.error(clashed === 1 ? 'One change clashed with the office' : `${clashed} changes clashed with the office`, { detail: 'Nothing was overwritten. Open it to choose which to keep.' });
    if (refused) toast.error(refused === 1 ? 'One offline change didn’t go through' : `${refused} offline changes didn’t go through`, { detail: 'See the reason on the screen.' });
    return done;
  })().finally(() => {
    flushing = null;
  });
  return flushing;
}

const WHAT: Record<string, string> = {
  work_summary: 'What was done', internal_notes: 'Notes for the team', labour_minutes: 'Time spent', checklist: 'Checklist', signature: 'Signature', status: 'Job status', technician: 'Technician'
};
const shown = (value: any) => (value === null || value === undefined || value === '' ? 'empty' : value === true ? 'ticked' : value === false ? 'not ticked' : `“${String(value).slice(0, 120)}”`);

export const clashMessage = (clashes: any[]) => clashes.map((row) => row.message
  || (row.what === 'checklist' ? `“${row.label}”: the office has it ${shown(row.office)}, you had it ${shown(row.mine)}`
    : `${WHAT[row.what] || row.what}: the office wrote ${shown(row.office)}, you wrote ${shown(row.mine)}`)).join('. ');

// Keep the phone's version: send it again, this time allowed to replace the office's change
export async function keepMine(problemId: string) {
  const problem = problems.find((row) => row.id === problemId);
  if (!problem) return;
  const op = problem.op;
  const data = { ...(op.args.p_data as any || {}), force: true };
  const again: OfflineOp = { ...op, id: newId(), args: { ...op.args, p_data: data }, tries: 0, nextAt: undefined, at: new Date().toISOString(), file: undefined };
  await dismissProblem(problemId);
  await addOp(again);
  flushOffline(true);
}

// Keep the office's version (or accept a refusal): the phone's change is dropped
export async function dismissProblem(problemId: string) {
  const problem = problems.find((row) => row.id === problemId);
  problems = problems.filter((row) => row.id !== problemId);
  tell();
  await idbDelete('conflicts', problemId);
  if (problem?.op.file) await idbDelete('files', problem.op.file);
}

// Removes one waiting change before it is sent
export async function dropPending(opId: string) {
  const op = queue.find((row) => row.id === opId);
  await removeOp(opId);
  if (op?.file) await idbDelete('files', op.file);
}

export const lastSynced = () => {
  try {
    return Number(window.localStorage.getItem(SYNC_KEY)) || null;
  } catch {
    return null;
  }
};

let started = false;

export function startOfflineSync() {
  if (started || typeof window === 'undefined') return;
  started = true;
  offlineReady().then(() => { if (navigator.onLine && queue.length) flushOffline(true); });
  window.addEventListener('online', () => { flushOffline(true); });
  navigator.serviceWorker?.addEventListener?.('message', (event: MessageEvent) => {
    if (event.data?.type === 'getly-sync') flushOffline(true);
  });
  // Inside the Get-ly phone app, the phone itself says when the signal is back
  if ((window as any).Capacitor) {
    import('./native').then((m) => m.onNetworkChange((status) => { if (status.connected) flushOffline(true); })).catch(() => undefined);
  }
  window.setInterval(() => {
    if (navigator.onLine && queue.length) flushOffline();
  }, 30000);
}

export function useOffline() {
  const [online, setOnline] = useState(true);
  const [pending, setPending] = useState<OfflineOp[]>([]);
  const [issues, setIssues] = useState<OfflineProblem[]>([]);
  useEffect(() => {
    const update = () => {
      setOnline(navigator.onLine !== false);
      setPending(queue);
      setIssues(problems);
    };
    update();
    offlineReady().then(update);
    listeners.add(update);
    window.addEventListener('online', update);
    window.addEventListener('offline', update);
    return () => {
      listeners.delete(update);
      window.removeEventListener('online', update);
      window.removeEventListener('offline', update);
    };
  }, []);
  return { online, pending, problems: issues, flush: () => flushOffline(true) };
}

// The last copy of a screen's data, so it still opens with no signal (small screens like attendance)
export const remember = (key: string, value: unknown) => {
  try {
    window.localStorage.setItem(CACHE + key, JSON.stringify({ at: Date.now(), value }));
  } catch {
    // Not important if it can't be kept
  }
};

export const recall = <T = any>(key: string): { at: number; value: T } | null => {
  try {
    const saved = JSON.parse(window.localStorage.getItem(CACHE + key) || 'null');
    return saved && typeof saved === 'object' && 'value' in saved ? saved : null;
  } catch {
    return null;
  }
};

export const isOffline = () => typeof navigator !== 'undefined' && navigator.onLine === false;
