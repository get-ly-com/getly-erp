import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, clientIp, limit, sendError, shortHash } from '@/lib/serverDb';

// POST /api/docs/share { action, token, ... } — the counterparty link /c/<token> (migration 8510).
// No login: the token in the link is the key. This route only adds a per-address limit in front of the
// public.contract_share_* database functions, which hash the token, check it is live and do everything else.
// The anon key reaches nothing else that matters; the functions never read any share but the one the token matches.

const BASE = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
const KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '';
const TOKEN = /^[A-Za-z0-9_-]{40,64}$/;
const SESSION = /^[A-Za-z0-9_-]{40,64}$/;

// action -> [database function, calls allowed per minute per address]
const ACTIONS: Record<string, [string, number]> = {
  open: ['contract_share_open', 30],
  send_code: ['contract_share_send_code', 3],
  verify: ['contract_share_verify', 10],
  comment: ['contract_share_comment', 20],
  suggest: ['contract_share_suggest', 20],
  ready: ['contract_share_ready', 5]
};

const text = (v: unknown, max: number) => (typeof v === 'string' ? v.slice(0, max) : null);

function argsFor(action: string, token: string, body: any): Record<string, unknown> {
  const session = typeof body?.session === 'string' && SESSION.test(body.session) ? body.session : null;
  switch (action) {
    case 'open': return { p_token: token, p_session: session };
    case 'send_code': return { p_token: token };
    case 'verify': return { p_token: token, p_code: text(body?.code, 12) };
    case 'comment': return { p_token: token, p_session: session, p_body: text(body?.body, 4000), p_anchor: text(body?.anchor, 1000), p_suggestion: text(body?.suggestion, 4000) };
    case 'suggest': return { p_token: token, p_session: session, p_anchor: text(body?.anchor, 1000), p_at: Number.isInteger(body?.at) && body.at >= 0 && body.at < 1e7 ? body.at : null, p_new: text(body?.suggestion, 4000) ?? '', p_note: text(body?.note, 4000) };
    default: return { p_token: token, p_session: session };
  }
}

async function shareRpc(name: string, args: Record<string, unknown>) {
  if (!BASE || !KEY) throw new RouteError('Shared links aren’t set up on this server', 503);
  const response = await fetch(`${BASE}/rest/v1/rpc/${name}`, {
    method: 'POST',
    headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify(args),
    signal: AbortSignal.timeout(10000)
  });
  const out = await response.json().catch(() => null);
  if (!response.ok) {
    // Database messages here are written for the reader; anything else gets a plain line
    const message = typeof out?.message === 'string' && out?.code === 'P0001' ? out.message : 'Something went wrong. Please try again.';
    throw new RouteError(message, response.status >= 500 ? 502 : 400);
  }
  return out;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store, max-age=0');
  res.setHeader('X-Robots-Tag', 'noindex');
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const action = String(req.body?.action || '');
    const token = String(req.body?.token || '');
    const spec = ACTIONS[action];
    if (!spec) throw new RouteError('Unknown action');
    if (!TOKEN.test(token)) throw new RouteError('This link can’t be opened. It may have run out or been stopped.', 404);
    limit(`share:${action}:${shortHash(clientIp(req) || 'none')}`, spec[1]);
    const out = await shareRpc(spec[0], argsFor(action, token, req.body));
    return res.status(200).json(out ?? {});
  } catch (err) {
    sendError(res, err);
  }
}
