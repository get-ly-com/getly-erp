import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { ApiError } from './api';
import { currentTenantId } from './db';
import { getSupabase } from './supabase';

// Actions that must work with no signal: clocking in or out, and a field technician's
// "on my way", "arrived" and "completed". Each gets an id made on the device. If the network
// is down it waits here (in this browser's storage) and is sent when the connection is back.
// The database remembers ids it has applied, so a retry never counts twice.

export type OfflineKind = 'clock' | 'job';
export type OfflineOp = {
  id: string;
  kind: OfflineKind;
  tenant: string;
  args: Record<string, unknown>;
  at: string;
  label: string;
  tries: number;
};

const QUEUE = 'getly-offline-ops';
const CACHE = 'getly-offline-cache:';
const listeners = new Set<() => void>();
const tell = () => listeners.forEach((listener) => listener());

const readQueue = (): OfflineOp[] => {
  try {
    const value = JSON.parse(window.localStorage.getItem(QUEUE) || '[]');
    return Array.isArray(value) ? value : [];
  } catch {
    return [];
  }
};

const writeQueue = (ops: OfflineOp[]) => {
  try {
    window.localStorage.setItem(QUEUE, JSON.stringify(ops.slice(-200)));
  } catch {
    // Storage full or blocked: the action still ran or failed in the open
  }
  tell();
};

export const pendingOps = () => (typeof window === 'undefined' ? [] : readQueue());

const newId = () => {
  const c = globalThis.crypto;
  if (c && 'randomUUID' in c) return c.randomUUID();
  const bytes = new Uint8Array(16);
  c.getRandomValues(bytes);
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
};

const looksOffline = (message: string) => /failed to fetch|networkerror|network request failed|load failed|fetch failed|timed? ?out/i.test(message);

class NetworkDown extends Error {}

async function send(op: OfflineOp) {
  const name = op.kind === 'clock' ? 'sync_clock' : 'sync_job';
  let response;
  try {
    response = await getSupabase().schema('marketing').rpc(name, { p_tenant: op.tenant, p_op: op.id, p_at: op.at, ...op.args });
  } catch (err: any) {
    throw new NetworkDown(err?.message || 'offline');
  }
  const { data, error } = response;
  if (error) {
    if (!error.code && looksOffline(error.message || '')) throw new NetworkDown(error.message);
    throw new ApiError(error.code === 'P0001' ? error.message : 'That didn’t go through. Please try again.', 400);
  }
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

// Runs the action now, or keeps it for later if there is no connection.
// Business errors ("this job is already completed") are thrown as usual.
export async function runOrQueue(kind: OfflineKind, args: Record<string, unknown>, label: string): Promise<{ queued: boolean; result?: any }> {
  let tenant = '';
  try {
    tenant = await currentTenantId();
  } catch {
    tenant = '';
  }
  if (!tenant) throw new ApiError('Open the app once while online to choose your company', 400);
  const op: OfflineOp = { id: newId(), kind, tenant, args, at: new Date().toISOString(), label, tries: 0 };
  if (typeof navigator !== 'undefined' && navigator.onLine === false) {
    writeQueue([...readQueue(), op]);
    askBackgroundSync();
    return { queued: true };
  }
  try {
    return { queued: false, result: await send(op) };
  } catch (err) {
    if (err instanceof NetworkDown) {
      writeQueue([...readQueue(), op]);
      askBackgroundSync();
      return { queued: true };
    }
    throw err;
  }
}

let flushing: Promise<number> | null = null;

// Sends what is waiting, oldest first. Stops at the first sign the network is still down.
export function flushOffline(): Promise<number> {
  if (flushing) return flushing;
  flushing = (async () => {
    let done = 0;
    for (const op of readQueue()) {
      try {
        await send(op);
        done += 1;
        writeQueue(readQueue().filter((row) => row.id !== op.id));
      } catch (err: any) {
        if (err instanceof NetworkDown) break;
        // It reached the server and was refused, so trying again won't help
        writeQueue(readQueue().filter((row) => row.id !== op.id));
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

let started = false;

export function startOfflineSync() {
  if (started || typeof window === 'undefined') return;
  started = true;
  window.addEventListener('online', () => { flushOffline(); });
  navigator.serviceWorker?.addEventListener?.('message', (event: MessageEvent) => {
    if (event.data?.type === 'getly-sync') flushOffline();
  });
  window.setInterval(() => {
    if (navigator.onLine && readQueue().length) flushOffline();
  }, 30000);
  if (navigator.onLine && readQueue().length) flushOffline();
}

export function useOffline() {
  const [online, setOnline] = useState(true);
  const [pending, setPending] = useState<OfflineOp[]>([]);
  useEffect(() => {
    const update = () => {
      setOnline(navigator.onLine !== false);
      setPending(readQueue());
    };
    update();
    listeners.add(update);
    window.addEventListener('online', update);
    window.addEventListener('offline', update);
    return () => {
      listeners.delete(update);
      window.removeEventListener('online', update);
      window.removeEventListener('offline', update);
    };
  }, []);
  return { online, pending, flush: flushOffline };
}

// The last copy of a screen's data, so it still opens with no signal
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
