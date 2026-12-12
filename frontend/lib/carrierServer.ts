// Server only: the courier routes' database calls. Person-facing calls go through the signed-in client;
// the poller and webhook call the procure.courier_srv_* functions with the anon key plus the server key
// (the logistics key, lib/serverKeys), so the provider keys they hand out never reach a browser.
import type { SupabaseClient } from '@supabase/supabase-js';
import { carrierFor, CarrierError } from './carriers';
import type { LabelFormat, LabelRef } from './carriers';
import { RouteError } from './serverDb';
import { serverKey as keyFor } from './waServer';

export { sameSecret } from './waServer';
// The logistics key (procure.courier_*); '' when none is set
export const serverKey = () => keyFor('logistics');

const BASE = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
const ANON = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';

export async function procureRpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('procure').rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', error.code === '42501' ? 403 : 400);
  return data as T;
}

export async function srvRpc<T = any>(name: string, args: Record<string, unknown>): Promise<T> {
  if (!BASE || !ANON) throw new RouteError('This part of the app isn’t set up yet', 503);
  const response = await fetch(`${BASE}/rest/v1/rpc/${name}`, {
    method: 'POST',
    headers: { apikey: ANON, Authorization: `Bearer ${ANON}`, 'Content-Type': 'application/json', 'Content-Profile': 'procure', 'Accept-Profile': 'procure', Accept: 'application/json' },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(10000)
  });
  const text = await response.text();
  let body: any = null;
  try { body = text ? JSON.parse(text) : null; } catch { body = null; }
  if (!response.ok) {
    const code = body?.code as string | undefined;
    throw new RouteError(code === 'P0001' || code === '28000' ? body?.message || 'Not allowed' : 'That didn’t work', code === '28000' || code === '42501' ? 403 : 400);
  }
  return body as T;
}

// One due label from courier_srv_due / courier_srv_hook: ask its courier, record what it says
export type DueLabel = { id: string; tenant_id: string; provider: string; mode: 'test' | 'live'; secret: string | null; label: LabelRef };

export async function trackDue(key: string, item: DueLabel, source: 'poll' | 'webhook', origin: string) {
  try {
    const provider = carrierFor(item.provider);
    const result = await provider.track({ secret: item.secret, mode: item.mode, origin, labelFormat: 'PDF' as LabelFormat }, item.label);
    await srvRpc('courier_srv_tracking', { p_key: key, p_label: item.id, p_data: result, p_source: source });
    return { ok: true, status: result.status };
  } catch (err: any) {
    const message = err instanceof CarrierError || err instanceof RouteError ? err.message : 'Tracking check failed';
    await srvRpc('courier_srv_error', { p_key: key, p_label: item.id, p_error: message }).catch(() => undefined);
    return { ok: false, error: message };
  }
}
