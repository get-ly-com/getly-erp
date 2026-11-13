// For Next API routes (server only): call database functions as the signed-in person, so every
// membership and role check in the database applies exactly as it does in the browser.
import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient, SupabaseClient } from '@supabase/supabase-js';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export class RouteError extends Error {
  status: number;
  constructor(message: string, status = 400) { super(message); this.status = status; }
}

export const tokenOf = (req: NextApiRequest) => {
  const header = String(req.headers.authorization || '');
  return header.startsWith('Bearer ') ? header.slice(7).trim() : '';
};

// The user id inside the token, for rate limits only (the database checks the token itself)
export const subOf = (token: string) => {
  try { return JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString()).sub || ''; } catch { return ''; }
};

export function userClient(token: string): SupabaseClient {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) throw new RouteError('Get-ly isn’t set up on this server yet', 503);
  return createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: token ? { Authorization: `Bearer ${token}` } : {} }
  });
}

export async function call<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('planning').rpc(name, args);
  if (error) {
    const status = error.code === 'P0001' ? (/^not found$/i.test(error.message) ? 404 : 400) : error.code === '42501' ? 403 : 400;
    throw new RouteError(error.message || 'That didn’t work', status);
  }
  return data as T;
}

// Signed-in request with a company: returns the client and the tenant id
export function signedIn(req: NextApiRequest) {
  const token = tokenOf(req);
  if (!token) throw new RouteError('Sign in first', 401);
  const tenant = String((req.body && req.body.tenant) || req.query.tenant || '');
  if (!UUID.test(tenant)) throw new RouteError('Choose a company first', 400);
  return { token, tenant, db: userClient(token) };
}

export function sendError(res: NextApiResponse, err: any) {
  const status = err instanceof RouteError ? err.status : 500;
  if (status >= 500) console.error('Intelligence route failed:', err?.message || err);
  res.status(status).json({ error: status >= 500 && !(err instanceof RouteError) ? 'Something went wrong. Please try again.' : err.message });
}

// A small per-person limit, per server instance
const hits = new Map<string, number[]>();
export function limit(key: string, perMinute: number) {
  const now = Date.now();
  const list = (hits.get(key) || []).filter((t) => now - t < 60000);
  if (list.length >= perMinute) throw new RouteError('That’s a lot of questions in a minute. Try again shortly.', 429);
  list.push(now);
  hits.set(key, list);
  if (hits.size > 5000) hits.clear();
}

// Where the browser should come back to after an outside sign-in
export const appOrigin = (req: NextApiRequest) => {
  const fixed = process.env.APP_ORIGIN;
  if (fixed) return fixed.replace(/\/+$/, '');
  const host = String(req.headers['x-forwarded-host'] || req.headers.host || '');
  const proto = String(req.headers['x-forwarded-proto'] || (host.startsWith('localhost') ? 'http' : 'https'));
  return `${proto}://${host}`;
};
