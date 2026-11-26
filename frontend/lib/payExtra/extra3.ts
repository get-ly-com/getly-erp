import { createHmac, randomBytes, randomUUID } from 'crypto';
import { RouteError, back, decimal, json, minor, providerError, providerFetch } from '@/lib/payAdapters';
import type { Checked, Ctx } from '@/lib/payAdapters';
import type { ExtraAdapter } from '@/lib/payExtra/types';

// Peach Payments, OPay and Ozow. Each company connects its OWN account: the secret comes from Vault (ctx.secret),
// the rest from ctx.config (see lib/gatewaySpecs/extra3.ts). Status is always polled from the gateway's own API;
// a browser redirect is never trusted.

const pending = (detail: string | null = null): Checked => ({ status: 'pending', detail });
const done = (provider_ref: string, pay_url: string) => ({ status: 'pending' as const, provider_ref, pay_url, detail: null });

const need = (ctx: Ctx, key: string, label: string) => {
  const v = String(ctx.config?.[key] ?? '').trim();
  if (!v) throw new RouteError(`Add your ${label} in Shop settings`);
  return v;
};
const secretOf = (ctx: Ctx, name: string) => {
  const s = String(ctx.secret || '').trim();
  if (!s) throw new RouteError(`Add your ${name} in Shop settings`);
  return s;
};
const enc = encodeURIComponent;
const alnum = (s: string) => String(s || '').replace(/[^A-Za-z0-9]/g, '');
const rand = (n: number) => randomBytes(n).toString('hex').slice(0, n);


// ---- Peach Payments Hosted Checkout V2 (South Africa, Kenya, Mauritius) --------------------------------------
// OAuth token from the dashboard auth service (clientId + clientSecret + merchantId), then POST /v2/checkout returns
// checkoutId + redirectUrl; GET /v2/checkout/{checkoutId}/status gives the result code. Peach only accepts checkout
// requests whose Referer is an allowlisted domain (Dashboard → Checkout → Allowlisted domains), so we send the app origin.
const PEACH_CURRENCIES = new Set(['ZAR', 'USD', 'KES', 'MUR', 'GBP', 'EUR']);
const peachHosts = (ctx: Ctx) => (ctx.mode === 'live'
  ? { auth: 'https://dashboard.peachpayments.com', api: 'https://secure.peachpayments.com' }
  : { auth: 'https://sandbox-dashboard.peachpayments.com', api: 'https://testsecure.peachpayments.com' });
async function peachToken(ctx: Ctx) {
  const clientSecret = secretOf(ctx, 'Peach Payments client secret');
  const clientId = need(ctx, 'client_id', 'Peach Payments client ID');
  const merchantId = need(ctx, 'merchant_id', 'Peach Payments merchant ID');
  const r = await providerFetch(`${peachHosts(ctx).auth}/api/oauth/token`, {
    method: 'POST', headers: json({}), body: JSON.stringify({ clientId, clientSecret, merchantId })
  });
  if (!r.ok || !r.json?.access_token) throw peachError(r);
  return r.json.access_token as string;
}
const peachError = (r: { status: number; json: any }) => {
  const msg = r.json?.result?.description || r.json?.message;
  if (r.status === 401 || r.status === 403) return new RouteError('Peach Payments refused the credentials. Check the client ID, client secret and merchant ID in Shop settings.', 502);
  if (r.status === 404 && !msg) return new RouteError('Peach Payments did not recognise the entity ID. Check it in Shop settings.', 502);
  if (msg) return new RouteError(`Peach Payments said: ${String(msg).slice(0, 200)}`, 502);
  return providerError('Peach Payments', r);
};
// Peach (OPPWA) result code groups
const PEACH_OK = /^(000\.000\.|000\.100\.1|000\.[36]|000\.400\.[1][12]0)/;
const PEACH_REVIEW = /^(000\.400\.0[^3]|000\.400\.100)/;
const PEACH_WAIT = /^(000\.200|800\.400\.5|100\.400\.500)/;

const peach: ExtraAdapter = {
  async start(ctx, input) {
    if (!PEACH_CURRENCIES.has(input.currency)) throw new RouteError('Peach Payments Checkout takes ZAR, USD, KES, MUR, GBP or EUR. Change the shop currency.');
    const entityId = need(ctx, 'entity_id', 'Peach Payments entity ID');
    const token = await peachToken(ctx);
    // merchantTransactionId must be 8 to 16 characters and unique per transaction
    const mtid = (alnum(input.reference).slice(-10) + rand(16)).slice(0, 16);
    const body = new URLSearchParams({
      'authentication.entityId': entityId,
      merchantTransactionId: mtid,
      amount: Number(input.amount).toFixed(2),
      currency: input.currency,
      paymentType: 'DB',
      nonce: randomUUID().replace(/-/g, ''),
      shopperResultUrl: back(input),
      merchantInvoiceId: input.reference.slice(0, 255)
    });
    const origin = String(input.origin || '').replace(/\/+$/, '');
    const r = await providerFetch(`${peachHosts(ctx).api}/v2/checkout`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json', ...(origin ? { Referer: origin, Origin: origin } : {}) },
      body: body.toString()
    });
    if (!r.ok || !r.json?.checkoutId || !r.json?.redirectUrl) throw peachError(r);
    return done(String(r.json.checkoutId), r.json.redirectUrl);
  },
  async check(ctx, ref) {
    const token = await peachToken(ctx);
    const r = await providerFetch(`${peachHosts(ctx).api}/v2/checkout/${enc(ref)}/status`, { headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' } });
    if (!r.ok) throw peachError(r);
    const code = String(r.json?.result?.code || '');
    const text = r.json?.result?.description ? String(r.json.result.description).slice(0, 160) : null;
    if (!code || !r.json?.id) return pending();                                   // checkout created, nothing paid yet
    if (PEACH_OK.test(code)) return { status: 'approved', detail: null };          // paymentType DB = captured debit
    if (PEACH_REVIEW.test(code)) return pending('Paid but held for manual review in Peach Payments');
    if (PEACH_WAIT.test(code)) return pending(text);
    if (code.startsWith('100.396.')) return { status: 'cancelled', detail: text };  // cancelled by the shopper
    return { status: 'declined', detail: text };
  }
};


// ---- OPay Cashier (Nigeria, Egypt) ------------------------------------------------------------------------------
// cashier/create with the public key as Bearer returns orderNo + cashierUrl; cashier/status is signed with
// HMAC-SHA512 of the exact JSON body using the secret (private) key. Nigeria and Egypt use different hosts.
const OPAY_HOSTS: Record<string, { test: string; live: string; currency: string }> = {
  NG: { test: 'https://testapi.opaycheckout.com', live: 'https://liveapi.opaycheckout.com', currency: 'NGN' },
  EG: { test: 'https://sandboxapi.opaycheckout.com', live: 'https://api.opaycheckout.com', currency: 'EGP' }
};
const opayCountry = (ctx: Ctx) => {
  const c = String(ctx.config?.country || 'NG').trim().toUpperCase();
  if (!OPAY_HOSTS[c]) throw new RouteError('Choose the OPay account country (Nigeria or Egypt) in Shop settings');
  return c;
};
const opayBase = (ctx: Ctx, country: string) => (ctx.mode === 'live' ? OPAY_HOSTS[country].live : OPAY_HOSTS[country].test);
const opayError = (r: { status: number; json: any }) => {
  const code = String(r.json?.code || '');
  if (code === '02000' || r.status === 401 || r.status === 403) return new RouteError('OPay refused the keys. Check the merchant ID, public key and secret key in Shop settings.', 502);
  if (r.json?.message) return new RouteError(`OPay said: ${String(`${r.json.message}${code ? ` (${code})` : ''}`).slice(0, 200)}`, 502);
  return providerError('OPay', r);
};

const opay: ExtraAdapter = {
  async start(ctx, input) {
    const country = opayCountry(ctx);
    if (input.currency !== OPAY_HOSTS[country].currency) throw new RouteError(`OPay ${country === 'NG' ? 'Nigeria takes NGN' : 'Egypt takes EGP'}. Change the shop currency.`);
    const merchantId = need(ctx, 'merchant_id', 'OPay merchant ID');
    const publicKey = need(ctx, 'public_key', 'OPay public key');
    const total = minor(input.amount, input.currency);
    const reference = (alnum(input.reference).slice(0, 24) + rand(8));
    const name = (input.description || 'Payment').slice(0, 100);
    const r = await providerFetch(`${opayBase(ctx, country)}/api/v1/international/cashier/create`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${publicKey}`, MerchantId: merchantId }),
      body: JSON.stringify({
        reference, country,
        amount: { total, currency: input.currency },
        returnUrl: back(input), cancelUrl: back(input),
        expireAt: 30,
        ...(input.ip ? { userClientIP: input.ip } : {}),
        product: { name, description: name },
        ...(country === 'EG' ? { productList: [{ productId: reference, name, description: name, price: total, quantity: 1 }] } : {}),
        ...(input.customer_email || input.customer_name || input.phone ? { userInfo: {
          ...(input.customer_email ? { userEmail: input.customer_email } : {}),
          ...(input.customer_name ? { userName: input.customer_name.slice(0, 100) } : {}),
          ...(input.phone ? { userMobile: String(input.phone).replace(/[^\d+]/g, '') } : {})
        } } : {})
      })
    });
    const d = r.json?.data;
    if (!r.ok || String(r.json?.code) !== '00000' || !d?.orderNo || !d?.cashierUrl) throw opayError(r);
    return done(String(d.orderNo), d.cashierUrl);
  },
  async check(ctx, ref) {
    const country = opayCountry(ctx);
    const merchantId = need(ctx, 'merchant_id', 'OPay merchant ID');
    const secret = secretOf(ctx, 'OPay secret key');
    const body = JSON.stringify({ orderNo: ref, country });
    const signature = createHmac('sha512', secret).update(body).digest('hex');
    const r = await providerFetch(`${opayBase(ctx, country)}/api/v1/international/cashier/status`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${signature}`, MerchantId: merchantId }), body
    });
    if (String(r.json?.code) === '02006') return pending();
    if (!r.ok || String(r.json?.code) !== '00000') throw opayError(r);
    const d = r.json?.data || {};
    const s = String(d.status || '').toUpperCase();
    const why = d.failureReason ? String(d.failureReason).slice(0, 160) : null;
    if (s === 'SUCCESS' && !d.isVoided) return { status: 'approved', detail: null };
    if (s === 'SUCCESS') return { status: 'cancelled', detail: 'The payment was voided' };
    if (s === 'FAIL') return { status: 'declined', detail: why };
    if (s === 'CLOSE') return { status: 'cancelled', detail: why || 'The cashier order was closed or expired' };
    return pending();                                                               // INITIAL, PENDING
  }
};


// ---- Ozow One API (South Africa) --------------------------------------------------------------------------------
// client_credentials token (scope payments) → POST /v1/payments returns id + redirectUrl; GET /v1/payments/{id}/transactions
// lists the attempts (status Successful = paid). Staging is a separate host with its own credentials.
const ozowBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://one.ozow.com/v1' : 'https://stagingone.ozow.com/v1');
const ozowError = (r: { status: number; json: any }) => {
  if (r.status === 401 || r.status === 403) return new RouteError('Ozow refused the credentials. Check the client ID, client secret and site code in Shop settings.', 502);
  const msg = r.json?.detail || r.json?.title || r.json?.error_description;
  if (msg) return new RouteError(`Ozow said: ${String(msg).slice(0, 200)}`, 502);
  return providerError('Ozow', r);
};
async function ozowToken(ctx: Ctx) {
  const clientSecret = secretOf(ctx, 'Ozow client secret');
  const clientId = need(ctx, 'client_id', 'Ozow client ID');
  const r = await providerFetch(`${ozowBase(ctx)}/token`, {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: new URLSearchParams({ client_id: clientId, client_secret: clientSecret, scope: 'payments', grant_type: 'client_credentials' }).toString()
  });
  if (!r.ok || !r.json?.access_token) throw ozowError(r);
  return r.json.access_token as string;
}
const ymd = (d: Date) => d.toISOString().slice(0, 10);

const ozow: ExtraAdapter = {
  async start(ctx, input) {
    if (input.currency !== 'ZAR') throw new RouteError('Ozow takes payments in South African rand (ZAR). Set the shop currency to ZAR.');
    if (input.amount < 0.01) throw new RouteError('Ozow needs at least R0.01');
    const siteCode = need(ctx, 'site_code', 'Ozow site code');
    const token = await ozowToken(ctx);
    const r = await providerFetch(`${ozowBase(ctx)}/payments`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${token}`, 'Idempotency-Key': randomUUID() }),
      body: JSON.stringify({
        siteCode, region: 'ZA',
        amount: { currency: 'ZAR', value: Number(decimal(input.amount, 'ZAR')) },
        merchantReference: input.reference.slice(0, 50),
        expireAt: new Date(Date.now() + 24 * 3600 * 1000).toISOString(),
        returnUrl: back(input),
        ...(input.customer_email ? { payer: { id: input.customer_email.slice(0, 50), name: String(input.customer_name || input.customer_email).slice(0, 200), email: input.customer_email } } : {})
      })
    });
    if (!r.ok || !r.json?.id || !r.json?.redirectUrl) throw ozowError(r);
    return done(String(r.json.id), r.json.redirectUrl);
  },
  async check(ctx, ref) {
    const token = await ozowToken(ctx);
    const base = ozowBase(ctx);
    const headers = { Authorization: `Bearer ${token}`, Accept: 'application/json' };
    const from = ymd(new Date(Date.now() - 90 * 86400 * 1000));
    const to = ymd(new Date(Date.now() + 86400 * 1000));
    const r = await providerFetch(`${base}/payments/${enc(ref)}/transactions?fromDate=${from}&toDate=${to}&limit=50`, { headers });
    if (!r.ok) throw ozowError(r);
    const tx: any[] = Array.isArray(r.json?.results) ? r.json.results : [];
    const states = tx.map((t) => String(t.status || '').toLowerCase());
    if (states.includes('successful')) return { status: 'approved', detail: null };
    if (states.includes('refunded')) return { status: 'cancelled', detail: 'The payment was refunded' };
    const lastError = tx.find((t) => String(t.status || '').toLowerCase() === 'error');
    // No successful attempt: an expired payment link is final, otherwise the customer can still pay
    const p = await providerFetch(`${base}/payments/${enc(ref)}`, { headers });
    if (p.ok && String(p.json?.status || '').toLowerCase() === 'expired') {
      return lastError ? { status: 'declined', detail: lastError.reason ? String(lastError.reason).slice(0, 160) : 'The payment failed' } : { status: 'cancelled', detail: 'The payment link expired' };
    }
    if (states.includes('pending')) return pending('The bank is still confirming the payment');
    if (lastError) return pending(lastError.reason ? `Last attempt failed: ${String(lastError.reason).slice(0, 120)}` : 'The last attempt failed; the customer can try again');
    return pending();
  }
};


// Craftgate and Kashier are not built in this file: the first three gateways on the list fitted the server-only rule.

export const ADAPTERS: Record<string, ExtraAdapter> = { peach, opay, ozow };
