import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { GATEWAY_NAME, checkPayment, startPayment, startWalletPayment, type Ctx } from '@/lib/payAdapters';
import { RouteError, appOrigin, clientIp, limitShared, sendError, shortHash, userClient } from '@/lib/serverDb';
import { serviceKey } from '@/lib/serverKeys';

// Public invoice "Pay now", through the company's OWN payment gateway (migration 953).
//   GET  /api/paylink/:token          -> invoice details + whether it can be paid online
//   GET  /api/paylink/:token?check=1  -> also asks the gateway about payments started here, records any that are paid
//   POST /api/paylink/:token { phone? } -> starts a payment at the gateway, returns { url } (or a phone prompt for M-Pesa)
// The customer is not signed in. Every database step needs the payments server key, so the
// browser can never read the gateway key or mark an invoice paid. A payment is only recorded after the
// gateway itself says that exact payment was paid.

const TOKEN = /^[0-9a-f]{64}$/;

const serverKey = () => {
  const key = serviceKey('payments');
  if (!key) throw new RouteError('Online payments aren’t switched on for this server yet', 503);
  return key;
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.rpc(name, args);   // public schema (migration 960)
  if (error) throw new RouteError(error.code === '42501' ? 'Online payments aren’t switched on for this server yet' : (error.code === 'P0001' && error.message ? error.message : 'That didn’t work. Please try again.'), error.code === '42501' ? 503 : 400);
  return data as T;
}

const ipOf = (req: NextApiRequest) => clientIp(req) || 'unknown';
// One limit per caller and one per link, shared by every server instance; the bucket never holds the token itself
const guard = async (req: NextApiRequest, token: string, what: string, perMinute: number) => {
  await limitShared(`paylink:${what}:ip:${ipOf(req)}`, perMinute, 60);
  await limitShared(`paylink:${what}:link:${shortHash(token)}`, perMinute * 3, 60);
};

const gatewayCtx = (c: any): Ctx => ({
  provider: c.gateway.provider, partner: c.gateway.partner, mode: c.gateway.mode, config: c.gateway.config || {},
  secret: c.gateway.secret, currency: c.currency, company: c.company || ''
});

// Ask the gateway about payments started on this link; record the ones it says are paid
async function settle(db: SupabaseClient, key: string, token: string, c: any) {
  if (!c?.gateway || c.status !== 'open') return false;
  const pending: any[] = await rpc(db, 'paylink_pending', { p_key: key, p_token: token });
  const ctx = gatewayCtx(c);
  let paid = false;
  for (const p of pending.slice(0, 3)) {
    if (p.provider !== ctx.provider) continue;
    const ref = String(p.session).slice(String(p.provider).length + 1);
    try {
      const out = await checkPayment(ctx, ref);
      if (out.status === 'approved') {
        await rpc(db, 'paylink_paid', { p_key: key, p_token: token, p_session: p.session, p_reference: ref });
        paid = true;
      }
    } catch (err: any) {
      console.error('Pay link check failed:', err?.message || err);
    }
  }
  return paid;
}

async function view(db: SupabaseClient, key: string, token: string) {
  const [info, c] = await Promise.all([
    rpc<any>(db, 'paylink_info', { p_key: key, p_token: token }),
    rpc<any>(db, 'paylink_context', { p_key: key, p_token: token })
  ]);
  if (!info || !c) return null;
  return {
    ...info,
    ready: !c.not_ready,
    not_ready: c.not_ready,
    gateway: c.gateway ? (c.gateway.provider === 'custom' ? 'our payment partner' : GATEWAY_NAME[c.gateway.provider] || 'our payment partner') : null,
    test_mode: c.gateway?.mode === 'test',
    needs_phone: ['mpesa', 'tabby', 'tamara'].includes(c.gateway?.provider),
    phone_push: c.gateway?.provider === 'mpesa'
  };
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  const token = String(req.query.token || '');
  try {
    if (!TOKEN.test(token)) throw new RouteError('This payment link is not available', 404);
    const key = serverKey();
    const db = userClient('');

    if (req.method === 'GET') {
      await guard(req, token, 'get', 60);
      if (req.query.check === '1') {
        const c = await rpc<any>(db, 'paylink_context', { p_key: key, p_token: token });
        if (!c) throw new RouteError('This payment link is not available', 404);
        await settle(db, key, token, c);
      }
      const out = await view(db, key, token);
      if (!out) throw new RouteError('This payment link is not available', 404);
      return res.status(200).json(out);
    }

    if (req.method === 'POST') {
      await guard(req, token, 'post', 10);
      const c = await rpc<any>(db, 'paylink_context', { p_key: key, p_token: token });
      if (!c) throw new RouteError('This payment link is not available', 404);
      if (c.status === 'paid') throw new RouteError('This invoice is already paid');
      if (c.status === 'void') throw new RouteError('This invoice was cancelled, so it can’t be paid');
      if (c.status !== 'open') throw new RouteError('This invoice can’t be paid online');
      if (c.not_ready) throw new RouteError(`${c.not_ready} Please contact ${c.company} to pay.`);

      // Paid already at the gateway but not yet on the invoice? Don't charge twice.
      if (await settle(db, key, token, c)) return res.status(200).json({ status: 'approved' });

      const ctx = gatewayCtx(c);
      const amount = Math.round(Number(c.balance) * 100) / 100;
      if (!(amount > 0)) throw new RouteError('This invoice is already paid');
      const origin = appOrigin(req);
      const number = String(c.invoice_number || 'INV').replace(/[^A-Za-z0-9]/g, '').slice(-16) || 'INV';
      const reference = `${number}-${Date.now().toString(36)}${Math.random().toString(36).slice(2, 6)}`.slice(0, 40);

      // Wallet checkout from the shop page: the browser confirms this PaymentIntent with Apple Pay / Google Pay
      if (req.body?.wallet === true) {
        const w = await startWalletPayment(ctx, {
          amount, currency: c.currency, reference, origin,
          description: `Invoice ${c.invoice_number} from ${c.company}`.slice(0, 120),
          customer_email: typeof c.customer_email === 'string' && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(c.customer_email) ? c.customer_email : undefined
        });
        await rpc(db, 'paylink_started', {
          p_key: key, p_token: token, p_provider: ctx.provider, p_mode: ctx.mode, p_ref: w.provider_ref,
          p_amount: amount, p_currency: c.currency, p_pay_url: null
        });
        return res.status(201).json({ status: 'wallet', client_secret: w.client_secret });
      }

      const started = await startPayment(ctx, {
        amount, currency: c.currency, reference,
        description: `Invoice ${c.invoice_number} from ${c.company}`.slice(0, 120),
        origin, return_url: `${origin}/pay/${token}?paid=1`,
        phone: typeof req.body?.phone === 'string' ? req.body.phone : undefined,
        ip: ipOf(req),
        customer_name: c.customer_name || undefined,
        customer_email: typeof c.customer_email === 'string' && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(c.customer_email) ? c.customer_email : undefined
      });
      const session = `${ctx.provider}:${started.provider_ref}`;
      await rpc(db, 'paylink_started', {
        p_key: key, p_token: token, p_provider: ctx.provider, p_mode: ctx.mode, p_ref: started.provider_ref,
        p_amount: amount, p_currency: c.currency, p_pay_url: started.pay_url
      });
      if (started.status === 'approved') {
        await rpc(db, 'paylink_paid', { p_key: key, p_token: token, p_session: session, p_reference: started.provider_ref });
        return res.status(200).json({ status: 'approved' });
      }
      if (['declined', 'failed', 'cancelled'].includes(started.status)) throw new RouteError(started.detail || 'The payment didn’t go through. Please try again.');
      return res.status(201).json({ status: 'pending', url: started.pay_url, detail: started.detail });
    }

    res.setHeader('Allow', 'GET, POST');
    return res.status(405).json({ error: 'Use GET or POST' });
  } catch (err) {
    sendError(res, err);
  }
}
