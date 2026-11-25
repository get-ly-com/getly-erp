import { createClient, SupabaseClient } from '@supabase/supabase-js';

let client: SupabaseClient | undefined;

// Created on first use, because pages are also rendered at build time
export const getSupabase = () => {
  if (!client) {
    client = createClient(
      process.env.NEXT_PUBLIC_SUPABASE_URL as string,
      process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY as string
    );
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
