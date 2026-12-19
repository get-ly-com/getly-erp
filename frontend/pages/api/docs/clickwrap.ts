import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, clientIp, limit, sendError, shortHash } from '@/lib/serverDb';

// POST /api/docs/clickwrap { action: get | status | accept, key, ... } (migration 8550).
// Called from any website that shows a company's terms with an "I agree" box, so it answers any origin.
// The key is public (it only opens published terms). The address, browser and page are taken here, not from the
// caller, so the acceptance record says where the tick really came from. Per-address limits sit in front.

const BASE = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
const ANON = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';
const KEY = /^cw_[A-Za-z0-9_-]{20,40}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// action -> [database function, calls per minute per address]
const ACTIONS: Record<string, [string, number]> = {
  get: ['clickwrap_get', 60],
  status: ['clickwrap_status', 60],
  accept: ['clickwrap_accept', 20]
};

const text = (v: unknown, max: number) => (typeof v === 'string' && v.trim() ? v.slice(0, max) : null);
const header = (req: NextApiRequest, name: string, max: number) => {
  const v = req.headers[name];
  return text(Array.isArray(v) ? v[0] : v, max);
};

function argsFor(action: string, key: string, req: NextApiRequest): Record<string, unknown> {
  const b = req.body || {};
  if (action === 'get') return { p_key: key };
  if (action === 'status') return { p_key: key, p_email: text(b.email, 254), p_external_id: text(b.external_id, 200) };
  return {
    p_key: key,
    p_version_id: typeof b.version_id === 'string' && UUID.test(b.version_id) ? b.version_id : null,
    p_email: text(b.email, 254),
    p_name: text(b.name, 200),
    p_external_id: text(b.external_id, 200),
    p_ip: clientIp(req) || null,
    p_user_agent: header(req, 'user-agent', 500),
    p_page_url: header(req, 'referer', 1000) || text(b.page_url, 1000),
    p_origin: header(req, 'origin', 300)
  };
}

async function callDb(name: string, args: Record<string, unknown>) {
  if (!BASE || !ANON) throw new RouteError('Terms aren’t set up on this server', 503);
  const response = await fetch(`${BASE}/rest/v1/rpc/${name}`, {
    method: 'POST',
    headers: { apikey: ANON, Authorization: `Bearer ${ANON}`, 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(10000)
  });
  const out = await response.json().catch(() => null);
  if (!response.ok) {
    const message = typeof out?.message === 'string' && out?.code === 'P0001' ? out.message : 'Something went wrong. Please try again.';
    throw new RouteError(message, response.status >= 500 ? 502 : 400);
  }
  return out;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');
  res.setHeader('Cache-Control', 'no-store, max-age=0');
  res.setHeader('X-Robots-Tag', 'noindex');
  if (req.method === 'OPTIONS') return res.status(204).end();
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const action = String(req.body?.action || '');
    const key = String(req.body?.key || '');
    const spec = ACTIONS[action];
    if (!spec) throw new RouteError('Unknown action');
    if (!KEY.test(key)) throw new RouteError('These terms aren’t available', 404);
    limit(`clickwrap:${action}:${shortHash(clientIp(req) || 'none')}`, spec[1]);
    const out = await callDb(spec[0], argsFor(action, key, req));
    return res.status(200).json(out ?? {});
  } catch (err) {
    sendError(res, err);
  }
}
