import type { NextApiRequest, NextApiResponse } from 'next';

// Server side only: calls a public database function in the marketing schema with the anon key.
// Every function reached this way checks its own token, link or secret, so the key gives nothing
// away on its own. Used by the email tracking, portal and push API routes.

const BASE = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
const KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';

export type RpcResult<T> = { ok: boolean; status: number; data: T; error: string; code?: string };

export async function serverRpc<T = any>(name: string, args: Record<string, unknown>): Promise<RpcResult<T>> {
  if (!BASE || !KEY) return { ok: false, status: 503, data: null as T, error: 'This part of the app isn’t set up yet' };
  try {
    const response = await fetch(`${BASE}/rest/v1/rpc/${name}`, {
      method: 'POST',
      headers: {
        apikey: KEY,
        Authorization: `Bearer ${KEY}`,
        'Content-Type': 'application/json',
        'Content-Profile': 'marketing',
        'Accept-Profile': 'marketing',
        Accept: 'application/json'
      },
      body: JSON.stringify(args),
      signal: AbortSignal.timeout(10000)
    });
    const text = await response.text();
    let body: any = null;
    try { body = text ? JSON.parse(text) : null; } catch { body = null; }
    if (!response.ok) {
      const code = body?.code as string | undefined;
      // Plain-English errors raised by the functions come through as they are
      const status = code === '28000' ? 401 : code === '42501' ? 403 : code === 'P0001' ? 400 : response.status >= 500 ? 502 : 400;
      return { ok: false, status, code, data: null as T, error: code === 'P0001' || code === '28000' ? body?.message : 'That didn’t work. Please try again.' };
    }
    return { ok: true, status: 200, data: body as T, error: '' };
  } catch {
    return { ok: false, status: 502, data: null as T, error: 'We couldn’t reach the server. Please try again.' };
  }
}

// The portal's session cookie. httpOnly, so page scripts can never read it.
export const PORTAL_COOKIE = 'getly_portal';
const SESSION = /^[0-9a-f]{64}$/;

export const portalSession = (req: NextApiRequest) => {
  const value = req.cookies?.[PORTAL_COOKIE] || '';
  return SESSION.test(value) ? value : '';
};

export const setPortalCookie = (res: NextApiResponse, value: string, maxAge: number) => {
  const secure = process.env.NODE_ENV === 'production' ? '; Secure' : '';
  res.setHeader('Set-Cookie', `${PORTAL_COOKIE}=${value}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${Math.max(0, Math.floor(maxAge))}${secure}`);
};

export const noStore = (res: NextApiResponse) => {
  res.setHeader('Cache-Control', 'no-store');
};

// Requests that change something must come from our own pages
export const sameOrigin = (req: NextApiRequest) => {
  const origin = req.headers.origin;
  if (!origin) return true;
  try {
    return new URL(origin).host === req.headers.host;
  } catch {
    return false;
  }
};
