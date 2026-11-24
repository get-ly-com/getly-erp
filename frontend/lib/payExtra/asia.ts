import { createHash, createHmac, randomUUID } from 'crypto';
import { RouteError, back, basic, decimal, json, minor, providerError, providerFetch } from '@/lib/payAdapters';
import type { Checked, Ctx, Started } from '@/lib/payAdapters';
import type { ExtraAdapter } from '@/lib/payExtra/types';

// Asia gateways (India, Philippines, Thailand, Taiwan, Vietnam, Pakistan, Nepal, Indonesia).
// Each company connects its OWN gateway account; the one secret comes from Vault as ctx.secret and
// non-secret ids from ctx.config. Every start() returns a hosted page; every check() asks the gateway.

const pending = (provider_ref: string, pay_url: string): Started => ({ status: 'pending', provider_ref, pay_url, detail: null });
const done = (status: Checked['status'], detail: string | null = null): Checked => ({ status, detail });
const cfg = (ctx: Ctx, key: string, label: string) => {
  const v = String(ctx.config?.[key] ?? '').trim();
  if (!v) throw new RouteError(`Add your ${label} in Shop settings`);
  return v;
};
const key = (ctx: Ctx, label: string) => {
  const v = String(ctx.secret || '').trim();
  if (!v) throw new RouteError(`Add your ${label} in Shop settings`);
  return v;
};
const onlyCurrency = (currency: string, want: string, name: string, longName: string) => {
  if (currency !== want) throw new RouteError(`${name} takes payments in ${longName} (${want}). Invoice this customer in ${want}.`);
};
const clean = (s: string, max: number, extra = '') => String(s || '').replace(new RegExp(`[^A-Za-z0-9${extra}]`, 'g'), '').slice(0, max);
const form = (fields: Record<string, string | number | undefined>) =>
  new URLSearchParams(Object.entries(fields).filter(([, v]) => v !== undefined && v !== '').map(([k, v]) => [k, String(v)])).toString();
const digits = (raw?: string) => String(raw || '').replace(/\D/g, '');


// ---- Cashfree Payments (India): Payment Links API, which returns a hosted link_url --------------------
// Create Order only returns a payment_session_id for their JS SDK, so links are the server-only route.
const CASHFREE_VERSION = '2025-01-01';
const cashfreeBase = (mode: string) => (mode === 'live' ? 'https://api.cashfree.com/pg' : 'https://sandbox.cashfree.com/pg');
const cashfreeHeaders = (ctx: Ctx) => json({ 'x-client-id': cfg(ctx, 'app_id', 'Cashfree App ID'), 'x-client-secret': key(ctx, 'Cashfree secret key'), 'x-api-version': CASHFREE_VERSION });
const indianPhone = (raw?: string) => {
  const d = digits(raw);
  if (/^91\d{10}$/.test(d)) return d.slice(2);
  if (/^0\d{10}$/.test(d)) return d.slice(1);
  return d;
};

const cashfree: ExtraAdapter = {
  async start(ctx, input) {
    const phone = indianPhone(input.phone);
    if (!phone) throw new RouteError('Cashfree needs the customer’s mobile number. Add it to the customer first.');
    const linkId = clean(input.reference, 50, '_-');
    const r = await providerFetch(`${cashfreeBase(ctx.mode)}/links`, {
      method: 'POST', headers: { ...cashfreeHeaders(ctx), 'x-idempotency-key': linkId },
      body: JSON.stringify({
        link_id: linkId, link_amount: Number(input.amount.toFixed(2)), link_currency: input.currency,
        link_purpose: (input.description || linkId).slice(0, 500),
        customer_details: { customer_phone: phone, ...(input.customer_email ? { customer_email: input.customer_email } : {}), ...(input.customer_name ? { customer_name: input.customer_name.slice(0, 100) } : {}) },
        link_meta: { return_url: back(input) },
        link_notify: { send_sms: false, send_email: false }
      })
    });
    if (!r.ok || !r.json?.link_url) throw providerError('Cashfree', r);
    return pending(r.json.link_id || linkId, r.json.link_url);
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${cashfreeBase(ctx.mode)}/links/${encodeURIComponent(ref)}`, { headers: cashfreeHeaders(ctx) });
    if (!r.ok) throw providerError('Cashfree', r);
    const s = String(r.json?.link_status || '').toUpperCase();
    if (s === 'PAID') return done('approved');
    if (s === 'EXPIRED') return done('cancelled', 'The payment link expired');
    if (s === 'CANCELLED') return done('cancelled');
    return done('pending');
  }
};


// ---- Instamojo (India): v2 OAuth (client credentials) + payment requests --------------------------------
// Instamojo test server was deprecated; use live API with test credentials (requires actual sandbox account)
const instamojoBase = (mode: string) => 'https://api.instamojo.com';
async function instamojoToken(ctx: Ctx) {
  const r = await providerFetch(`${instamojoBase(ctx.mode)}/oauth2/token/`, {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: form({ grant_type: 'client_credentials', client_id: cfg(ctx, 'client_id', 'Instamojo client ID'), client_secret: key(ctx, 'Instamojo client secret') })
  });
  if (!r.ok || !r.json?.access_token) throw providerError('Instamojo', r);
  return r.json.access_token as string;
}

const instamojo: ExtraAdapter = {
  async start(ctx, input) {
    onlyCurrency(input.currency, 'INR', 'Instamojo', 'Indian rupees');
    if (input.amount < 9) throw new RouteError('Instamojo needs an amount of at least ₹9');
    const token = await instamojoToken(ctx);
    const r = await providerFetch(`${instamojoBase(ctx.mode)}/v2/payment_requests/`, {
      method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
      body: form({
        amount: input.amount.toFixed(2), purpose: (input.description || input.reference).slice(0, 30),
        buyer_name: input.customer_name?.slice(0, 100), email: input.customer_email, phone: digits(input.phone) || undefined,
        redirect_url: back(input), allow_repeated_payments: 'false', send_email: 'false', send_sms: 'false'
      })
    });
    if (!r.ok || !r.json?.id || !r.json?.longurl) throw providerError('Instamojo', r);
    return pending(r.json.id, r.json.longurl);
  },
  async check(ctx, ref) {
    const token = await instamojoToken(ctx);
    const r = await providerFetch(`${instamojoBase(ctx.mode)}/v2/payment_requests/${encodeURIComponent(ref)}/`, { headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' } });
    if (!r.ok) throw providerError('Instamojo', r);
    const s = String(r.json?.status || '').toLowerCase();
    if (s === 'completed') return done('approved');
    if (s === 'expired') return done('cancelled', 'The payment request expired');
    return done('pending');
  }
};


// ---- PhonePe PG Standard Checkout v2 (India): OAuth token, then /checkout/v2/pay --------------------------
const phonepe_ = (mode: string) => (mode === 'live'
  ? { token: 'https://api.phonepe.com/apis/identity-manager/v1/oauth/token', pg: 'https://api.phonepe.com/apis/pg' }
  : { token: 'https://api-preprod.phonepe.com/apis/pg-sandbox/v1/oauth/token', pg: 'https://api-preprod.phonepe.com/apis/pg-sandbox' });
async function phonepeToken(ctx: Ctx) {
  const r = await providerFetch(phonepe_(ctx.mode).token, {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: form({ client_id: cfg(ctx, 'client_id', 'PhonePe client ID'), client_version: cfg(ctx, 'client_version', 'PhonePe client version'), client_secret: key(ctx, 'PhonePe client secret'), grant_type: 'client_credentials' })
  });
  if (!r.ok || !r.json?.access_token) throw providerError('PhonePe', r);
  return r.json.access_token as string;
}

const phonepe: ExtraAdapter = {
  async start(ctx, input) {
    onlyCurrency(input.currency, 'INR', 'PhonePe', 'Indian rupees');
    const orderId = clean(input.reference, 63, '_-');
    const token = await phonepeToken(ctx);
    const r = await providerFetch(`${phonepe_(ctx.mode).pg}/checkout/v2/pay`, {
      method: 'POST', headers: json({ Authorization: `O-Bearer ${token}` }),
      body: JSON.stringify({
        merchantOrderId: orderId, amount: minor(input.amount, 'INR'), expireAfter: 3600,
        paymentFlow: { type: 'PG_CHECKOUT', message: (input.description || '').slice(0, 100), merchantUrls: { redirectUrl: back(input) } }
      })
    });
    if (!r.ok || !r.json?.redirectUrl) throw providerError('PhonePe', r);
    return pending(orderId, r.json.redirectUrl);
  },
  async check(ctx, ref) {
    const token = await phonepeToken(ctx);
    const r = await providerFetch(`${phonepe_(ctx.mode).pg}/checkout/v2/order/${encodeURIComponent(ref)}/status?details=false`, { headers: json({ Authorization: `O-Bearer ${token}` }) });
    if (!r.ok) throw providerError('PhonePe', r);
    const s = String(r.json?.state || '').toUpperCase();
    if (s === 'COMPLETED') return done('approved');
    if (s === 'FAILED') return done('failed', r.json?.errorCode || null);
    return done('pending');
  }
};


// ---- Opn Payments / Omise (Thailand, Japan, Singapore, Malaysia): single-use payment Links ---------------
// One host for both modes; the secret key itself is test (skey_test_) or live (skey_).
const OMISE = 'https://api.omise.co';
const opnKey = (ctx: Ctx) => {
  const k = key(ctx, 'Opn secret key');
  const isTest = k.startsWith('skey_test_');
  if (!k.startsWith('skey_')) throw new RouteError('Paste your Opn secret key (it starts with skey_), not the public key');
  if (ctx.mode === 'test' && !isTest) throw new RouteError('Test mode needs your Opn test secret key (skey_test_…)');
  if (ctx.mode === 'live' && isTest) throw new RouteError('Live mode needs your Opn live secret key, not the test one');
  return k;
};

const opn: ExtraAdapter = {
  async start(ctx, input) {
    const r = await providerFetch(`${OMISE}/links`, {
      method: 'POST', headers: { Authorization: basic(opnKey(ctx), ''), 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
      body: form({
        amount: minor(input.amount, input.currency), currency: input.currency.toLowerCase(),
        title: (input.description || input.reference).slice(0, 255), description: `${input.reference} ${input.description || ''}`.trim().slice(0, 255),
        multiple: 'false'
      })
    });
    if (!r.ok || !r.json?.id || !r.json?.payment_uri) throw providerError('Opn', r);
    return pending(r.json.id, r.json.payment_uri);
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${OMISE}/links/${encodeURIComponent(ref)}`, { headers: { Authorization: basic(opnKey(ctx), ''), Accept: 'application/json' } });
    if (!r.ok) throw providerError('Opn', r);
    const list = r.json?.charges;
    const charges: any[] = Array.isArray(list) ? list : Array.isArray(list?.data) ? list.data : [];
    if (charges.some((c) => c?.status === 'successful' || c?.paid === true)) return done('approved');
    return done('pending');   // failed or expired tries leave a single-use link open for another try
  }
};


// ---- Dragonpay (Philippines): Payment Switch REST v1, Basic merchantId:API key ---------------------------
// The browser return URL is the one registered with Dragonpay; we poll the status.
const dragonpayBase = (mode: string) => (mode === 'live' ? 'https://gw.dragonpay.ph/api/collect/v1' : 'https://test.dragonpay.ph/api/collect/v1');
const dragonpayAuth = (ctx: Ctx) => basic(cfg(ctx, 'merchant_id', 'Dragonpay merchant ID'), key(ctx, 'Dragonpay API key'));

const dragonpay: ExtraAdapter = {
  async start(ctx, input) {
    if (input.currency !== 'PHP' && input.currency !== 'USD') throw new RouteError('Dragonpay takes PHP or USD. Invoice this customer in one of those.');
    const email = input.customer_email || String(ctx.config?.email || '');
    if (!email) throw new RouteError('Dragonpay needs an email address. Add the customer’s email, or a fallback email in Shop settings.');
    const txnid = clean(input.reference, 40, '-');
    const r = await providerFetch(`${dragonpayBase(ctx.mode)}/${encodeURIComponent(txnid)}/post`, {
      method: 'POST', headers: json({ Authorization: dragonpayAuth(ctx) }),
      body: JSON.stringify({
        Amount: Number(input.amount.toFixed(2)), Currency: input.currency, Description: (input.description || txnid).slice(0, 128), Email: email.slice(0, 40),
        ...(input.phone ? { MobileNo: digits(input.phone).slice(0, 20) } : {}), ...(input.ip ? { IpAddress: input.ip } : {})
      })
    });
    if (!r.ok || r.json?.Status !== 'S' || !r.json?.Url) throw providerError('Dragonpay', { status: r.status, json: { message: r.json?.Message, ...r.json } });
    return pending(txnid, r.json.Url);
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${dragonpayBase(ctx.mode)}/txnid/${encodeURIComponent(ref)}`, { headers: json({ Authorization: dragonpayAuth(ctx) }) });
    if (r.status === 404) return done('pending');
    if (!r.ok) throw providerError('Dragonpay', r);
    const s = String(r.json?.Status || '').toUpperCase();
    if (s === 'S') return done('approved');
    if (s === 'F') return done('failed', r.json?.ProcMsg || null);
    if (s === 'V') return done('cancelled', 'Voided');
    return done('pending');   // P pending, U unknown
  }
};


// ---- Maya Checkout (Philippines): create with the PUBLIC key, check with the SECRET key ------------------
const mayaBase = (mode: string) => (mode === 'live' ? 'https://pg.paymaya.com' : 'https://pg-sandbox.paymaya.com');

const maya: ExtraAdapter = {
  async start(ctx, input) {
    const rrn = clean(input.reference, 36, '_-');
    const url = back(input);
    const [firstName, ...rest] = String(input.customer_name || '').trim().split(/\s+/);
    const buyer = input.customer_name || input.customer_email || input.phone ? {
      ...(firstName ? { firstName, lastName: rest.join(' ') || firstName } : {}),
      contact: { ...(input.customer_email ? { email: input.customer_email } : {}), ...(input.phone ? { phone: String(input.phone) } : {}) }
    } : undefined;
    const r = await providerFetch(`${mayaBase(ctx.mode)}/checkout/v1/checkouts`, {
      method: 'POST', headers: json({ Authorization: basic(cfg(ctx, 'public_key', 'Maya public key'), '') }),
      body: JSON.stringify({
        totalAmount: { value: Number(input.amount.toFixed(2)), currency: input.currency },
        requestReferenceNumber: rrn,
        items: [{ name: (input.description || rrn).slice(0, 100), quantity: 1, totalAmount: { value: Number(input.amount.toFixed(2)) } }],
        redirectUrl: { success: url, failure: url, cancel: url },
        ...(buyer ? { buyer } : {})
      })
    });
    if (!r.ok || !r.json?.redirectUrl) throw providerError('Maya', r);
    return pending(rrn, r.json.redirectUrl);
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${mayaBase(ctx.mode)}/payments/v1/payment-rrns/${encodeURIComponent(ref)}`, { headers: json({ Authorization: basic(key(ctx, 'Maya secret key'), '') }) });
    if (r.status === 404) return done('pending');
    if (!r.ok) throw providerError('Maya', r);
    const payments: any[] = Array.isArray(r.json) ? r.json : Array.isArray(r.json?.data) ? r.json.data : [];
    if (payments.some((p) => p?.isPaid === true || p?.status === 'PAYMENT_SUCCESS')) return done('approved');
    const latest = [...payments].sort((a, b) => String(b?.createdAt || '').localeCompare(String(a?.createdAt || '')))[0];
    const s = String(latest?.status || '');
    if (s === 'PAYMENT_EXPIRED') return done('cancelled', 'The checkout expired');
    if (s === 'PAYMENT_CANCELLED' || s === 'VOIDED') return done('cancelled');
    if (s === 'PAYMENT_FAILED' || s === 'AUTH_FAILED') return done('failed', latest?.errorMessage || null);
    return done('pending');
  }
};


// ---- LINE Pay Online API v3 (Taiwan, Thailand): Request, then Confirm once the customer approves ---------
// LINE Pay's transactionId is a 19-digit number that JSON.parse would round, so these calls read the raw
// text and quote it first (same timeout and no-redirect rules as providerFetch).
const linepayBase = (mode: string) => (mode === 'live' ? 'https://api-pay.line.me' : 'https://sandbox-api-pay.line.me');
async function linepayCall(ctx: Ctx, method: 'GET' | 'POST', path: string, payload?: Record<string, unknown>) {
  const channelId = cfg(ctx, 'channel_id', 'LINE Pay channel ID');
  const secret = key(ctx, 'LINE Pay channel secret');
  const body = payload ? JSON.stringify(payload) : '';
  const nonce = randomUUID();
  const signature = createHmac('sha256', secret).update(`${secret}${path}${body}${nonce}`).digest('base64');
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 40000);   // LINE Pay asks for a 40s read timeout on confirm
  try {
    const response = await fetch(`${linepayBase(ctx.mode)}${path}`, {
      method, signal: controller.signal, redirect: 'error',
      headers: { 'Content-Type': 'application/json', 'X-LINE-ChannelId': channelId, 'X-LINE-Authorization-Nonce': nonce, 'X-LINE-Authorization': signature },
      ...(payload ? { body } : {})
    });
    const text = (await response.text()).replace(/"transactionId"\s*:\s*(\d+)/g, '"transactionId":"$1"');
    let parsed: any = null;
    try { parsed = JSON.parse(text); } catch { /* not JSON */ }
    return { ok: response.ok, status: response.status, json: parsed };
  } catch (err: any) {
    throw new RouteError(err?.name === 'AbortError' ? 'The payment provider took too long to answer' : 'The payment provider couldn’t be reached', 502);
  } finally {
    clearTimeout(timer);
  }
}
const linepayError = (r: { status: number; json: any }) => providerError('LINE Pay', { status: r.status, json: { message: r.json?.returnMessage ? `${r.json.returnMessage} (${r.json.returnCode})` : undefined, ...r.json } });

const linepay: ExtraAdapter = {
  async start(ctx, input) {
    if (!['TWD', 'THB', 'USD'].includes(input.currency)) throw new RouteError('LINE Pay takes TWD, THB or USD. Invoice this customer in one of those.');
    const amount = Number(decimal(input.amount, input.currency));
    const orderId = clean(input.reference, 100, '_-');
    const url = back(input);
    const r = await linepayCall(ctx, 'POST', '/v3/payments/request', {
      amount, currency: input.currency, orderId,
      packages: [{ id: orderId.slice(0, 50), amount, name: (ctx.company || 'Order').slice(0, 100), products: [{ name: (input.description || orderId).slice(0, 4000), quantity: 1, price: amount }] }],
      redirectUrls: { confirmUrl: url, cancelUrl: url }
    });
    const tx = r.json?.info?.transactionId;
    if (!r.ok || r.json?.returnCode !== '0000' || !tx || !r.json?.info?.paymentUrl?.web) throw linepayError(r);
    // Confirm needs the same amount and currency, so they travel in the reference
    return pending(`${tx}~${amount}~${input.currency}`, r.json.info.paymentUrl.web);
  },
  async check(ctx, ref) {
    const [tx, amount, currency] = ref.split('~');
    if (!/^\d+$/.test(tx || '')) throw new RouteError('That LINE Pay payment reference isn’t valid');
    const r = await linepayCall(ctx, 'GET', `/v3/payments/requests/${tx}/check`);
    if (!r.ok) throw linepayError(r);
    const code = String(r.json?.returnCode || '');
    if (code === '0123') return done('approved');
    if (code === '0121') return done('cancelled', 'The customer cancelled or the payment timed out');
    if (code === '0122') return done('failed');
    if (code === '0110') {
      // The customer approved: capture it now
      const c = await linepayCall(ctx, 'POST', `/v3/payments/${tx}/confirm`, { amount: Number(amount), currency });
      if (c.ok && c.json?.returnCode === '0000') return done('approved');
      return done('pending', c.json?.returnMessage || null);
    }
    return done('pending');   // 0000: waiting for the customer
  }
};


// ---- ZaloPay (Vietnam): /v2/create with an HMAC (key1) mac, then /v2/query -----------------------------
const zalopayBase = (mode: string) => (mode === 'live' ? 'https://openapi.zalopay.vn' : 'https://sb-openapi.zalopay.vn');
const vnDate = () => new Date(Date.now() + 7 * 3600_000).toISOString().slice(2, 10).replace(/-/g, '');   // yymmdd, GMT+7

const zalopay: ExtraAdapter = {
  async start(ctx, input) {
    onlyCurrency(input.currency, 'VND', 'ZaloPay', 'Vietnamese dong');
    const appId = cfg(ctx, 'app_id', 'ZaloPay app ID');
    const key1 = key(ctx, 'ZaloPay key1');
    const appTransId = `${vnDate()}_${clean(input.reference, 33)}`;
    const appUser = (clean(input.customer_email || input.customer_name || '', 50, '@._-') || 'customer');
    const appTime = String(Date.now());
    const amount = String(Math.round(input.amount));
    const embed = JSON.stringify({ redirecturl: back(input) });
    const item = '[]';
    const mac = createHmac('sha256', key1).update([appId, appTransId, appUser, amount, appTime, embed, item].join('|')).digest('hex');
    const r = await providerFetch(`${zalopayBase(ctx.mode)}/v2/create`, {
      method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
      body: form({ app_id: appId, app_user: appUser, app_trans_id: appTransId, app_time: appTime, amount, item, embed_data: embed,
        description: (input.description || appTransId).slice(0, 256), bank_code: '', mac })
    });
    if (!r.ok || Number(r.json?.return_code) !== 1 || !r.json?.order_url) {
      throw providerError('ZaloPay', { status: r.status, json: { message: r.json?.sub_return_message || r.json?.return_message, ...r.json } });
    }
    return pending(appTransId, r.json.order_url);
  },
  async check(ctx, ref) {
    const appId = cfg(ctx, 'app_id', 'ZaloPay app ID');
    const key1 = key(ctx, 'ZaloPay key1');
    const mac = createHmac('sha256', key1).update(`${appId}|${ref}|${key1}`).digest('hex');
    const r = await providerFetch(`${zalopayBase(ctx.mode)}/v2/query`, {
      method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
      body: form({ app_id: appId, app_trans_id: ref, mac })
    });
    if (!r.ok) throw providerError('ZaloPay', r);
    const code = Number(r.json?.return_code);
    if (code === 1) return done('approved');
    if (code === 2) return done('failed', r.json?.sub_return_message || r.json?.return_message || null);
    return done('pending');   // 3: not paid yet / processing
  }
};


// ---- Safepay (Pakistan): Express Checkout v3 (payment session + 1-hour checkout token) ------------------
const safepay_ = (mode: string) => (mode === 'live'
  ? { api: 'https://api.getsafepay.com', checkout: 'https://getsafepay.com', env: 'production' }
  : { api: 'https://sandbox.api.getsafepay.com', checkout: 'https://sandbox.api.getsafepay.com', env: 'sandbox' });
const safepayHeaders = (ctx: Ctx) => json({ 'X-SFPY-MERCHANT-SECRET': key(ctx, 'Safepay secret key') });
const safepayError = (r: { status: number; json: any }) => providerError('Safepay', { status: r.status, json: { message: (r.json?.status?.errors || []).join('; ') || undefined, ...r.json } });

const safepay: ExtraAdapter = {
  async start(ctx, input) {
    if (input.currency !== 'PKR' && input.currency !== 'USD') throw new RouteError('Safepay takes PKR or USD. Invoice this customer in one of those.');
    const base = safepay_(ctx.mode);
    const s = await providerFetch(`${base.api}/order/payments/v3/`, {
      method: 'POST', headers: safepayHeaders(ctx),
      body: JSON.stringify({
        merchant_api_key: cfg(ctx, 'api_key', 'Safepay API key'), intent: 'CYBERSOURCE', mode: 'payment',
        currency: input.currency, amount: minor(input.amount, input.currency), include_fees: false,
        metadata: { order_id: input.reference.slice(0, 100) }
      })
    });
    const tracker = s.json?.data?.tracker?.token;
    if (!s.ok || !tracker) throw safepayError(s);
    const t = await providerFetch(`${base.api}/client/passport/v1/token`, { method: 'POST', headers: safepayHeaders(ctx) });
    if (!t.ok || typeof t.json?.data !== 'string' || !t.json.data) throw safepayError(t);
    const url = back(input);
    const params = new URLSearchParams({ tbt: t.json.data, tracker, environment: base.env, source: 'hosted', redirect_url: url, cancel_url: url, order_id: input.reference.slice(0, 100) });
    return pending(tracker, `${base.checkout}/embedded/?${params.toString()}`);
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${safepay_(ctx.mode).api}/reporter/api/v1/payments/${encodeURIComponent(ref)}`, { headers: safepayHeaders(ctx) });
    if (r.status === 404) return done('pending');
    if (!r.ok) throw safepayError(r);
    if (r.json?.data?.tracker?.state === 'TRACKER_ENDED') return done('approved');
    return done('pending');
  }
};


// ---- Khalti ePayment (Nepal): initiate -> payment_url, lookup by pidx ------------------------------------
const khaltiBase = (mode: string) => (mode === 'live' ? 'https://khalti.com/api/v2/epayment' : 'https://dev.khalti.com/api/v2/epayment');
const khaltiHeaders = (ctx: Ctx) => json({ Authorization: `Key ${key(ctx, 'Khalti secret key')}` });

const khalti: ExtraAdapter = {
  async start(ctx, input) {
    onlyCurrency(input.currency, 'NPR', 'Khalti', 'Nepalese rupees');
    if (input.amount < 10) throw new RouteError('Khalti needs an amount of at least Rs 10');
    const info = { ...(input.customer_name ? { name: input.customer_name } : {}), ...(input.customer_email ? { email: input.customer_email } : {}), ...(input.phone ? { phone: digits(input.phone) } : {}) };
    const r = await providerFetch(`${khaltiBase(ctx.mode)}/initiate/`, {
      method: 'POST', headers: khaltiHeaders(ctx),
      body: JSON.stringify({
        return_url: back(input), website_url: input.origin, amount: minor(input.amount, 'NPR'),
        purchase_order_id: input.reference.slice(0, 100), purchase_order_name: (input.description || input.reference).slice(0, 100),
        ...(Object.keys(info).length ? { customer_info: info } : {})
      })
    });
    if (!r.ok || !r.json?.pidx || !r.json?.payment_url) throw providerError('Khalti', { status: r.status, json: { message: r.json?.detail || r.json?.error_key, ...r.json } });
    return pending(r.json.pidx, r.json.payment_url);
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${khaltiBase(ctx.mode)}/lookup/`, { method: 'POST', headers: khaltiHeaders(ctx), body: JSON.stringify({ pidx: ref }) });
    const s = String(r.json?.status || '');   // Expired and User canceled come back with HTTP 400
    if (!s) { if (!r.ok) throw providerError('Khalti', { status: r.status, json: { message: r.json?.detail, ...r.json } }); return done('pending'); }
    if (s === 'Completed') return done('approved');
    if (s === 'Expired') return done('cancelled', 'The payment expired');
    if (s === 'User canceled') return done('cancelled', 'The customer cancelled');
    if (s === 'Refunded' || s === 'Partially Refunded') return done('cancelled', s);
    return done('pending');   // Initiated, Pending
  }
};


// ---- DOKU Checkout (Indonesia): HMAC-SHA256 header signature over Client-Id, Request-Id, time, target, digest
const dokuBase = (mode: string) => (mode === 'live' ? 'https://api.doku.com' : 'https://api-sandbox.doku.com');
function dokuHeaders(ctx: Ctx, target: string, body?: string) {
  const clientId = cfg(ctx, 'client_id', 'DOKU client ID');
  const requestId = randomUUID();
  const ts = new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
  const lines = [`Client-Id:${clientId}`, `Request-Id:${requestId}`, `Request-Timestamp:${ts}`, `Request-Target:${target}`];
  if (body !== undefined) lines.push(`Digest:${createHash('sha256').update(body).digest('base64')}`);
  const sig = createHmac('sha256', key(ctx, 'DOKU secret key')).update(lines.join('\n')).digest('base64');
  return json({ 'Client-Id': clientId, 'Request-Id': requestId, 'Request-Timestamp': ts, Signature: `HMACSHA256=${sig}` });
}
const dokuError = (r: { status: number; json: any }) => providerError('DOKU', { status: r.status, json: { message: [].concat(r.json?.error_messages || r.json?.message || []).join('; ') || r.json?.error?.message, ...r.json } });

const doku: ExtraAdapter = {
  async start(ctx, input) {
    onlyCurrency(input.currency, 'IDR', 'DOKU', 'Indonesian rupiah');
    const invoice = clean(input.reference, 64, '_-');
    const target = '/checkout/v1/payment';
    const phone = digits(input.phone);
    const customer = { ...(input.customer_name ? { name: input.customer_name.slice(0, 255) } : {}), ...(input.customer_email ? { email: input.customer_email } : {}), ...(phone ? { phone: phone.slice(0, 16) } : {}) };
    const body = JSON.stringify({
      order: { amount: Math.round(input.amount), invoice_number: invoice, currency: 'IDR', callback_url: back(input), auto_redirect: true },
      payment: { payment_due_date: 60 },
      ...(Object.keys(customer).length ? { customer } : {})
    });
    const r = await providerFetch(`${dokuBase(ctx.mode)}${target}`, { method: 'POST', headers: dokuHeaders(ctx, target, body), body });
    const url = r.json?.response?.payment?.url;
    if (!r.ok || !url) throw dokuError(r);
    return pending(invoice, url);
  },
  async check(ctx, ref) {
    const target = `/orders/v1/status/${encodeURIComponent(ref)}`;
    const r = await providerFetch(`${dokuBase(ctx.mode)}${target}`, { headers: dokuHeaders(ctx, target) });
    if (r.status === 404) return done('pending');   // no channel picked yet
    if (!r.ok) throw dokuError(r);
    const s = String(r.json?.transaction?.status || '').toUpperCase();
    if (s === 'SUCCESS') return done('approved');
    if (s === 'EXPIRED' || String(r.json?.order?.status || '').toUpperCase() === 'ORDER_EXPIRED') return done('cancelled', 'The payment expired');
    if (s === 'REFUNDED' || s === 'VOIDED') return done('cancelled', s.toLowerCase());
    return done('pending');   // PENDING, FAILED (customer can try again), TIMEOUT, REDIRECT
  }
};


// ---- Duitku POP (Indonesia): createInvoice -> paymentUrl; status via transactionStatus (HMAC-SHA256) -------
const duitku_ = (mode: string) => (mode === 'live'
  ? { pop: 'https://api-prod.duitku.com/api/merchant/createInvoice', status: 'https://passport.duitku.com/webapi/api/merchant/transactionStatus' }
  : { pop: 'https://api-sandbox.duitku.com/api/merchant/createInvoice', status: 'https://sandbox.duitku.com/webapi/api/merchant/transactionStatus' });
const duitkuSign = (apiKey: string, text: string) => createHmac('sha256', apiKey).update(text).digest('hex');
const duitkuError = (r: { status: number; json: any }) => providerError('Duitku', { status: r.status, json: { message: r.json?.Message || r.json?.statusMessage, ...r.json } });

const duitku: ExtraAdapter = {
  async start(ctx, input) {
    onlyCurrency(input.currency, 'IDR', 'Duitku', 'Indonesian rupiah');
    if (input.amount < 10000) throw new RouteError('Duitku needs an amount of at least Rp 10,000');
    const merchantCode = cfg(ctx, 'merchant_code', 'Duitku merchant code');
    const apiKey = key(ctx, 'Duitku API key');
    const email = input.customer_email || String(ctx.config?.email || '');
    if (!email) throw new RouteError('Duitku needs an email address. Add the customer’s email, or a fallback email in Shop settings.');
    const ts = String(Date.now());
    const orderId = clean(input.reference, 50, '_-');
    const r = await providerFetch(duitku_(ctx.mode).pop, {
      method: 'POST', headers: json({ 'x-duitku-signature': duitkuSign(apiKey, `${merchantCode}${ts}`), 'x-duitku-timestamp': ts, 'x-duitku-merchantcode': merchantCode }),
      body: JSON.stringify({
        paymentAmount: Math.round(input.amount), merchantOrderId: orderId, productDetails: (input.description || orderId).slice(0, 255), email,
        ...(input.phone ? { phoneNumber: digits(input.phone).slice(0, 50) } : {}),
        ...(input.customer_name ? { customerVaName: input.customer_name.slice(0, 20) } : {}),
        callbackUrl: back(input), returnUrl: back(input), expiryPeriod: 60
      })
    });
    if (!r.ok || !r.json?.paymentUrl) throw duitkuError(r);
    return pending(orderId, r.json.paymentUrl);
  },
  async check(ctx, ref) {
    const merchantCode = cfg(ctx, 'merchant_code', 'Duitku merchant code');
    const r = await providerFetch(duitku_(ctx.mode).status, {
      method: 'POST', headers: json({}),
      body: JSON.stringify({ merchantCode, merchantOrderId: ref, signature: duitkuSign(key(ctx, 'Duitku API key'), `${merchantCode}${ref}`) })
    });
    if (!r.ok) throw duitkuError(r);
    const code = String(r.json?.statusCode || '');
    if (code === '00') return done('approved');
    if (code === '02') return done('failed', r.json?.statusMessage || 'Failed or expired');
    return done('pending');   // 01: in process
  }
};


// senangPay (Malaysia) is not built: it has moved onto the DOKU platform, its legacy payment-page and
// query-order-status docs are gone, the return URL is dashboard-only and the status answer is undocumented.

export const ADAPTERS: Record<string, ExtraAdapter> = {
  cashfree, instamojo, phonepe, opn, dragonpay, maya, linepay, zalopay, safepay, khalti, doku, duitku
};
