import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { BUILT_IN, checkPayment, startPayment } from '@/lib/payAdapters';
import { publicUrl } from '@/lib/publicAddress';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/pos/charge
//   { tenant, action: 'start', amount, reference }   -> { id, status, pay_url }
//   { tenant, action: 'status', id }                  -> { id, status, detail }
// Takes a card or wallet payment at the till through the company's own provider:
//   test     - simulator, no provider needed. Approves, except amounts ending in .13, which decline.
//   stripe   - Stripe Checkout: a pay link the customer opens from a QR on the screen.
//   razorpay - Razorpay payment link (cards, UPI, wallets).
//   custom   - "Your own API", for any local aggregator or bank: we POST {amount, currency, reference,
//              description, mode} to their create URL and GET their status URL, sending their key in
//              the header they name. Their answer needs { id, status } and optionally { pay_url }.
// The provider key is read from Vault by commerce.card_server_context, which only answers this server
// (EINVOICE_SERVER_KEY). The browser never sees it. Every attempt is logged in commerce.card_payments.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ZERO_DECIMAL = new Set(['BIF', 'CLP', 'DJF', 'GNF', 'JPY', 'KMF', 'KRW', 'MGA', 'PYG', 'RWF', 'UGX', 'VND', 'VUV', 'XAF', 'XOF', 'XPF']);
type Status = 'pending' | 'approved' | 'declined' | 'cancelled' | 'failed';

const serverKey = () => {
  const key = process.env.EINVOICE_SERVER_KEY || '';
  if (key.length < 32) throw new RouteError('Card payments aren’t switched on for this server yet', 503);
  return key;
};

async function rpc<T = any>(db: SupabaseClient, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('commerce').rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', error.code === '42501' ? 403 : 400);
  return data as T;
}

const minor = (amount: number, currency: string) => Math.round(amount * (ZERO_DECIMAL.has(currency) ? 1 : 100));

// Their API must be a public https host, never something inside our network
const safeUrl = (raw: string) => {
  let url: URL;
  try { url = new URL(raw); } catch { throw new RouteError('The payment provider URL isn’t valid'); }
  const host = url.hostname.toLowerCase();
  if (url.protocol !== 'https:' || url.username || url.password) throw new RouteError('The payment provider URL must use https');
  if (host === 'localhost' || host.endsWith('.local') || host.endsWith('.internal') || /^\[|^\d+\.\d+\.\d+\.\d+$/.test(host)) {
    throw new RouteError('The payment provider URL must be a public web address, not an IP or local name');
  }
  return url.toString();
};
// safeUrl, then the host must resolve to public addresses only (providerFetch never follows redirects)
const safePublicUrl = async (raw: string) => publicUrl(safeUrl(raw));

const mapStatus = (raw: any): Status => {
  const s = String(raw || '').toLowerCase();
  if (['approved', 'paid', 'succeeded', 'success', 'successful', 'captured', 'completed', 'complete', 'authorized'].includes(s)) return 'approved';
  if (['declined', 'rejected', 'denied'].includes(s)) return 'declined';
  if (['cancelled', 'canceled', 'expired', 'voided'].includes(s)) return 'cancelled';
  if (['failed', 'error'].includes(s)) return 'failed';
  return 'pending';
};

async function providerFetch(url: string, init: RequestInit) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  try {
    const response = await fetch(url, { ...init, signal: controller.signal, redirect: 'error' });
    const text = await response.text();
    let json: any = null;
    try { json = JSON.parse(text); } catch { /* not JSON */ }
    return { ok: response.ok, status: response.status, json };
  } catch (err: any) {
    throw new RouteError(err?.name === 'AbortError' ? 'The payment provider took too long to answer' : 'The payment provider couldn’t be reached', 502);
  } finally {
    clearTimeout(timer);
  }
}

const providerError = (name: string, r: { status: number; json: any }) => {
  const msg = r.json?.error?.message || r.json?.error?.description || r.json?.message || r.json?.error;
  if (r.status === 401 || r.status === 403) return new RouteError(`${name} refused the key. Check it in Shop settings.`, 502);
  return new RouteError(`${name} said: ${typeof msg === 'string' ? msg.slice(0, 200) : `error ${r.status}`}`, 502);
};

async function start(ctx: any, amount: number, reference: string, origin: string, phone?: string) {
  const currency = String(ctx.currency || 'USD').toUpperCase();
  const description = `${ctx.company || 'Shop'} sale ${reference}`.slice(0, 120);
  if (BUILT_IN.has(ctx.provider)) {
    if (!ctx.secret) throw new RouteError('Add the provider key in Shop settings first');
    return startPayment(ctx, { amount, currency, reference, description, origin, phone });
  }
  if (ctx.provider === 'test') {
    const declined = Math.round(amount * 100) % 100 === 13;
    return { status: (declined ? 'declined' : 'approved') as Status, provider_ref: `test_${Date.now().toString(36)}`, pay_url: null, detail: declined ? 'Test decline (amount ending in .13)' : 'Approved by the test simulator' };
  }
  if (!ctx.secret) throw new RouteError('Add the provider key in Shop settings first');

  if (ctx.provider === 'stripe') {
    const body = new URLSearchParams({
      mode: 'payment',
      'line_items[0][quantity]': '1',
      'line_items[0][price_data][currency]': currency.toLowerCase(),
      'line_items[0][price_data][unit_amount]': String(minor(amount, currency)),
      'line_items[0][price_data][product_data][name]': description,
      success_url: `${origin}/pay/done`,
      'metadata[reference]': reference,
      client_reference_id: reference
    });
    const r = await providerFetch('https://api.stripe.com/v1/checkout/sessions', {
      method: 'POST', headers: { Authorization: `Bearer ${ctx.secret}`, 'Content-Type': 'application/x-www-form-urlencoded', 'Idempotency-Key': reference }, body
    });
    if (!r.ok || !r.json?.id) throw providerError('Stripe', r);
    return { status: 'pending' as Status, provider_ref: r.json.id, pay_url: r.json.url, detail: null };
  }

  if (ctx.provider === 'razorpay') {
    const r = await providerFetch('https://api.razorpay.com/v1/payment_links', {
      method: 'POST',
      headers: { Authorization: `Basic ${Buffer.from(`${ctx.config?.key_id}:${ctx.secret}`).toString('base64')}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ amount: minor(amount, currency), currency, reference_id: reference.slice(0, 40), description, reminder_enable: false })
    });
    if (!r.ok || !r.json?.id) throw providerError('Razorpay', r);
    return { status: 'pending' as Status, provider_ref: r.json.id, pay_url: r.json.short_url, detail: null };
  }

  // custom
  const header = ctx.config?.auth_header || 'Authorization';
  const r = await providerFetch(await safePublicUrl(ctx.config?.create_url), {
    method: 'POST',
    headers: { [header]: ctx.secret, 'Content-Type': 'application/json', 'Idempotency-Key': reference },
    body: JSON.stringify({ amount, amount_minor: minor(amount, currency), currency, reference, description, mode: ctx.mode })
  });
  if (!r.ok) throw providerError('Your payment API', r);
  const id = r.json?.id ?? r.json?.payment_id ?? r.json?.reference;
  if (!id) throw new RouteError('Your payment API answered without an id. It must return { "id": "...", "status": "..." }.', 502);
  return { status: mapStatus(r.json?.status), provider_ref: String(id), pay_url: typeof r.json?.pay_url === 'string' ? r.json.pay_url : null, detail: r.json?.message ? String(r.json.message) : null };
}

async function check(ctx: any, ref: string) {
  if (BUILT_IN.has(ctx.provider)) return checkPayment(ctx, ref);
  if (ctx.provider === 'test') return { status: 'approved' as Status, detail: null };
  if (ctx.provider === 'stripe') {
    const r = await providerFetch(`https://api.stripe.com/v1/checkout/sessions/${encodeURIComponent(ref)}`, { headers: { Authorization: `Bearer ${ctx.secret}` } });
    if (!r.ok) throw providerError('Stripe', r);
    if (r.json?.payment_status === 'paid') return { status: 'approved' as Status, detail: null };
    if (r.json?.status === 'expired') return { status: 'cancelled' as Status, detail: 'The pay link expired' };
    return { status: 'pending' as Status, detail: null };
  }
  if (ctx.provider === 'razorpay') {
    const r = await providerFetch(`https://api.razorpay.com/v1/payment_links/${encodeURIComponent(ref)}`, {
      headers: { Authorization: `Basic ${Buffer.from(`${ctx.config?.key_id}:${ctx.secret}`).toString('base64')}` }
    });
    if (!r.ok) throw providerError('Razorpay', r);
    return { status: mapStatus(r.json?.status), detail: null };
  }
  const header = ctx.config?.auth_header || 'Authorization';
  const r = await providerFetch(await safePublicUrl(String(ctx.config?.status_url || '').replace('{id}', encodeURIComponent(ref))), { headers: { [header]: ctx.secret } });
  if (!r.ok) throw providerError('Your payment API', r);
  return { status: mapStatus(r.json?.status), detail: r.json?.message ? String(r.json.message) : null };
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    const key = serverKey();
    limit(`poscharge:${subOf(token) || token.slice(-16)}`, 40);
    const ctx = await rpc<any>(db, 'card_server_context', { p_key: key, p_tenant: tenant });
    const origin = `https://${req.headers['x-forwarded-host'] || req.headers.host}`;

    if (req.body?.action === 'start') {
      const amount = Math.round(Number(req.body?.amount) * 100) / 100;
      const reference = String(req.body?.reference || '').replace(/[^A-Za-z0-9_-]/g, '').slice(0, 60);
      if (!(amount > 0) || amount > 10000000) throw new RouteError('Enter the card amount');
      if (reference.length < 8) throw new RouteError('This sale has no reference');
      const out = await start(ctx, amount, reference, origin, typeof req.body?.phone === 'string' ? req.body.phone : undefined);
      const row = await rpc<any>(db, 'card_payment_record', { p_key: key, p_tenant: tenant, p_id: null, p_data: {
        provider: ctx.provider === 'custom' ? (ctx.partner || 'custom') : ctx.provider, mode: ctx.mode, amount, currency: ctx.currency, reference, ...out
      } });
      return res.status(200).json({ id: row.id, status: row.status, pay_url: row.pay_url, detail: row.detail, mode: ctx.mode });
    }

    if (req.body?.action === 'status') {
      const id = String(req.body?.id || '');
      if (!UUID.test(id)) throw new RouteError('Payment not found', 404);
      const { data: row, error } = await db.schema('commerce').from('card_payments').select('*').eq('id', id).eq('tenant_id', tenant).maybeSingle();
      if (error || !row) throw new RouteError('Payment not found', 404);
      if (row.status !== 'pending' || !row.provider_ref) return res.status(200).json({ id, status: row.status, detail: row.detail });
      const out = await check(ctx, row.provider_ref);
      if (out.status === 'pending') return res.status(200).json({ id, status: 'pending', pay_url: row.pay_url });
      const saved = await rpc<any>(db, 'card_payment_record', { p_key: key, p_tenant: tenant, p_id: id, p_data: out });
      return res.status(200).json({ id, status: saved.status, detail: saved.detail });
    }

    throw new RouteError('Unknown action');
  } catch (err) {
    sendError(res, err);
  }
}
