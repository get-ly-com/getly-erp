// Server only: shared pieces for the social API routes. The planning.social_srv_* functions need
// the automations server key (lib/serverKeys), so the browser can never reach the tokens they return.
import type { NextApiRequest } from 'next';
import { createClient } from '@supabase/supabase-js';
import { NetError } from './socialNetworks';
import { type AnyConn, refreshIfNeeded } from './socialDispatch';
import { sameSecret, serverKey } from './waServer';
import { wakeKey } from './serverKeys';

export function srvClient() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  const key = serverKey('automations');
  if (!url || !anon || !key) return null;
  const db = createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } }).schema('planning');
  return async <T = any>(name: string, args: Record<string, unknown>): Promise<T> => {
    const { data, error } = await db.rpc(name, { p_key: key, ...args });
    if (error) throw new Error(error.message || 'The database said no');
    return data as T;
  };
}
export type Srv = NonNullable<ReturnType<typeof srvClient>>;

// pg_cron (X-Einvoice-Key) or Vercel cron (CRON_SECRET)
export function fromScheduler(req: NextApiRequest) {
  const key = wakeKey();
  const given = String(req.headers['x-einvoice-key'] || '');
  const cron = process.env.CRON_SECRET && sameSecret(String(req.headers.authorization || ''), `Bearer ${process.env.CRON_SECRET}`);
  return Boolean((key && given && sameSecret(given, key)) || cron);
}

// Refreshes the sign-in when it is about to run out and saves the new tokens.
// Throws NetError (reconnect) when the account has to be connected again.
export async function freshConn<T extends AnyConn & { account: string }>(srv: Srv, c: T): Promise<T> {
  try {
    const next = await refreshIfNeeded(c);
    if (!next) return c;
    await srv('social_srv_tokens', { p_account: c.account, p_tokens: next.tokens, p_expires_at: next.expires_at });
    return { ...c, tokens: next.tokens, expires_at: next.expires_at };
  } catch (err) {
    if (err instanceof NetError && err.reconnect) await srv('social_srv_reconnect', { p_account: c.account, p_error: err.message }).catch(() => undefined);
    throw err;
  }
}
