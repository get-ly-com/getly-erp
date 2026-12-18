import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { stripeGet } from '@/lib/savedCards';
import { fromMinor } from '@/lib/issuing';
import { serviceKey } from '@/lib/serverKeys';
import { RouteError, clientIp, limitShared, sendError, userClient } from '@/lib/serverDb';

// Gateway events for subscription card charges (migration 6971): disputes and refunds.
//   POST /api/billing/gateway-events/:token   (the company pastes this URL into its own Stripe webhook settings)
// :token is the company's hook token (billing.gateway_hooks). The request body is never trusted: only its event id is
// read, and the event is fetched back from Stripe with the company's own key, so a forged request changes nothing.

const TOKEN = /^[0-9a-f]{48}$/;
const EVENT_ID = /^evt_[A-Za-z0-9]{8,80}$/;

type Mapped = { kind: string; ref: string; amount: number; currency: string; reason: string };

const serverKey = () => {
  const key = serviceKey('payments');
  if (!key) throw new RouteError('Online payments aren’t switched on for this server yet', 503);
  return key;
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.rpc(name, args);
  if (error) throw new RouteError(error.code === 'P0001' && error.message ? error.message : 'That didn’t work', 400);
  return data as T;
}

// Stripe event -> what happened to which payment. Null for events we don't use.
function mapStripe(event: any): Mapped | null {
  const o = event?.data?.object || {};
  const currency = String(o.currency || '').toUpperCase();
  const amount = (minor: unknown) => fromMinor(Number(minor) || 0, currency || 'USD');
  if (event.type === 'charge.dispute.created' && typeof o.payment_intent === 'string') {
    return { kind: 'dispute_opened', ref: o.payment_intent, amount: amount(o.amount), currency, reason: String(o.reason || '') };
  }
  if (event.type === 'charge.dispute.closed' && typeof o.payment_intent === 'string' && (o.status === 'won' || o.status === 'lost')) {
    return { kind: o.status === 'won' ? 'dispute_won' : 'dispute_lost', ref: o.payment_intent, amount: amount(o.amount), currency, reason: String(o.reason || '') };
  }
  if (event.type === 'charge.refunded' && typeof o.payment_intent === 'string') {
    return { kind: 'refunded', ref: o.payment_intent, amount: amount(o.amount_refunded), currency, reason: 'Refunded at the payment provider' };
  }
  return null;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') {
    res.setHeader('Allow', 'POST');
    return res.status(405).json({ error: 'Use POST' });
  }
  const token = String(req.query.token || '');
  try {
    if (!TOKEN.test(token)) throw new RouteError('Not found', 404);
    await limitShared(`subhook:ip:${clientIp(req) || 'unknown'}`, 120, 60);
    await limitShared(`subhook:token:${token.slice(0, 12)}`, 300, 60);

    const db = userClient('');
    const key = serverKey();
    const hook = await rpc<any>(db, 'subhook_tenant', { p_key: key, p_token: token });
    if (!hook) throw new RouteError('Not found', 404);
    const gw = hook.gateway;
    // Other gateways: acknowledged so they stop retrying, nothing recorded yet
    if (!gw || gw.provider !== 'stripe' || !gw.secret) return res.status(200).json({ ok: true, used: false });

    const id = typeof req.body?.id === 'string' ? req.body.id : '';
    if (!EVENT_ID.test(id)) throw new RouteError('Send a Stripe event', 400);
    const fetched = await stripeGet(gw.secret, `/events/${id}`);
    if (!fetched.ok) {
      // Not an event on this company's account: say nothing more
      return res.status(fetched.status === 404 ? 404 : 502).json({ error: 'Event not found on this account' });
    }
    const mapped = mapStripe(fetched.json);
    if (!mapped) return res.status(200).json({ ok: true, used: false });

    const out = await rpc<any>(db, 'subhook_event', {
      p_key: key, p_tenant: hook.tenant_id, p_event: id, p_kind: mapped.kind, p_ref: mapped.ref,
      p_amount: mapped.amount, p_currency: mapped.currency, p_reason: mapped.reason
    });
    return res.status(200).json({ ok: true, used: !!out?.matched });
  } catch (err) {
    sendError(res, err);
  }
}
