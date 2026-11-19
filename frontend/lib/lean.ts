// Server only. Lean open banking (Saudi Arabia and the Gulf). Get-ly's Lean app keys come from the
// server environment; companies never see them. Hosts default to Lean's KSA sandbox.
//   LEAN_CLIENT_ID, LEAN_CLIENT_SECRET, LEAN_APP_TOKEN  (Lean Application Dashboard)
//   LEAN_SANDBOX=false, LEAN_AUTH_URL, LEAN_API_URL     (production only)
import type { SupabaseClient } from '@supabase/supabase-js';
import { RouteError } from './serverDb';

export const leanSandbox = () => process.env.LEAN_SANDBOX !== 'false';
const authUrl = () => process.env.LEAN_AUTH_URL || 'https://auth.sandbox.sa.leantech.me/oauth2/token';
const apiUrl = () => (process.env.LEAN_API_URL || 'https://sandbox.sa.leantech.me').replace(/\/+$/, '');
export const leanAppToken = () => process.env.LEAN_APP_TOKEN || '';
export const leanConnected = () => Boolean(process.env.LEAN_CLIENT_ID && process.env.LEAN_CLIENT_SECRET && process.env.LEAN_APP_TOKEN);

const cache = new Map<string, { token: string; until: number }>();

// scope "api" for server calls, "customer.<id>" for the token the browser hands to Lean's screen
export async function leanToken(scope: string): Promise<string> {
  const hit = cache.get(scope);
  // Lean's screen refuses tokens with under 10 minutes left
  if (hit && hit.until - Date.now() > 11 * 60 * 1000) return hit.token;
  if (!leanConnected()) throw new RouteError('Bank feeds aren’t switched on for this server yet', 503);
  const response = await fetch(authUrl(), {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ client_id: process.env.LEAN_CLIENT_ID!, client_secret: process.env.LEAN_CLIENT_SECRET!, grant_type: 'client_credentials', scope }),
    signal: AbortSignal.timeout(15000)
  });
  const json = await response.json().catch(() => null);
  if (!response.ok || !json?.access_token) {
    console.error('Lean token failed:', response.status);
    throw new RouteError('Get-ly couldn’t sign in to Lean. The bank feed keys on this server need checking.', 502);
  }
  cache.set(scope, { token: json.access_token, until: Date.now() + Number(json.expires_in || 3600) * 1000 });
  return json.access_token;
}

export class LeanError extends RouteError {
  code: string;
  constructor(message: string, status: number, code: string) { super(message, status); this.code = code; }
}

export async function lean<T = any>(path: string, init: { method?: string; body?: unknown } = {}): Promise<T> {
  const token = await leanToken('api');
  const response = await fetch(`${apiUrl()}${path}`, {
    method: init.method || 'GET',
    headers: { Authorization: `Bearer ${token}`, Accept: 'application/json', ...(init.body ? { 'Content-Type': 'application/json' } : {}) },
    body: init.body ? JSON.stringify(init.body) : undefined,
    signal: AbortSignal.timeout(20000)
  });
  const json: any = await response.json().catch(() => null);
  const code = String(json?.status || '');
  if (!response.ok || ['FAILED', 'CONSENT_EXPIRED'].includes(code)) {
    if (code === 'CONSENT_EXPIRED') throw new LeanError('The bank’s permission has run out. Reconnect the bank to keep it syncing.', 409, code);
    console.error('Lean call failed:', path.split('?')[0], response.status, code);
    throw new LeanError(json?.message ? `Lean said: ${String(json.message).slice(0, 160)}` : `Lean answered ${response.status}`, 502, code || String(response.status));
  }
  return json as T;
}

export async function acall<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('accounting').rpc(name, args);
  if (error) {
    const status = error.code === 'P0001' ? (/not found$/i.test(error.message) ? 404 : 400) : error.code === '42501' ? 403 : 400;
    throw new RouteError(error.message || 'That didn’t work', status);
  }
  return data as T;
}

export const requireManager = (overview: { role: string }) => {
  if (!['owner', 'admin'].includes(overview.role)) throw new RouteError('Only owners and admins can connect banks', 403);
};
