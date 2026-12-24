import { createClient, SupabaseClient } from '@supabase/supabase-js';
import { keepDownloadNames } from './downloadNames';
import { guardGuestFiles } from './guestFiles';

let client: SupabaseClient | undefined;

const DEVICE_KEY = 'erpjoy-device-id';

// A random id this browser keeps for itself, sent with every database call so the
// company's "second code on a new device" rule (migration 8621) can recognise it.
// Only a hash is stored on the server. Not a fingerprint: clearing site data makes a new one.
export const deviceId = (): string | undefined => {
  if (typeof window === 'undefined') return undefined;
  try {
    let id = window.localStorage.getItem(DEVICE_KEY);
    if (!id || !/^[a-f0-9]{32}$/.test(id)) {
      const bytes = new Uint8Array(16);
      window.crypto.getRandomValues(bytes);
      id = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
      window.localStorage.setItem(DEVICE_KEY, id);
    }
    return id;
  } catch {
    return undefined;   // storage blocked: treated as a new device
  }
};

// Created on first use, because pages are also rendered at build time
export const getSupabase = () => {
  if (!client) {
    client = createClient(
      process.env.NEXT_PUBLIC_SUPABASE_URL as string,
      process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY as string,
      (() => {
        const id = deviceId();
        return id ? { global: { headers: { 'x-erpjoy-device': id } } } : undefined;
      })()
    );
    keepDownloadNames(client);
    if (typeof window !== 'undefined') guardGuestFiles(client);
  }
  return client;
};

// Kept for older imports. It connects on first use, not on import, so code (and tests) that only
// load this file never need the Supabase URL.
export const supabase = new Proxy({} as SupabaseClient, {
  get(_target, prop) {
    const c = getSupabase();
    const v = (c as any)[prop];
    return typeof v === 'function' ? v.bind(c) : v;
  },
});
