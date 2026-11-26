import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { currentTenantId } from './db';
import { getSupabase } from './supabase';

// Everyday staff actions that must work with no signal: an expense claim (with its receipt photo),
// a leave request, and approving or declining someone's leave or expense claim.
//
// Each action gets an id made on this device and is written to this browser's IndexedDB first,
// receipt photo included. It is then sent, oldest first, as soon as there is a connection. The
// database remembers every id it has applied (hr.sync_expense / sync_leave / sync_decision,
// migration 1017), so a retry never makes a second claim or a second decision.
//
// Clock-ins and field jobs have their own queue in lib/offline.ts; this file never touches it.

export type StaffKind = 'expense' | 'leave' | 'decision';
export type StaffOp = {
  id: string;
  kind: StaffKind;
  tenant: string;
  args: Record<string, any>;
  at: string;
  label: string;
  tries: number;
  photo?: { type: string; ext: string } | null;
};
export type StaffNote = { id: string; label: string; text: string; tone: 'ok' | 'info' | 'error'; at: string };

const DB_NAME = 'getly-staff';
const OPS = 'ops';
const PHOTOS = 'photos';
const NOTES_KEY = 'getly-staff-notes';
export const RECEIPT_BUCKET = 'hr-receipts';

const listeners = new Set<() => void>();
const tell = () => listeners.forEach((listener) => listener());

let opening: Promise<IDBDatabase> | null = null;
const openDb = (): Promise<IDBDatabase> => {
  if (opening) return opening;
  opening = new Promise<IDBDatabase>((resolve, reject) => {
    if (typeof indexedDB === 'undefined') return reject(new Error('This browser can’t keep things offline'));
    const request = indexedDB.open(DB_NAME, 1);
    request.onupgradeneeded = () => {
      const db = request.result;
      if (!db.objectStoreNames.contains(OPS)) db.createObjectStore(OPS, { keyPath: 'id' });
      if (!db.objectStoreNames.contains(PHOTOS)) db.createObjectStore(PHOTOS);
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error || new Error('This browser can’t keep things offline'));
  }).catch((err) => {
    opening = null;
    throw err;
  });
  return opening;
};

const tx = async <T>(stores: string[], mode: IDBTransactionMode, work: (t: IDBTransaction) => IDBRequest<T> | void): Promise<T | undefined> => {
  const db = await openDb();
  return new Promise<T | undefined>((resolve, reject) => {
    const t = db.transaction(stores, mode);
    let result: T | undefined;
    const request = work(t);
    if (request) request.onsuccess = () => { result = request.result; };
    t.oncomplete = () => resolve(result);
    t.onerror = () => reject(t.error || new Error('Saving on this device didn’t work'));
    t.onabort = () => reject(t.error || new Error('Saving on this device didn’t work. The phone may be out of space.'));
  });
};

export async function pendingStaff(): Promise<StaffOp[]> {
  if (typeof window === 'undefined') return [];
  try {
    const all = (await tx<StaffOp[]>([OPS], 'readonly', (t) => t.objectStore(OPS).getAll())) || [];
    return all.sort((a, b) => a.at.localeCompare(b.at));
  } catch {
    return [];
  }
}

const removeOp = async (id: string) => {
  await tx([OPS, PHOTOS], 'readwrite', (t) => {
    t.objectStore(OPS).delete(id);
    t.objectStore(PHOTOS).delete(id);
  });
  tell();
};

export const photoOf = async (id: string): Promise<Blob | null> => {
  try {
    return (await tx<Blob>([PHOTOS], 'readonly', (t) => t.objectStore(PHOTOS).get(id))) || null;
  } catch {
    return null;
  }
};

// What happened to actions sent from offline, so the phone home can show it after the toast is gone
export const staffNotes = (): StaffNote[] => {
  try {
    const value = JSON.parse(window.localStorage.getItem(NOTES_KEY) || '[]');
    return Array.isArray(value) ? value : [];
  } catch {
    return [];
  }
};
const addNote = (note: Omit<StaffNote, 'at'>) => {
  try {
    window.localStorage.setItem(NOTES_KEY, JSON.stringify([{ ...note, at: new Date().toISOString() }, ...staffNotes()].slice(0, 10)));
  } catch {
    // Only a reminder
  }
  tell();
};
export const clearStaffNotes = () => {
  try { window.localStorage.removeItem(NOTES_KEY); } catch { /* nothing kept */ }
  tell();
};

export const newOpId = () => {
  const c = globalThis.crypto;
  if (c && 'randomUUID' in c) return c.randomUUID();
  const bytes = new Uint8Array(16);
  c.getRandomValues(bytes);
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
};

const looksOffline = (message: string) => /failed to fetch|networkerror|network request failed|load failed|fetch failed|timed? ?out|aborted/i.test(message);
class NetworkDown extends Error {}
class Refused extends Error {}

const RECEIPT_TYPES: Record<string, string> = { pdf: 'application/pdf', jpg: 'image/jpeg', png: 'image/png', webp: 'image/webp' };
export const MAX_RECEIPT = 5 * 1024 * 1024;

// Phone photos are often 4 to 12 MB. A receipt only needs to be readable, so it is made smaller here
// (longest side 1600 px, JPEG), which also makes it quick to send on a weak signal.
export async function shrinkPhoto(file: Blob): Promise<{ blob: Blob; type: string; ext: string }> {
  const type = file.type || '';
  if (type === 'application/pdf') return { blob: file, type, ext: 'pdf' };
  if (!type.startsWith('image/')) throw new Error('Add the receipt as a photo or a PDF');
  try {
    const bitmap: any = typeof createImageBitmap === 'function' ? await createImageBitmap(file) : null;
    const source: any = bitmap || await new Promise<HTMLImageElement>((resolve, reject) => {
      const img = new Image();
      img.onload = () => resolve(img);
      img.onerror = () => reject(new Error('That picture couldn’t be read'));
      img.src = URL.createObjectURL(file);
    });
    const w = source.width;
    const h = source.height;
    const scale = Math.min(1, 1600 / Math.max(w, h));
    const canvas = document.createElement('canvas');
    canvas.width = Math.max(1, Math.round(w * scale));
    canvas.height = Math.max(1, Math.round(h * scale));
    canvas.getContext('2d')!.drawImage(source, 0, 0, canvas.width, canvas.height);
    bitmap?.close?.();
    const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/jpeg', 0.8));
    if (blob && blob.size > 0) return { blob, type: 'image/jpeg', ext: 'jpg' };
  } catch {
    // Fall through to the original picture
  }
  const ext = type === 'image/png' ? 'png' : type === 'image/webp' ? 'webp' : 'jpg';
  if (!RECEIPT_TYPES[ext]) throw new Error('Add the receipt as a JPEG, PNG or WebP picture, or a PDF');
  return { blob: file, type: RECEIPT_TYPES[ext], ext };
}

const callDb = async (name: string, params: Record<string, unknown>) => {
  let response;
  try {
    response = await getSupabase().schema('hr').rpc(name, params);
  } catch (err: any) {
    throw new NetworkDown(err?.message || 'offline');
  }
  const { data, error } = response;
  if (error) {
    if (!error.code && looksOffline(error.message || '')) throw new NetworkDown(error.message);
    if (typeof navigator !== 'undefined' && navigator.onLine === false) throw new NetworkDown('offline');
    throw new Refused(error.code === 'P0001' ? error.message : 'That didn’t go through. Please try again.');
  }
  return data;
};

const uploadReceipt = async (op: StaffOp): Promise<string | null> => {
  if (!op.photo) return null;
  const blob = await photoOf(op.id);
  if (!blob) return null;
  // Named after the action's id, so sending again finds the same file instead of adding another
  const path = `${op.tenant}/${op.args.employee_id}/${op.id}-receipt.${op.photo.ext}`;
  let result;
  try {
    result = await getSupabase().storage.from(RECEIPT_BUCKET).upload(path, blob, { upsert: false, contentType: op.photo.type });
  } catch (err: any) {
    throw new NetworkDown(err?.message || 'offline');
  }
  const { error } = result;
  if (error) {
    const message = String(error.message || '');
    if (/already exists|duplicate/i.test(message) || (error as any).statusCode === '409') return path;
    if (looksOffline(message) || (typeof navigator !== 'undefined' && navigator.onLine === false)) throw new NetworkDown(message);
    throw new Refused('The receipt couldn’t be uploaded. Your company may be out of receipt space.');
  }
  return path;
};

async function send(op: StaffOp) {
  if (op.kind === 'expense') {
    const receipt = await uploadReceipt(op);
    return callDb('sync_expense', { p_tenant: op.tenant, p_op: op.id, p_data: { ...op.args, receipt_path: receipt } });
  }
  if (op.kind === 'leave') {
    const a = op.args;
    return callDb('sync_leave', {
      p_tenant: op.tenant, p_op: op.id, p_employee: a.employee_id, p_type: a.leave_type_id, p_start: a.start_date,
      p_end: a.end_date || a.start_date, p_half_day: Boolean(a.half_day), p_reason: a.reason || null
    });
  }
  const a = op.args;
  return callDb('sync_decision', { p_tenant: op.tenant, p_op: op.id, p_kind: a.kind, p_id: a.id, p_status: a.status, p_note: a.note || null });
}

const STATUS_WORD: Record<string, string> = { approved: 'approved', rejected: 'declined', cancelled: 'cancelled', paid: 'paid', void: 'voided', pending: 'left waiting', submitted: 'left waiting' };

const describe = (op: StaffOp, result: any): { text: string; tone: StaffNote['tone'] } => {
  if (op.kind === 'decision' && result?.already) {
    const by = result.by === 'you' ? 'You had already' : `${result.by} had already`;
    return { text: `${by} ${STATUS_WORD[result.status] || result.status} it, so your choice wasn’t needed.`, tone: 'info' };
  }
  if (op.kind === 'expense') return { text: `Sent${result?.claim_number ? ` as claim ${result.claim_number}` : ''}. Your manager gets a note to approve it.`, tone: 'ok' };
  if (op.kind === 'leave') return { text: 'Sent. Your manager gets a note to decide it.', tone: 'ok' };
  return { text: op.args.status === 'approved' ? 'Approved.' : 'Declined.', tone: 'ok' };
};

let flushing: Promise<number> | null = null;

// Sends what is waiting, oldest first, so approvals land in the order they were made.
// Stops at the first sign the network is still down; the rest wait for the next try.
export function flushStaff(): Promise<number> {
  if (flushing) return flushing;
  flushing = (async () => {
    let done = 0;
    const ops = await pendingStaff();
    for (const op of ops) {
      try {
        const result = await send(op);
        await removeOp(op.id);
        done += 1;
        const note = describe(op, result);
        addNote({ id: op.id, label: op.label, ...note });
        if (note.tone === 'info') toast.info(op.label, { detail: note.text });
      } catch (err: any) {
        if (err instanceof NetworkDown) break;
        // It reached the database and was refused, so sending again won't help
        await removeOp(op.id);
        addNote({ id: op.id, label: op.label, text: err.message, tone: 'error' });
        toast.error(`${op.label} didn’t go through`, { detail: err.message });
      }
    }
    if (done) toast.success(done === 1 ? 'Your offline update is saved' : `${done} offline updates are saved`, { detail: 'Everything is up to date again.' });
    return done;
  })().finally(() => {
    flushing = null;
  });
  return flushing;
}

// Keeps the action on this device first, then tries to send it straight away.
// Returns queued: true when it is waiting for a signal; a refusal from the database is thrown as usual.
export async function queueStaff(kind: StaffKind, args: Record<string, any>, label: string, photo?: { blob: Blob; type: string; ext: string } | null):
  Promise<{ queued: boolean; result?: any; id: string }> {
  let tenant = '';
  try {
    tenant = await currentTenantId();
  } catch {
    tenant = '';
  }
  if (!tenant) throw new Error('Open the app once while online to choose your company');
  const op: StaffOp = { id: newOpId(), kind, tenant, args, at: new Date().toISOString(), label, tries: 0, photo: photo ? { type: photo.type, ext: photo.ext } : null };
  await tx([OPS, PHOTOS], 'readwrite', (t) => {
    t.objectStore(OPS).put(op);
    if (photo) t.objectStore(PHOTOS).put(photo.blob, op.id);
  });
  tell();
  askBackgroundSync();
  if (typeof navigator !== 'undefined' && navigator.onLine === false) return { queued: true, id: op.id };
  // Wait for anything older to go first, so the order is kept
  if (flushing) await flushing.catch(() => 0);
  const older = (await pendingStaff()).filter((row) => row.at < op.at);
  if (older.length) {
    flushStaff();
    return { queued: true, id: op.id };
  }
  try {
    const result = await send(op);
    await removeOp(op.id);
    return { queued: false, result, id: op.id };
  } catch (err: any) {
    if (err instanceof NetworkDown) return { queued: true, id: op.id };
    await removeOp(op.id);
    throw new Error(err.message);
  }
}

const askBackgroundSync = async () => {
  try {
    const registration: any = await navigator.serviceWorker?.ready;
    await registration?.sync?.register('getly-offline');
  } catch {
    // Not every browser has background sync; the page also retries when it comes back online
  }
};

let started = false;

// Listens for the connection coming back: the browser's own "online" event, and the service
// worker's "getly-sync" message (the same signal lib/offline.ts listens for).
export function startStaffSync() {
  if (started || typeof window === 'undefined') return;
  started = true;
  const tryNow = () => { if (navigator.onLine !== false) flushStaff(); };
  window.addEventListener('online', tryNow);
  navigator.serviceWorker?.addEventListener?.('message', (event: MessageEvent) => {
    if (event.data?.type === 'getly-sync') tryNow();
  });
  window.setInterval(async () => {
    if (navigator.onLine !== false && (await pendingStaff()).length) flushStaff();
  }, 30000);
  tryNow();
}

export function useStaffQueue() {
  const [online, setOnline] = useState(true);
  const [ops, setOps] = useState<StaffOp[]>([]);
  const [notes, setNotes] = useState<StaffNote[]>([]);
  useEffect(() => {
    let alive = true;
    const update = () => {
      setOnline(navigator.onLine !== false);
      setNotes(staffNotes());
      pendingStaff().then((rows) => { if (alive) setOps(rows); });
    };
    update();
    startStaffSync();
    listeners.add(update);
    window.addEventListener('online', update);
    window.addEventListener('offline', update);
    return () => {
      alive = false;
      listeners.delete(update);
      window.removeEventListener('online', update);
      window.removeEventListener('offline', update);
    };
  }, []);
  return { online, ops, notes, flush: flushStaff };
}

// ---- Copies kept for reading with no signal ----

const COPY = 'getly-staff-copy:';

export const keepCopy = (key: string, value: unknown) => {
  try {
    window.localStorage.setItem(COPY + key, JSON.stringify({ at: Date.now(), value }));
  } catch {
    // Not important if it can't be kept
  }
};

export const readCopy = <T = any>(key: string): { at: number; value: T } | null => {
  try {
    const saved = JSON.parse(window.localStorage.getItem(COPY + key) || 'null');
    return saved && typeof saved === 'object' && 'value' in saved ? saved : null;
  } catch {
    return null;
  }
};

// The last 3 payslips opened stay readable offline. Older ones are dropped, as pay is private.
const SLIPS = 'payslips';
export const keepPayslip = (id: string, slip: any) => {
  const list = (readCopy<{ id: string; slip: any }[]>(SLIPS)?.value || []).filter((row) => row.id !== id);
  keepCopy(SLIPS, [{ id, slip }, ...list].slice(0, 3));
};
export const keptPayslips = (): { id: string; slip: any }[] => readCopy<{ id: string; slip: any }[]>(SLIPS)?.value || [];

export const isOfflineNow = () => typeof navigator !== 'undefined' && navigator.onLine === false;
