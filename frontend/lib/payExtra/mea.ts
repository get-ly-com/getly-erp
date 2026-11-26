import { createHash, createHmac } from 'crypto';
import { RouteError, ZERO_DECIMAL, back, basic, decimal, json, minor, providerError, providerFetch } from '@/lib/payAdapters';
import type { Checked, Ctx, StartInput, Started } from '@/lib/payAdapters';
import type { ExtraAdapter } from '@/lib/payExtra/types';

// Middle East and Africa gateways. Each company connects its OWN account: the secret comes from Vault
// (ctx.secret), the rest from ctx.config (see lib/gatewaySpecs/mea.ts). Status is always polled from the
// gateway's own API; a browser redirect is never trusted.

const pending = (detail: string | null = null): Checked => ({ status: 'pending', detail });
const done = (provider_ref: string, pay_url: string): Started => ({ status: 'pending', provider_ref, pay_url, detail: null });

// Some gateways need two or three secrets: they are saved as one JSON string, e.g. {"api_key":"..","api_password":".."}
function secrets<K extends string>(ctx: Ctx, name: string, keys: K[]): Record<K, string> {
  let v: any = null;
  try { v = JSON.parse(String(ctx.secret || '')); } catch { /* not JSON */ }
  if (!v || typeof v !== 'object' || !keys.every((k) => typeof v[k] === 'string' && v[k].trim())) {
    throw new RouteError(`Re-enter the ${name} keys in Shop settings (${keys.join(', ')})`);
  }
  return Object.fromEntries(keys.map((k) => [k, String(v[k]).trim()])) as Record<K, string>;
}
const need = (ctx: Ctx, key: string, label: string) => {
  const v = String(ctx.config?.[key] ?? '').trim();
  if (!v) throw new RouteError(`Add your ${label} in Shop settings`);
  return v;
};
const secretOf = (ctx: Ctx, name: string) => {
  const s = String(ctx.secret || '').trim();
  if (!s) throw new RouteError(`Add your ${name} key in Shop settings`);
  return s;
};
const splitName = (raw: string | undefined, fallback: string) => {
  const [first, ...rest] = String(raw || fallback).trim().split(/\s+/);
  return { first: (first || fallback).slice(0, 50), last: (rest.join(' ') || first || fallback).slice(0, 50) };
};
const enc = encodeURIComponent;
const wholeOnly = (amount: number, currency: string, name: string) => {
  if (ZERO_DECIMAL.has(currency) && Math.round(amount) !== amount) throw new RouteError(`${name} needs a whole amount in ${currency}`);
};


// ---- MyFatoorah (Kuwait, Saudi Arabia, UAE, Qatar, Bahrain, Oman, Jordan, Egypt) --------------------------
// v2 SendPayment with NotificationOption LNK returns an invoice link; GetPaymentStatus by InvoiceId.
// Each country has its own live portal; every test account uses apitest.
const MYFATOORAH_LIVE: Record<string, string> = {
  kw: 'https://api.myfatoorah.com', ae: 'https://api-ae.myfatoorah.com', sa: 'https://api-sa.myfatoorah.com',
  qa: 'https://api-qa.myfatoorah.com', eg: 'https://api-eg.myfatoorah.com'
};
const myfatoorahBase = (ctx: Ctx) => (ctx.mode === 'live' ? MYFATOORAH_LIVE[String(ctx.config.country || 'kw')] || MYFATOORAH_LIVE.kw : 'https://apitest.myfatoorah.com');
const myfatoorahError = (r: { status: number; json: any }) => {
  const v = r.json?.ValidationErrors?.[0];
  if (r.status === 401 || r.status === 403) return new RouteError('MyFatoorah refused the API token. Check it, and the country portal, in Shop settings.', 502);
  if (v) return new RouteError(`MyFatoorah said: ${String(`${v.Name}: ${v.Error}`).slice(0, 200)}`, 502);
  return new RouteError(`MyFatoorah said: ${String(r.json?.Message || `error ${r.status}`).slice(0, 200)}`, 502);
};

const myfatoorah: ExtraAdapter = {
  async start(ctx, input) {
    const token = secretOf(ctx, 'MyFatoorah API');
    const mobile = String(input.phone || '').replace(/\D/g, '');
    const r = await providerFetch(`${myfatoorahBase(ctx)}/v2/SendPayment`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
      body: JSON.stringify({
        NotificationOption: 'LNK',
        InvoiceValue: Number(decimal(input.amount, input.currency)),
        DisplayCurrencyIso: input.currency,
        CustomerName: String(input.customer_name || ctx.company || 'Customer').slice(0, 100),
        ...(input.customer_email ? { CustomerEmail: input.customer_email } : {}),
        ...(mobile && mobile.length <= 11 ? { CustomerMobile: mobile } : {}),
        CallBackUrl: back(input), ErrorUrl: back(input),
        CustomerReference: input.reference.slice(0, 50),
        UserDefinedField: input.description.slice(0, 100),
        Language: 'en'
      })
    });
    const d = r.json?.Data;
    if (!r.ok || !r.json?.IsSuccess || !d?.InvoiceId || !d?.InvoiceURL) throw myfatoorahError(r);
    return done(String(d.InvoiceId), d.InvoiceURL);
  },
  async check(ctx, ref) {
    const token = secretOf(ctx, 'MyFatoorah API');
    const r = await providerFetch(`${myfatoorahBase(ctx)}/v2/GetPaymentStatus`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
      body: JSON.stringify({ Key: ref, KeyType: 'InvoiceId' })
    });
    if (!r.ok || !r.json?.IsSuccess) throw myfatoorahError(r);
    const d = r.json.Data || {};
    const s = String(d.InvoiceStatus || '');
    if (s === 'Paid') return { status: 'approved', detail: null };
    if (s === 'Canceled') return { status: 'cancelled', detail: 'The invoice expired or was cancelled' };
    const tx: any[] = d.InvoiceTransactions || [];
    const last = tx[tx.length - 1];
    // A failed card attempt: the invoice stays open and the customer can try again
    if (last && String(last.TransactionStatus) === 'Failed') return pending(last.Error ? `Last attempt failed: ${String(last.Error).slice(0, 120)}` : 'The last attempt failed; the customer can try again');
    return pending();
  }
};


// ---- Telr hosted payment page (UAE, Saudi Arabia, Gulf) ------------------------------------------------
// One JSON endpoint: method "create" returns order.ref + order.url, method "check" returns order.status.code.
// Test mode is order.test = "1" on the same endpoint.
const TELR = 'https://secure.telr.com/gateway/order.json';
const telrStore = (ctx: Ctx) => {
  const store = need(ctx, 'store_id', 'Telr store ID');
  if (!/^\d+$/.test(store)) throw new RouteError('The Telr store ID is a number. Check it in Shop settings.');
  return Number(store);
};
const telrError = (r: { status: number; json: any }) => {
  const e = r.json?.error;
  if (e?.message) return new RouteError(`Telr said: ${String(`${e.message}${e.note ? ` (${e.note})` : ''}`).slice(0, 200)}`, 502);
  return providerError('Telr', r);
};

const telr: ExtraAdapter = {
  async start(ctx, input) {
    const authkey = secretOf(ctx, 'Telr authentication');
    const name = splitName(input.customer_name, 'Customer');
    const r = await providerFetch(TELR, {
      method: 'POST', headers: json({}),
      body: JSON.stringify({
        method: 'create', store: telrStore(ctx), authkey, framed: 0,
        order: { cartid: input.reference.slice(0, 63), test: ctx.mode === 'live' ? '0' : '1', amount: decimal(input.amount, input.currency), currency: input.currency, description: input.description.slice(0, 63) },
        return: { authorised: back(input), declined: back(input), cancelled: back(input) },
        ...(input.customer_email || input.customer_name ? { customer: { ...(input.customer_email ? { email: input.customer_email } : {}), ...(input.customer_name ? { name: { forenames: name.first, surname: name.last } } : {}) } } : {})
      })
    });
    if (!r.ok || r.json?.error || !r.json?.order?.ref || !r.json?.order?.url) throw telrError(r);
    return done(r.json.order.ref, r.json.order.url);
  },
  async check(ctx, ref) {
    const authkey = secretOf(ctx, 'Telr authentication');
    const r = await providerFetch(TELR, { method: 'POST', headers: json({}), body: JSON.stringify({ method: 'check', store: telrStore(ctx), authkey, order: { ref } }) });
    if (!r.ok || r.json?.error) throw telrError(r);
    const code = Number(r.json?.order?.status?.code);
    const text = r.json?.order?.status?.text || null;
    if (code === 3) return { status: 'approved', detail: null };                       // Paid (captured sale)
    if (code === 2) return pending('Authorised but not captured yet (or on hold for review). Capture it in Telr.');
    if (code === -3) return { status: 'declined', detail: text };
    if (code === -2) return { status: 'cancelled', detail: null };
    if (code === -1) return { status: 'cancelled', detail: 'The payment page expired' };
    if (code === -4) return { status: 'cancelled', detail: 'The order was replaced' };
    return pending();
  }
};


// ---- Network International N-Genius Online (UAE, Saudi Arabia, region) -----------------------------------
// Service-account API key -> access token (5 minutes) -> order on the outlet; the hosted page is _links.payment.href.
const NGENIUS_LIVE: Record<string, string> = { uae: 'api-gateway.ngenius-payments.com', ksa: 'api-gateway.ksa.ngenius-payments.com' };
const ngeniusBase = (ctx: Ctx) => {
  const host = String(ctx.config.api_host || '').trim().toLowerCase().replace(/^https:\/\//, '').replace(/\/+$/, '');
  if (host) {
    if (!/^api-gateway[a-z0-9.-]*\.ngenius-payments\.com$/.test(host)) throw new RouteError('The N-Genius API host must look like api-gateway.<region>.ngenius-payments.com');
    return `https://${host}`;
  }
  if (ctx.mode !== 'live') return 'https://api-gateway.sandbox.ngenius-payments.com';
  return `https://${NGENIUS_LIVE[String(ctx.config.region || 'uae')] || NGENIUS_LIVE.uae}`;
};
const NG_PAY = 'application/vnd.ni-payment.v2+json';
async function ngeniusToken(ctx: Ctx, base: string) {
  const key = secretOf(ctx, 'N-Genius API');
  const realm = String(ctx.config.realm || '').trim();
  const r = await providerFetch(`${base}/identity/auth/access-token`, {
    method: 'POST',
    headers: { Authorization: `Basic ${key}`, 'Content-Type': 'application/vnd.ni-identity.v1+json', Accept: 'application/vnd.ni-identity.v1+json' },
    ...(realm ? { body: JSON.stringify({ realmName: realm }) } : {})
  });
  if (!r.ok || !r.json?.access_token) throw providerError('N-Genius', r);
  return r.json.access_token as string;
}
const ngeniusOutlet = (ctx: Ctx) => {
  const outlet = need(ctx, 'outlet_ref', 'N-Genius outlet reference');
  if (!/^[A-Za-z0-9-]{8,64}$/.test(outlet)) throw new RouteError('The N-Genius outlet reference looks wrong. Copy it from the portal (Settings → Organisational hierarchy).');
  return outlet;
};

const ngenius: ExtraAdapter = {
  async start(ctx, input) {
    const base = ngeniusBase(ctx);
    const outlet = ngeniusOutlet(ctx);
    const token = await ngeniusToken(ctx, base);
    const name = splitName(input.customer_name, 'Customer');
    const r = await providerFetch(`${base}/transactions/outlets/${enc(outlet)}/orders`, {
      method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': NG_PAY, Accept: NG_PAY },
      body: JSON.stringify({
        action: 'PURCHASE',
        amount: { currencyCode: input.currency, value: minor(input.amount, input.currency) },
        merchantOrderReference: input.reference.slice(0, 64),
        ...(input.customer_email ? { emailAddress: input.customer_email } : {}),
        ...(input.customer_name ? { billingAddress: { firstName: name.first, lastName: name.last } } : {}),
        merchantAttributes: { redirectUrl: back(input), cancelUrl: back(input), skipConfirmationPage: true }
      })
    });
    const url = r.json?._links?.payment?.href;
    if (!r.ok || !r.json?.reference || !url) throw providerError('N-Genius', r);
    return done(r.json.reference, url);
  },
  async check(ctx, ref) {
    const base = ngeniusBase(ctx);
    const outlet = ngeniusOutlet(ctx);
    const token = await ngeniusToken(ctx, base);
    const r = await providerFetch(`${base}/transactions/outlets/${enc(outlet)}/orders/${enc(ref)}`, { headers: { Authorization: `Bearer ${token}`, Accept: NG_PAY } });
    if (!r.ok) throw providerError('N-Genius', r);
    const states = ((r.json?._embedded?.payment || []) as any[]).map((p) => String(p.state || '').toUpperCase());
    if (states.some((s) => s === 'PURCHASED' || s === 'CAPTURED')) return { status: 'approved', detail: null };
    if (states.some((s) => s === 'AUTHORISED')) return pending('Authorised but not captured yet. Capture it in the N-Genius portal.');
    if (states.length && states.every((s) => s === 'REVERSED' || s === 'CANCELLED')) return { status: 'cancelled', detail: null };
    if (states.length && states.every((s) => s === 'FAILED' || s === 'DECLINED')) return pending('The last card was declined; the customer can try again');
    return pending();
  }
};


// ---- Thawani checkout (Oman) ------------------------------------------------------------------------------
// Session with products priced in baisa (1 OMR = 1000 baisa); the customer pays at /pay/<session_id>?key=<publishable key>.
const thawaniHost = (mode: string) => (mode === 'live' ? 'https://checkout.thawani.om' : 'https://uatcheckout.thawani.om');

const thawani: ExtraAdapter = {
  async start(ctx, input) {
    if (input.currency !== 'OMR') throw new RouteError('Thawani takes payments in Omani rials (OMR). Set the shop currency to OMR.');
    const key = secretOf(ctx, 'Thawani secret');
    const publishable = need(ctx, 'publishable_key', 'Thawani publishable key');
    const baisa = Math.round(input.amount * 1000);
    if (baisa < 100) throw new RouteError('Thawani needs at least 0.100 OMR');
    const host = thawaniHost(ctx.mode);
    const metadata: Record<string, string> = { reference: input.reference.slice(0, 100) };
    if (input.customer_name) metadata.customer_name = input.customer_name.slice(0, 100);
    if (input.customer_email) metadata.customer_email = input.customer_email.slice(0, 100);
    if (input.phone) metadata.customer_phone = String(input.phone).slice(0, 30);
    const r = await providerFetch(`${host}/api/v1/checkout/session`, {
      method: 'POST', headers: json({ 'thawani-api-key': key }),
      body: JSON.stringify({
        client_reference_id: input.reference.slice(0, 255), mode: 'payment',
        products: [{ name: (input.description || 'Payment').slice(0, 40), quantity: 1, unit_amount: baisa }],
        success_url: back(input), cancel_url: back(input), metadata
      })
    });
    const id = r.json?.data?.session_id;
    if (!r.ok || !r.json?.success || !id) throw providerError('Thawani', r);
    return done(id, `${host}/pay/${enc(id)}?key=${enc(publishable)}`);
  },
  async check(ctx, ref) {
    const key = secretOf(ctx, 'Thawani secret');
    const r = await providerFetch(`${thawaniHost(ctx.mode)}/api/v1/checkout/session/${enc(ref)}`, { headers: json({ 'thawani-api-key': key }) });
    if (!r.ok || !r.json?.data) throw providerError('Thawani', r);
    const s = String(r.json.data.payment_status || '').toLowerCase();
    if (s === 'paid') return { status: 'approved', detail: null };
    if (s === 'cancelled' || s === 'canceled') return { status: 'cancelled', detail: null };
    return pending();
  }
};


// ---- Ziina (UAE) ------------------------------------------------------------------------------------------
// Payment intent with a hosted redirect_url; test: true makes a test intent on the same live API.
const ZIINA = 'https://api-v2.ziina.com/api';

const ziina: ExtraAdapter = {
  async start(ctx, input) {
    const token = secretOf(ctx, 'Ziina API');
    const r = await providerFetch(`${ZIINA}/payment_intent`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
      body: JSON.stringify({
        amount: minor(input.amount, input.currency), currency_code: input.currency, message: input.description.slice(0, 200),
        success_url: back(input), cancel_url: back(input), failure_url: back(input), test: ctx.mode !== 'live'
      })
    });
    if (!r.ok || !r.json?.id || !r.json?.redirect_url) throw providerError('Ziina', r);
    return done(r.json.id, r.json.redirect_url);
  },
  async check(ctx, ref) {
    const token = secretOf(ctx, 'Ziina API');
    const r = await providerFetch(`${ZIINA}/payment_intent/${enc(ref)}`, { headers: json({ Authorization: `Bearer ${token}` }) });
    if (!r.ok) throw providerError('Ziina', r);
    const s = String(r.json?.status || '');
    if (s === 'completed') return { status: 'approved', detail: null };
    if (s === 'failed') return { status: 'declined', detail: null };
    if (s === 'canceled') return { status: 'cancelled', detail: null };
    return pending();
  }
};


// ---- Geidea hosted checkout (Saudi Arabia, Egypt, UAE) -------------------------------------------------
// Basic auth (merchant public key : API password). Session signature = base64(HMAC-SHA256(password,
// publicKey + amount(2dp) + currency + merchantReferenceId + timestamp)). Test vs live follows the keys.
const GEIDEA: Record<string, { api: string; hpp: string }> = {
  sa: { api: 'https://api.ksamerchant.geidea.net', hpp: 'https://www.ksamerchant.geidea.net' },
  eg: { api: 'https://api.merchant.geidea.net', hpp: 'https://www.merchant.geidea.net' },
  ae: { api: 'https://api.geidea.ae', hpp: 'https://payments.geidea.ae' }
};
const geideaRegion = (ctx: Ctx) => GEIDEA[String(ctx.config.region || 'sa')] || GEIDEA.sa;
const geideaAuth = (ctx: Ctx) => basic(need(ctx, 'public_key', 'Geidea merchant public key'), secretOf(ctx, 'Geidea API password'));
// Geidea wants a UUID merchant reference: derive a stable one from our reference
const geideaRef = (reference: string) => {
  const h = createHash('sha256').update(`getly:${reference}`).digest('hex');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-${((parseInt(h[16], 16) & 3) | 8).toString(16)}${h.slice(17, 20)}-${h.slice(20, 32)}`;
};
const geideaStamp = () => {
  const d = new Date();
  const p = (n: number) => String(n).padStart(2, '0');
  return `${d.getUTCFullYear()}/${p(d.getUTCMonth() + 1)}/${p(d.getUTCDate())} ${p(d.getUTCHours())}:${p(d.getUTCMinutes())}:${p(d.getUTCSeconds())}`;
};
const geideaError = (r: { status: number; json: any }) => {
  if (r.status === 401 || r.status === 403) return new RouteError('Geidea refused the public key or API password. Check them, and the region, in Shop settings.', 502);
  const j = r.json || {};
  return new RouteError(`Geidea said: ${String(j.detailedResponseMessage || j.responseMessage || j.title || `error ${r.status}`).slice(0, 200)}`, 502);
};

const geidea: ExtraAdapter = {
  async start(ctx, input) {
    const region = geideaRegion(ctx);
    const publicKey = need(ctx, 'public_key', 'Geidea merchant public key');
    const password = secretOf(ctx, 'Geidea API password');
    const amount = input.amount.toFixed(2);
    const ref = geideaRef(input.reference);
    const timestamp = geideaStamp();
    const signature = createHmac('sha256', password).update(`${publicKey}${amount}${input.currency}${ref}${timestamp}`).digest('base64');
    const phone = String(input.phone || '').replace(/[^\d+]/g, '');
    const r = await providerFetch(`${region.api}/payment-intent/api/v2/direct/session`, {
      method: 'POST', headers: json({ Authorization: basic(publicKey, password) }),
      body: JSON.stringify({
        amount: Number(amount), currency: input.currency, timestamp, merchantReferenceId: ref, signature,
        paymentOperation: 'Pay', language: 'en', callbackUrl: back(input), returnUrl: back(input),
        ...(input.customer_email || /^\+\d{8,15}$/.test(phone) ? { customer: { ...(input.customer_email ? { email: input.customer_email } : {}), ...(/^\+\d{8,15}$/.test(phone) ? { phoneNumber: phone } : {}) } } : {})
      })
    });
    const id = r.json?.session?.id;
    if (!r.ok || String(r.json?.responseCode ?? '') !== '000' || !id) throw geideaError(r);
    return done(ref, `${region.hpp}/hpp/checkout/?${enc(id)}`);
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${geideaRegion(ctx).api}/pgw/api/v1/direct/order?MerchantReferenceId=${enc(ref)}`, { headers: json({ Authorization: geideaAuth(ctx) }) });
    if (r.status === 404) return pending();
    if (!r.ok) throw geideaError(r);
    const orders: any[] = r.json?.orders || (r.json?.order ? [r.json.order] : []);
    const detailed = orders.map((o) => String(o.detailedStatus || '').toLowerCase());
    if (detailed.some((s) => s === 'paid' || s === 'captured')) return { status: 'approved', detail: null };
    if (detailed.some((s) => s === 'authorized')) return pending('Authorised but not captured yet. Capture it in the Geidea portal.');
    if (orders.length && orders.every((o) => String(o.status || '').toLowerCase() === 'failed')) return pending('The last attempt failed; the customer can try again');
    return pending();
  }
};


// ---- Yoco checkouts (South Africa) ------------------------------------------------------------------------
// sk_test_ / sk_live_ keys on the same host; ZAR only, amount in cents.
const YOCO = 'https://payments.yoco.com/api/checkouts';

const yoco: ExtraAdapter = {
  async start(ctx, input) {
    if (input.currency !== 'ZAR') throw new RouteError('Yoco takes payments in South African rand (ZAR). Set the shop currency to ZAR.');
    const key = secretOf(ctx, 'Yoco secret');
    const r = await providerFetch(YOCO, {
      method: 'POST', headers: json({ Authorization: `Bearer ${key}`, 'Idempotency-Key': input.reference.slice(0, 255) }),
      body: JSON.stringify({
        amount: minor(input.amount, input.currency), currency: 'ZAR',
        successUrl: back(input), cancelUrl: back(input), failureUrl: back(input),
        externalId: input.reference, clientReferenceId: input.reference,
        metadata: { reference: input.reference, description: input.description.slice(0, 200), ...(input.customer_email ? { customer_email: input.customer_email } : {}) }
      })
    });
    if (!r.ok || !r.json?.id || !r.json?.redirectUrl) throw providerError('Yoco', r);
    return done(r.json.id, r.json.redirectUrl);
  },
  async check(ctx, ref) {
    const key = secretOf(ctx, 'Yoco secret');
    const r = await providerFetch(`${YOCO}/${enc(ref)}`, { headers: json({ Authorization: `Bearer ${key}` }) });
    if (!r.ok) throw providerError('Yoco', r);
    const s = String(r.json?.status || '');
    if (s === 'completed') return { status: 'approved', detail: null };
    if (s === 'expired') return { status: 'cancelled', detail: 'The checkout expired' };
    return pending();
  }
};


// ---- PayDunya checkout invoice (Senegal, Côte d'Ivoire, Benin, Togo, Mali, Burkina Faso) -------------------
// Three keys in headers; the create answer's response_text IS the checkout URL and token is the lookup id.
const paydunyaBase = (mode: string) => (mode === 'live' ? 'https://app.paydunya.com/api/v1' : 'https://app.paydunya.com/sandbox-api/v1');
const paydunyaHeaders = (ctx: Ctx) => {
  const s = secrets(ctx, 'PayDunya', ['master_key', 'private_key', 'token']);
  return json({ 'PAYDUNYA-MASTER-KEY': s.master_key, 'PAYDUNYA-PRIVATE-KEY': s.private_key, 'PAYDUNYA-TOKEN': s.token });
};
const paydunyaError = (r: { status: number; json: any }) => {
  if (r.status === 401 || r.status === 403) return new RouteError('PayDunya refused the keys. Check them in Shop settings.', 502);
  return new RouteError(`PayDunya said: ${String(r.json?.response_text || r.json?.description || `error ${r.status}`).slice(0, 200)}`, 502);
};

const paydunya: ExtraAdapter = {
  async start(ctx, input) {
    wholeOnly(input.amount, input.currency, 'PayDunya');
    const r = await providerFetch(`${paydunyaBase(ctx.mode)}/checkout-invoice/create`, {
      method: 'POST', headers: paydunyaHeaders(ctx),
      body: JSON.stringify({
        invoice: { total_amount: Number(decimal(input.amount, input.currency)), description: input.description.slice(0, 255) },
        store: { name: String(ctx.company || 'Shop').slice(0, 100) },
        actions: { return_url: back(input), cancel_url: back(input), callback_url: back(input) },
        custom_data: { reference: input.reference }
      })
    });
    const url = r.json?.response_text;
    if (!r.ok || String(r.json?.response_code) !== '00' || !r.json?.token || !/^https:\/\//.test(String(url || ''))) throw paydunyaError(r);
    return done(r.json.token, url);
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${paydunyaBase(ctx.mode)}/checkout-invoice/confirm/${enc(ref)}`, { headers: paydunyaHeaders(ctx) });
    if (!r.ok || String(r.json?.response_code) !== '00') throw paydunyaError(r);
    const s = String(r.json?.status || '').toLowerCase();
    if (s === 'completed') return { status: 'approved', detail: null };
    if (s === 'cancelled' || s === 'canceled') return { status: 'cancelled', detail: null };
    if (s === 'failed' || s === 'fail') return { status: 'failed', detail: null };
    return pending();
  }
};


// ---- CinetPay (West and Central Africa) -------------------------------------------------------------------
// Current API (api.cinetpay.co live / api.cinetpay.net sandbox): API key + API password -> JWT (24 h),
// POST /v1/payment returns payment_url; GET /v1/payment/<merchant_transaction_id> gives the status.
// The old api-checkout.cinetpay.com v2 host no longer resolves.
const cinetpayBase = (mode: string) => (mode === 'live' ? 'https://api.cinetpay.co' : 'https://api.cinetpay.net');
const cinetpayError = (r: { status: number; json: any }) => {
  const j = r.json || {};
  if (r.status === 401 || r.status === 403 || [1002, 1003, 1005].includes(Number(j.code))) return new RouteError('CinetPay refused the API key or password. Check them in Shop settings.', 502);
  if (Number(j.code) === 2011) return new RouteError('CinetPay refused the request because of its IP whitelist. Turn the whitelist off for this API key in CinetPay.', 502);
  return new RouteError(`CinetPay said: ${String(j.description || j.message || j.status || `error ${r.status}`).slice(0, 200)}`, 502);
};
async function cinetpayToken(ctx: Ctx) {
  const s = secrets(ctx, 'CinetPay', ['api_key', 'api_password']);
  const r = await providerFetch(`${cinetpayBase(ctx.mode)}/v1/oauth/login`, { method: 'POST', headers: json({}), body: JSON.stringify({ api_key: s.api_key, api_password: s.api_password }) });
  if (!r.ok || !r.json?.access_token) throw cinetpayError(r);
  return r.json.access_token as string;
}

const cinetpay: ExtraAdapter = {
  async start(ctx, input) {
    if (!input.customer_email) throw new RouteError('CinetPay needs the customer’s email. Add it to the customer first.');
    wholeOnly(input.amount, input.currency, 'CinetPay');
    const token = await cinetpayToken(ctx);
    const name = splitName(input.customer_name, 'Client');
    const phone = String(input.phone || '').replace(/[^\d+]/g, '');
    const r = await providerFetch(`${cinetpayBase(ctx.mode)}/v1/payment`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
      body: JSON.stringify({
        currency: input.currency, merchant_transaction_id: input.reference, amount: Number(decimal(input.amount, input.currency)),
        lang: ctx.config.lang === 'en' ? 'en' : 'fr', designation: input.description.slice(0, 255),
        client_email: input.customer_email, client_first_name: name.first, client_last_name: name.last,
        ...(phone ? { client_phone_number: phone } : {}),
        success_url: back(input), failed_url: back(input), notify_url: back(input), channel: 'PUSH'
      })
    });
    const url = r.json?.payment_url;
    if (!r.ok || !url) throw cinetpayError(r);
    return done(input.reference, url);
  },
  async check(ctx, ref) {
    const token = await cinetpayToken(ctx);
    const r = await providerFetch(`${cinetpayBase(ctx.mode)}/v1/payment/${enc(ref)}`, { headers: json({ Authorization: `Bearer ${token}` }) });
    if (r.status === 404) return pending();
    if (!r.ok) throw cinetpayError(r);
    const s = String(r.json?.status || '').toUpperCase();
    if (s === 'SUCCESS') return { status: 'approved', detail: null };
    if (s === 'FAILED') return { status: 'declined', detail: null };
    if (s === 'EXPIRED') return { status: 'cancelled', detail: 'The customer did not confirm in time' };
    if (s === 'INSUFFICIENT_BALANCE') return { status: 'failed', detail: 'CinetPay reported insufficient balance' };
    return pending();
  }
};


// ---- FedaPay (Benin, Togo, Côte d'Ivoire, Senegal, Niger, Guinea) -----------------------------------------
// Create the transaction, then ask for its token: the token answer carries the hosted payment url.
const fedapayBase = (mode: string) => (mode === 'live' ? 'https://api.fedapay.com/v1' : 'https://sandbox-api.fedapay.com/v1');
const fedaTx = (j: any) => j?.['v1/transaction'] || j?.transaction || j;

const fedapay: ExtraAdapter = {
  async start(ctx, input) {
    const key = secretOf(ctx, 'FedaPay secret');
    wholeOnly(input.amount, input.currency, 'FedaPay');
    const base = fedapayBase(ctx.mode);
    const name = splitName(input.customer_name, 'Client');
    const r = await providerFetch(`${base}/transactions`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${key}` }),
      body: JSON.stringify({
        description: `${input.description} (${input.reference})`.slice(0, 255), amount: Math.round(input.amount), currency: { iso: input.currency },
        callback_url: back(input), custom_metadata: { reference: input.reference },
        ...(input.customer_email ? { customer: { email: input.customer_email, firstname: name.first, lastname: name.last } } : {})
      })
    });
    const tx = fedaTx(r.json);
    if (!r.ok || !tx?.id) throw providerError('FedaPay', r);
    const t = await providerFetch(`${base}/transactions/${enc(String(tx.id))}/token`, { method: 'POST', headers: json({ Authorization: `Bearer ${key}` }), body: '{}' });
    if (!t.ok || !t.json?.url) throw providerError('FedaPay', t);
    return done(String(tx.id), t.json.url);
  },
  async check(ctx, ref) {
    const key = secretOf(ctx, 'FedaPay secret');
    const r = await providerFetch(`${fedapayBase(ctx.mode)}/transactions/${enc(ref)}`, { headers: json({ Authorization: `Bearer ${key}` }) });
    if (!r.ok) throw providerError('FedaPay', r);
    const s = String(fedaTx(r.json)?.status || '').toLowerCase();
    if (s === 'approved' || s === 'transferred') return { status: 'approved', detail: null };
    if (s === 'declined') return { status: 'declined', detail: null };
    if (s === 'canceled' || s === 'cancelled' || s === 'expired') return { status: 'cancelled', detail: null };
    if (s === 'refunded') return { status: 'cancelled', detail: 'Refunded' };
    return pending();
  }
};


// ---- Chapa (Ethiopia) ----------------------------------------------------------------------------------------
// One host; CHASECK_TEST- keys are test mode. Verify by tx_ref.
const CHAPA = 'https://api.chapa.co/v1';

const chapa: ExtraAdapter = {
  async start(ctx, input) {
    if (input.currency !== 'ETB' && input.currency !== 'USD') throw new RouteError('Chapa takes ETB or USD. Set the shop currency to one of them.');
    const key = secretOf(ctx, 'Chapa secret');
    const name = splitName(input.customer_name, 'Customer');
    const phone = String(input.phone || '').replace(/\D/g, '').replace(/^251/, '0');
    const r = await providerFetch(`${CHAPA}/transaction/initialize`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${key}` }),
      body: JSON.stringify({
        amount: decimal(input.amount, input.currency), currency: input.currency, tx_ref: input.reference,
        ...(input.customer_email ? { email: input.customer_email } : {}),
        ...(input.customer_name ? { first_name: name.first, last_name: name.last } : {}),
        ...(/^0[79]\d{8}$/.test(phone) ? { phone_number: phone } : {}),
        callback_url: back(input), return_url: back(input),
        // Chapa only allows letters, numbers, hyphens, underscores, spaces and dots here; the title is at most 16 characters
        customization: { title: String(ctx.company || 'Payment').replace(/[^A-Za-z0-9 ._-]/g, '').trim().slice(0, 16) || 'Payment', description: input.description.replace(/[^A-Za-z0-9 ._-]/g, ' ').trim().slice(0, 100) || 'Payment' }
      })
    });
    const url = r.json?.data?.checkout_url;
    if (!r.ok || String(r.json?.status) !== 'success' || !url) throw providerError('Chapa', r);
    return done(input.reference, url);
  },
  async check(ctx, ref) {
    const key = secretOf(ctx, 'Chapa secret');
    const r = await providerFetch(`${CHAPA}/transaction/verify/${enc(ref)}`, { headers: json({ Authorization: `Bearer ${key}` }) });
    if (r.status === 400 || r.status === 404) return pending();
    if (!r.ok) throw providerError('Chapa', r);
    const s = String(r.json?.data?.status || '').toLowerCase();
    if (s === 'success') return { status: 'approved', detail: null };
    if (s === 'failed') return { status: 'declined', detail: null };
    return pending();
  }
};


// ---- Korapay (Nigeria, Kenya, Ghana) -------------------------------------------------------------------------
// Checkout redirect: amount in major units, customer email required, verify by our reference.
const KORAPAY = 'https://api.korapay.com/merchant/api/v1';

const korapay: ExtraAdapter = {
  async start(ctx, input) {
    if (!input.customer_email) throw new RouteError('Korapay needs the customer’s email. Add it to the customer first.');
    const key = secretOf(ctx, 'Korapay secret');
    const r = await providerFetch(`${KORAPAY}/charges/initialize`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${key}` }),
      body: JSON.stringify({
        amount: Number(decimal(input.amount, input.currency)), currency: input.currency, reference: input.reference,
        narration: input.description.slice(0, 255), redirect_url: back(input),
        customer: { email: input.customer_email, ...(input.customer_name ? { name: input.customer_name.slice(0, 100) } : {}) }
      })
    });
    const url = r.json?.data?.checkout_url;
    if (!r.ok || !r.json?.status || !url) throw providerError('Korapay', r);
    return done(r.json.data.reference || input.reference, url);
  },
  async check(ctx, ref) {
    const key = secretOf(ctx, 'Korapay secret');
    const r = await providerFetch(`${KORAPAY}/charges/${enc(ref)}`, { headers: json({ Authorization: `Bearer ${key}` }) });
    if (r.status === 404) return pending();
    if (!r.ok) throw providerError('Korapay', r);
    const s = String(r.json?.data?.status || '').toLowerCase();
    if (s === 'success') return { status: 'approved', detail: null };
    if (s === 'failed') return { status: 'declined', detail: r.json?.data?.message || null };
    if (s === 'expired') return { status: 'cancelled', detail: 'The checkout expired' };
    return pending();
  }
};


// Hubtel (Ghana) is not built: its transaction status API only answers callers whose server IP Hubtel has
// whitelisted, and Get-ly's servers have no fixed outbound IP, so status could never be checked with the merchant's keys alone.

export const ADAPTERS: Record<string, ExtraAdapter> = {
  myfatoorah, telr, ngenius, thawani, ziina, geidea, yoco, paydunya, cinetpay, fedapay, chapa, korapay
};
