import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { createHmac, timingSafeEqual } from 'crypto';
import { stripeGet } from '@/lib/savedCards';
import { send } from '@/lib/cardSavers/common';
import { fromMinor } from '@/lib/issuing';
import { serviceKey } from '@/lib/serverKeys';
import { RouteError, clientIp, limitShared, sendError, userClient } from '@/lib/serverDb';

// Gateway events for subscription charges (migrations 6971, 6972): disputes, refunds and bank-debit results.
//   POST /api/billing/gateway-events/:token   (the company pastes this URL into its own gateway's webhook settings)
// :token is the company's hook token (billing.gateway_hooks). The request body is never trusted on its own:
//   Stripe, Mollie, Tap - only the id is read, and the object is fetched back with the company's own key
//   Adyen               - notifications are checked against the HMAC key the company pasted from Adyen
// so a forged request changes nothing. Refunds and lost disputes then post a credit note to the books.

const TOKEN = /^[0-9a-f]{48}$/;
const STRIPE_EVENT = /^evt_[A-Za-z0-9]{8,80}$/;
const MOLLIE_ID = /^tr_[A-Za-z0-9]{6,40}$/;
const TAP_ID = /^(chg|re)_[A-Za-z0-9_]{6,80}$/;

type Mapped =
  | { type: 'event'; event: string; kind: string; ref: string; amount: number; currency: string; reason: string; cumulative: boolean }
  | { type: 'settle'; ref: string; ok: boolean; detail: string; decline: string | null };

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

const money = (minor: unknown, currency: string) => fromMinor(Number(minor) || 0, currency || 'USD');

// ---- Stripe: fetch the event back from Stripe
async function fromStripe(gw: any, body: any): Promise<Mapped[]> {
  const id = typeof body?.id === 'string' ? body.id : '';
  if (!STRIPE_EVENT.test(id)) throw new RouteError('Send a Stripe event', 400);
  const fetched = await stripeGet(gw.secret, `/events/${id}`);
  if (!fetched.ok) throw new RouteError('Event not found on this account', fetched.status === 404 ? 404 : 502);
  const event = fetched.json;
  const o = event?.data?.object || {};
  const currency = String(o.currency || '').toUpperCase();
  const pi = typeof o.payment_intent === 'string' ? o.payment_intent : '';
  if (event.type === 'charge.dispute.created' && pi) {
    return [{ type: 'event', event: id, kind: 'dispute_opened', ref: pi, amount: money(o.amount, currency), currency, reason: String(o.reason || ''), cumulative: false }];
  }
  if (event.type === 'charge.dispute.closed' && pi && (o.status === 'won' || o.status === 'lost')) {
    return [{ type: 'event', event: id, kind: o.status === 'won' ? 'dispute_won' : 'dispute_lost', ref: pi, amount: money(o.amount, currency), currency, reason: String(o.reason || ''), cumulative: false }];
  }
  if (event.type === 'charge.refunded' && pi) {
    return [{ type: 'event', event: id, kind: 'refunded', ref: pi, amount: money(o.amount_refunded, currency), currency, reason: 'Refunded at the payment provider', cumulative: true }];
  }
  // bank debits settle days later
  if (event.type === 'payment_intent.succeeded' && typeof o.id === 'string') {
    return [{ type: 'settle', ref: o.id, ok: true, detail: '', decline: null }];
  }
  if (event.type === 'payment_intent.payment_failed' && typeof o.id === 'string') {
    const err = o.last_payment_error || {};
    return [{ type: 'settle', ref: o.id, ok: false, detail: String(err.message || 'The bank debit failed').slice(0, 200), decline: /insufficient/i.test(String(err.code || err.message || '')) ? 'insufficient_funds' : 'other' }];
  }
  return [];
}

// ---- Mollie: the webhook only sends id=tr_...; fetch the payment and read its refunded and charged-back totals
async function fromMollie(gw: any, body: any): Promise<Mapped[]> {
  const id = typeof body?.id === 'string' ? body.id : '';
  if (!MOLLIE_ID.test(id)) throw new RouteError('Send a Mollie payment id', 400);
  const r = await send('Mollie', `https://api.mollie.com/v2/payments/${id}`, { headers: { Authorization: `Bearer ${gw.secret}` } });
  if (!r.ok) throw new RouteError('Payment not found on this account', r.status === 404 ? 404 : 502);
  const p = r.json || {};
  const out: Mapped[] = [];
  const refunded = Number(p.amountRefunded?.value || 0);
  if (refunded > 0) {
    const cur = String(p.amountRefunded.currency || '').toUpperCase();
    out.push({ type: 'event', event: `mollie:${id}:refunded:${refunded}`, kind: 'refunded', ref: id, amount: refunded, currency: cur, reason: 'Refunded at Mollie', cumulative: true });
  }
  const back = Number(p.amountChargedBack?.value || 0);
  if (back > 0) {
    const cur = String(p.amountChargedBack.currency || '').toUpperCase();
    out.push({ type: 'event', event: `mollie:${id}:chargeback`, kind: 'dispute_lost', ref: id, amount: back, currency: cur, reason: 'Charged back by the customer’s bank', cumulative: false });
  }
  return out;
}

// ---- Tap: fetch the refund (or charge) back from Tap
async function fromTap(gw: any, body: any): Promise<Mapped[]> {
  const id = typeof body?.id === 'string' ? body.id : '';
  if (!TAP_ID.test(id)) throw new RouteError('Send a Tap charge or refund', 400);
  if (!id.startsWith('re_')) return [];   // only refunds change a paid subscription charge
  const r = await send('Tap', `https://api.tap.company/v2/refunds/${id}`, { headers: { Authorization: `Bearer ${gw.secret}` } });
  if (!r.ok) throw new RouteError('Refund not found on this account', r.status === 404 ? 404 : 502);
  const f = r.json || {};
  const status = String(f.status || '').toUpperCase();
  if (!f.charge_id || ['FAILED', 'CANCELLED', 'DECLINED', 'PENDING', 'INITIATED'].includes(status)) return [];
  return [{ type: 'event', event: `tap:${id}`, kind: 'refunded', ref: String(f.charge_id), amount: Number(f.amount) || 0,
    currency: String(f.currency || '').toUpperCase(), reason: String(f.reason || 'Refunded at Tap').slice(0, 200), cumulative: false }];
}

// ---- Adyen: notifications carry an HMAC signature made with the key the company copied from Adyen
const adyenSigned = (item: any, hexKey: string) => {
  const given = String(item?.additionalData?.hmacSignature || '');
  if (!given || !hexKey) return false;
  const data = [item.pspReference, item.originalReference || '', item.merchantAccountCode, item.merchantReference,
    item.amount?.value, item.amount?.currency, item.eventCode, item.success].map((v) => (v === undefined || v === null ? '' : String(v))).join(':');
  const mine = createHmac('sha256', Buffer.from(hexKey, 'hex')).update(data, 'utf8').digest('base64');
  const a = Buffer.from(mine);
  const b = Buffer.from(given);
  return a.length === b.length && timingSafeEqual(a, b);
};

function fromAdyen(signingKey: string | null, body: any): Mapped[] {
  if (!signingKey) throw new RouteError('Paste the HMAC key from Adyen on the Recovery screen first', 400);
  const items = Array.isArray(body?.notificationItems) ? body.notificationItems.slice(0, 50) : [];
  const out: Mapped[] = [];
  for (const wrap of items) {
    const n = wrap?.NotificationRequestItem;
    if (!n || !adyenSigned(n, signingKey)) continue;       // unsigned or wrongly signed: ignored
    if (String(n.success) !== 'true') continue;
    const cur = String(n.amount?.currency || '').toUpperCase();
    const amount = money(n.amount?.value, cur);
    const ref = String(n.originalReference || n.pspReference || '');
    const event = `adyen:${n.pspReference}:${n.eventCode}`;
    if (n.eventCode === 'REFUND') out.push({ type: 'event', event, kind: 'refunded', ref, amount, currency: cur, reason: 'Refunded at Adyen', cumulative: false });
    else if (n.eventCode === 'NOTIFICATION_OF_CHARGEBACK' || n.eventCode === 'REQUEST_FOR_INFORMATION') out.push({ type: 'event', event, kind: 'dispute_opened', ref, amount, currency: cur, reason: String(n.reason || ''), cumulative: false });
    else if (n.eventCode === 'CHARGEBACK' || n.eventCode === 'SECOND_CHARGEBACK') out.push({ type: 'event', event, kind: 'dispute_lost', ref, amount, currency: cur, reason: String(n.reason || ''), cumulative: false });
    else if (n.eventCode === 'CHARGEBACK_REVERSED' || n.eventCode === 'PREARBITRATION_WON') out.push({ type: 'event', event, kind: 'dispute_won', ref, amount, currency: cur, reason: String(n.reason || ''), cumulative: false });
  }
  return out;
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
    if (!gw?.provider || !gw.secret) return res.status(200).json({ ok: true, used: false });

    const body = req.body || {};
    const mapped: Mapped[] = gw.provider === 'stripe' ? await fromStripe(gw, body)
      : gw.provider === 'mollie' ? await fromMollie(gw, body)
      : gw.provider === 'tap' ? await fromTap(gw, body)
      : gw.provider === 'adyen' ? fromAdyen(hook.signing_key, body)
      : [];

    let used = 0;
    for (const m of mapped) {
      const out = m.type === 'settle'
        ? await rpc<any>(db, 'subhook_settle', { p_key: key, p_tenant: hook.tenant_id, p_ref: m.ref, p_ok: m.ok, p_detail: m.detail, p_decline: m.decline })
        : await rpc<any>(db, 'subhook_event', {
          p_key: key, p_tenant: hook.tenant_id, p_event: m.event, p_kind: m.kind, p_ref: m.ref,
          p_amount: m.amount, p_currency: m.currency, p_reason: m.reason, p_cumulative: m.cumulative
        });
      if (out?.matched) used += 1;
    }
    // Adyen wants exactly this answer, or it keeps resending
    if (gw.provider === 'adyen') return res.status(200).send('[accepted]');
    return res.status(200).json({ ok: true, used: used > 0 });
  } catch (err) {
    sendError(res, err);
  }
}
