// For Next API routes (server only): call database functions as the signed-in person, so every
// membership and role check in the database applies exactly as it does in the browser.
import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient, SupabaseClient } from '@supabase/supabase-js';
import { createHash } from 'crypto';
import { anyServiceKey } from '@/lib/serverKeys';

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

// For routes that only ask for a sign-in and cost money or reach other sites: not for temporary access links (migration 8810)
export const noGuests = (token: string) => {
  let guest = false;
  try { guest = Boolean(JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString()).app_metadata?.temp_access); } catch { /* not a token: refused later */ }
  if (guest) throw new RouteError('Your temporary access doesn’t include this', 403);
};

export function userClient(token: string): SupabaseClient {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) throw new RouteError('ErpJoy isn’t set up on this server yet', 503);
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

// The caller's address as our own proxy saw it. The first x-forwarded-for entry is whatever the
// caller sent, so only the proxy's own headers or the last entry are trusted.
export const clientIp = (req: NextApiRequest) => {
  const one = (v: string | string[] | undefined) => String(Array.isArray(v) ? v[0] : v || '').trim();
  const forwarded = one(req.headers['x-forwarded-for']).split(',').map((s) => s.trim()).filter(Boolean);
  return one(req.headers['x-real-ip']) || one(req.headers['x-vercel-forwarded-for']).split(',')[0].trim()
    || forwarded[forwarded.length - 1] || req.socket?.remoteAddress || '';
};

// A short fingerprint of a token or key, safe to use in a rate limit bucket name
export const shortHash = (value: string) => createHash('sha256').update(value).digest('hex').slice(0, 16);

// The same limit shared by every server instance, counted in the database (public.srv_rate_hit).
// If the database can't be asked, the per-instance limit above still applies.
export async function limitShared(bucket: string, max: number, seconds: number) {
  let allowed: boolean | null = null;
  try {
    const { data, error } = await userClient('').rpc('srv_rate_hit', { p_key: anyServiceKey(), p_bucket: bucket.slice(0, 200), p_max: max, p_seconds: seconds });
    if (!error && typeof data === 'boolean') allowed = data;
  } catch { /* fall back below */ }
  if (allowed === null) return limit(bucket, Math.max(1, Math.ceil((max * 60) / seconds)));
  if (!allowed) throw new RouteError('That’s a lot of requests in a short time. Try again shortly.', 429);
}

// For public routes that answer on their own: counts one hit per caller address and answers 429
// when over the limit. Returns true when the route should stop.
export async function overLimit(req: NextApiRequest, res: NextApiResponse, bucket: string, max: number, seconds = 60) {
  try { await limitShared(`${bucket}:${clientIp(req) || 'unknown'}`, max, seconds); return false; }
  catch (err: any) { res.status(429).json({ error: err?.message || 'Too many requests. Try again shortly.' }); return true; }
}

// Where the browser should come back to after an outside sign-in
export const appOrigin = (req: NextApiRequest) => {
  const fixed = process.env.APP_ORIGIN;
  if (fixed) return fixed.replace(/\/+$/, '');
  const host = String(req.headers['x-forwarded-host'] || req.headers.host || '');
  const proto = String(req.headers['x-forwarded-proto'] || (host.startsWith('localhost') ? 'http' : 'https'));
  return `${proto}://${host}`;
};
