import { createHash, createHmac, randomBytes } from 'crypto';
import { RouteError, back, basic, decimal, json, minor, providerError, providerFetch } from '@/lib/payAdapters';
import type { Checked, Ctx, StartInput } from '@/lib/payAdapters';
import type { ExtraAdapter } from '@/lib/payExtra/types';

// Europe (group 2) gateways. Every one runs on the company's OWN account keys (ctx.secret from Vault, settings in
// ctx.config). start() opens the gateway's hosted page; check() asks the gateway itself for the result (no webhooks).
// Authorize.net is not here: its Accept Hosted page only opens from a browser form POST of a token (no GET link),
// so it cannot be handed out as a plain pay link.

const need = (value: unknown, message: string) => {
  const v = String(value ?? '').trim();
  if (!v) throw new RouteError(message);
  return v;
};
const pending = (): Checked => ({ status: 'pending', detail: null });
const jsonSecret = (secret: string | null, name: string, keys: string[]) => {
  try {
    const v = JSON.parse(String(secret || ''));
    if (v && keys.every((k) => typeof v[k] === 'string' && v[k].trim())) return v as Record<string, string>;
  } catch { /* fall through */ }
  throw new RouteError(`Re-enter the ${name} keys in Shop settings (expected ${keys.join(' and ')})`);
};
// Letters, digits and dashes only, the shape most gateways accept for a merchant reference
const cleanRef = (ref: string, max: number) => String(ref || '').replace(/[^A-Za-z0-9-]/g, '').slice(0, max);
const nameParts = (input: StartInput) => {
  const [first, ...rest] = String(input.customer_name || 'Customer').trim().split(/\s+/);
  return { first: first || 'Customer', last: rest.join(' ') || first || 'Customer' };
};

// ---- PayU Europe (Poland, Czechia, Slovakia, Romania, Hungary) -------------------------------------
// OAuth client_credentials, then POST /api/v2_1/orders. PayU answers the create call with HTTP 302 and a
// Location header (plus JSON with redirectUri), so that one call uses fetch with redirect:'manual' instead of
// providerFetch (which refuses redirects and would fail every order).
const payuBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://secure.payu.com' : 'https://secure.snd.payu.com');
async function payuToken(ctx: Ctx) {
  const clientId = need(ctx.config.client_id, 'Add your PayU OAuth client id (client_id) in Shop settings');
  const r = await providerFetch(`${payuBase(ctx)}/pl/standard/user/oauth/authorize`, {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: new URLSearchParams({ grant_type: 'client_credentials', client_id: clientId, client_secret: ctx.secret || '' }).toString()
  });
  if (!r.ok || !r.json?.access_token) throw providerError('PayU', { status: r.status, json: { message: r.json?.error_description, ...r.json } });
  return r.json.access_token as string;
}
async function payuCreate(url: string, init: RequestInit) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  try {
    const response = await fetch(url, { ...init, signal: controller.signal, redirect: 'manual' });
    const text = await response.text();
    let body: any = null;
    try { body = JSON.parse(text); } catch { /* not JSON */ }
    return { status: response.status, json: body };
  } catch (err: any) {
    throw new RouteError(err?.name === 'AbortError' ? 'The payment provider took too long to answer' : 'The payment provider couldn’t be reached', 502);
  } finally {
    clearTimeout(timer);
  }
}
const payu: ExtraAdapter = {
  async start(ctx, input) {
    const token = await payuToken(ctx);
    const pos = String(ctx.config.pos_id || ctx.config.client_id);
    const total = String(minor(input.amount, input.currency));
    const r = await payuCreate(`${payuBase(ctx)}/api/v2_1/orders`, {
      method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
      body: JSON.stringify({
        customerIp: input.ip || '127.0.0.1', merchantPosId: pos, description: input.description.slice(0, 4000),
        currencyCode: input.currency, totalAmount: total, extOrderId: input.reference.slice(0, 1024), continueUrl: back(input),
        ...(input.customer_email ? { buyer: { email: input.customer_email, language: 'en' } } : {}),
        products: [{ name: input.description.slice(0, 255) || input.reference, unitPrice: total, quantity: '1' }]
      })
    });
    const url = r.json?.redirectUri;
    if (r.json?.status?.statusCode !== 'SUCCESS' || !r.json?.orderId || !url) {
      throw providerError('PayU', { status: r.status, json: { message: r.json?.status?.statusDesc || r.json?.status?.code, ...r.json } });
    }
    return { status: 'pending', provider_ref: String(r.json.orderId), pay_url: String(url), detail: null };
  },
  async check(ctx, ref) {
    const token = await payuToken(ctx);
    const base = `${payuBase(ctx)}/api/v2_1/orders/${encodeURIComponent(ref)}`;
    const r = await providerFetch(base, { headers: json({ Authorization: `Bearer ${token}` }) });
    if (!r.ok) throw providerError('PayU', { status: r.status, json: { message: r.json?.status?.statusDesc, ...r.json } });
    const s = String(r.json?.orders?.[0]?.status || '');
    if (s === 'COMPLETED') return { status: 'approved', detail: null };
    if (s === 'CANCELED') return { status: 'cancelled', detail: null };
    if (s === 'WAITING_FOR_CONFIRMATION') {
      // Auto-receive is off on this POS: the money is reserved, so take it now
      const c = await providerFetch(`${base}/status`, {
        method: 'PUT', headers: json({ Authorization: `Bearer ${token}` }), body: JSON.stringify({ orderId: ref, orderStatus: 'COMPLETED' })
      });
      if (c.ok && c.json?.status?.statusCode === 'SUCCESS') return { status: 'approved', detail: null };
      return { status: 'pending', detail: 'PayU holds the money; it could not be captured yet' };
    }
    return pending();   // NEW, PENDING
  }
};

// ---- Swedbank Pay (Checkout v3.1 payment order, Nordics and Baltics) ------------------------------
const swedbankBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://api.payex.com' : 'https://api.externalintegration.payex.com');
const swedbankHeaders = (ctx: Ctx) => ({
  Authorization: `Bearer ${ctx.secret || ''}`, 'Content-Type': 'application/json;version=3.1', Accept: 'application/json;version=3.1'
});
const swedbankId = (ref: string) => {
  const id = String(ref || '').replace(/^\/psp\/paymentorders\//, '');
  if (!/^[A-Za-z0-9-]{8,64}$/.test(id)) throw new RouteError('That Swedbank Pay payment reference isn’t valid');
  return id;
};
const swedbankError = (r: { status: number; json: any }) =>
  providerError('Swedbank Pay', { status: r.status, json: { message: r.json?.detail || r.json?.title || r.json?.problems?.[0]?.description, ...r.json } });
const swedbank_pay: ExtraAdapter = {
  async start(ctx, input) {
    const payeeId = need(ctx.config.payee_id, 'Add your Swedbank Pay payee id (merchant id) in Shop settings');
    const ret = back(input);
    let host: string;
    try { host = new URL(ret).origin; } catch { throw new RouteError('The return address isn’t valid'); }
    const r = await providerFetch(`${swedbankBase(ctx)}/psp/paymentorders`, {
      method: 'POST', headers: swedbankHeaders(ctx),
      body: JSON.stringify({
        paymentOrder: {
          operation: 'Purchase', currency: input.currency, amount: minor(input.amount, input.currency), vatAmount: 0,
          description: input.description.slice(0, 40) || input.reference, userAgent: 'Mozilla/5.0 (compatible; Get-ly)', language: 'en-US',
          urls: { hostUrls: [host], completeUrl: ret, cancelUrl: ret },
          payeeInfo: {
            payeeId, payeeReference: cleanRef(input.reference, 30).replace(/-/g, '') || randomBytes(8).toString('hex'),
            orderReference: input.reference.slice(0, 50),
            ...(ctx.config.payee_name ? { payeeName: String(ctx.config.payee_name).slice(0, 50) } : {})
          },
          ...(input.customer_email ? { payer: { email: input.customer_email } } : {})
        }
      })
    });
    const po = r.json?.paymentOrder || {};
    const url = (r.json?.operations || []).find((o: any) => o.rel === 'redirect-checkout')?.href;
    if (!r.ok || !po.id || !url) throw swedbankError(r);
    return { status: 'pending', provider_ref: swedbankId(po.id), pay_url: String(url), detail: null };
  },
  async check(ctx, ref) {
    const id = swedbankId(ref);
    const r = await providerFetch(`${swedbankBase(ctx)}/psp/paymentorders/${id}`, { headers: swedbankHeaders(ctx) });
    if (!r.ok) throw swedbankError(r);
    const po = r.json?.paymentOrder || {};
    const s = String(po.status || '');
    if (s === 'Paid') {
      // Two-phase methods (cards, Vipps, MobilePay) are only authorised at "Paid": capture what is left
      const left = Number(po.remainingCaptureAmount || 0);
      if (left > 0) {
        const c = await providerFetch(`${swedbankBase(ctx)}/psp/paymentorders/${id}/captures`, {
          method: 'POST', headers: swedbankHeaders(ctx),
          body: JSON.stringify({ transaction: { description: 'Capture', amount: left, vatAmount: 0, payeeReference: `C${randomBytes(12).toString('hex')}`.slice(0, 30) } })
        });
        if (!c.ok) return { status: 'pending', detail: 'Swedbank Pay authorised the payment but the capture did not go through yet' };
      }
      return { status: 'approved', detail: null };
    }
    if (s === 'Failed') return { status: 'declined', detail: null };
    if (s === 'Aborted' || s === 'Cancelled' || s === 'Reversed') return { status: 'cancelled', detail: null };
    return pending();   // Initialized
  }
};

// ---- Vipps MobilePay ePayment (Norway, Denmark, Finland) ------------------------------------------
const vippsBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://api.vipps.no' : 'https://apitest.vipps.no');
async function vippsHeaders(ctx: Ctx) {
  const { client_secret, subscription_key } = jsonSecret(ctx.secret, 'Vipps MobilePay', ['client_secret', 'subscription_key']);
  const clientId = need(ctx.config.client_id, 'Add your Vipps MobilePay client id in Shop settings');
  const msn = need(ctx.config.msn, 'Add your Vipps MobilePay merchant serial number (MSN) in Shop settings');
  const t = await providerFetch(`${vippsBase(ctx)}/accesstoken/get`, {
    method: 'POST', headers: { 'Content-Type': 'application/json', client_id: clientId, client_secret, 'Ocp-Apim-Subscription-Key': subscription_key, 'Merchant-Serial-Number': msn },
    body: ''
  });
  if (!t.ok || !t.json?.access_token) throw providerError('Vipps MobilePay', t);
  return json({
    Authorization: `Bearer ${t.json.access_token}`, 'Ocp-Apim-Subscription-Key': subscription_key, 'Merchant-Serial-Number': msn,
    'Vipps-System-Name': 'getly', 'Vipps-System-Version': '1.0', 'Vipps-System-Plugin-Name': 'getly-erp', 'Vipps-System-Plugin-Version': '1.0'
  });
}
const vippsRef = (ref: string) => {
  let r = cleanRef(ref, 64);
  if (r.length < 8) r = `${r}-getly-ref`.slice(0, 64).padEnd(8, '0');
  return r;
};
const vippsError = (r: { status: number; json: any }) => providerError('Vipps MobilePay', { status: r.status, json: { message: r.json?.detail || r.json?.title, ...r.json } });
const vipps_mobilepay: ExtraAdapter = {
  async start(ctx, input) {
    const headers = await vippsHeaders(ctx);
    const reference = vippsRef(input.reference);
    const phone = String(input.phone || '').replace(/\D/g, '');
    const r = await providerFetch(`${vippsBase(ctx)}/epayment/v1/payments`, {
      method: 'POST', headers: { ...headers, 'Idempotency-Key': reference },
      body: JSON.stringify({
        amount: { currency: input.currency, value: minor(input.amount, input.currency) }, paymentMethod: { type: 'WALLET' },
        reference, returnUrl: back(input), userFlow: 'WEB_REDIRECT', paymentDescription: input.description.slice(0, 100) || reference,
        ...(phone.length >= 10 && phone.length <= 15 ? { customer: { phoneNumber: phone } } : {})
      })
    });
    if (!r.ok || !r.json?.redirectUrl) throw vippsError(r);
    return { status: 'pending', provider_ref: String(r.json.reference || reference), pay_url: String(r.json.redirectUrl), detail: null };
  },
  async check(ctx, ref) {
    const headers = await vippsHeaders(ctx);
    const url = `${vippsBase(ctx)}/epayment/v1/payments/${encodeURIComponent(ref)}`;
    const r = await providerFetch(url, { headers });
    if (!r.ok) throw vippsError(r);
    const s = String(r.json?.state || '');
    const agg = r.json?.aggregate || {};
    const authorized = Number(agg.authorizedAmount?.value || 0);
    const captured = Number(agg.capturedAmount?.value || 0);
    if (s === 'AUTHORIZED') {
      if (authorized > 0 && captured >= authorized) return { status: 'approved', detail: null };
      // Authorised only: capture now so the money actually moves
      const c = await providerFetch(`${url}/capture`, {
        method: 'POST', headers: { ...headers, 'Idempotency-Key': `cap-${ref}`.slice(0, 50) },
        body: JSON.stringify({ modificationAmount: { currency: agg.authorizedAmount?.currency || r.json?.amount?.currency, value: authorized - captured } })
      });
      if (c.ok) return { status: 'approved', detail: null };
      return { status: 'pending', detail: 'Vipps MobilePay authorised the payment but the capture did not go through yet' };
    }
    if (s === 'ABORTED' || s === 'EXPIRED' || s === 'TERMINATED') return { status: 'cancelled', detail: null };
    return pending();   // CREATED
  }
};

// ---- Comgate (Czechia, Slovakia) REST v2.0 ----------------------------------------------------------
// Same host for test and live; test payments carry "test": true.
const COMGATE = 'https://payments.comgate.cz/v2.0';
const comgateAuth = (ctx: Ctx) => basic(need(ctx.config.merchant, 'Add your Comgate merchant (shop) id in Shop settings'), ctx.secret || '');
const comgate: ExtraAdapter = {
  async start(ctx, input) {
    if (!input.customer_email && !input.phone) throw new RouteError('Comgate needs the customer’s email or phone. Add one to the customer first.');
    const ret = back(input);
    const r = await providerFetch(`${COMGATE}/payment.json`, {
      method: 'POST', headers: json({ Authorization: comgateAuth(ctx) }),
      body: JSON.stringify({
        test: ctx.mode !== 'live', price: minor(input.amount, input.currency), curr: input.currency,
        label: (input.description || input.reference).slice(0, 16), refId: input.reference, method: 'ALL',
        fullName: String(input.customer_name || 'Customer').slice(0, 200),
        ...(input.customer_email ? { email: input.customer_email } : { phone: String(input.phone) }),
        lang: 'en', url_paid: ret, url_cancelled: ret, url_pending: ret
      })
    });
    if (!r.ok || Number(r.json?.code) !== 0 || !r.json?.transId || !r.json?.redirect) throw providerError('Comgate', r);
    return { status: 'pending', provider_ref: String(r.json.transId), pay_url: String(r.json.redirect), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${COMGATE}/payment/transId/${encodeURIComponent(ref)}.json`, { headers: json({ Authorization: comgateAuth(ctx) }) });
    if (!r.ok || (r.json?.code !== undefined && Number(r.json.code) !== 0)) throw providerError('Comgate', r);
    const s = String(r.json?.status || '');
    if (s === 'PAID') return { status: 'approved', detail: null };
    if (s === 'CANCELLED') return { status: 'cancelled', detail: null };
    return pending();   // PENDING, AUTHORIZED (pre-authorisation only)
  }
};

// ---- Pay.nl / PAY. (Netherlands, Belgium) Order API ---------------------------------------------------
// Basic auth with either the token code (AT-....-....) + API token, or the sales location (SL-....-....) + its secret.
const PAYNL = 'https://connect.pay.nl/v1';
const paynlAuth = (ctx: Ctx) => {
  const service = need(ctx.config.service_id, 'Add your Pay.nl sales location id (SL-xxxx-xxxx) in Shop settings');
  const user = String(ctx.config.token_code || '').trim() || service;
  return basic(user, ctx.secret || '');
};
const paynlError = (r: { status: number; json: any }) => providerError('Pay.nl', { status: r.status, json: { message: r.json?.detail || r.json?.violations?.[0]?.message || r.json?.title, ...r.json } });
const paynl: ExtraAdapter = {
  async start(ctx, input) {
    const r = await providerFetch(`${PAYNL}/orders`, {
      method: 'POST', headers: json({ Authorization: paynlAuth(ctx) }),
      body: JSON.stringify({
        serviceId: String(ctx.config.service_id), amount: { value: minor(input.amount, input.currency), currency: input.currency },
        description: (input.description || input.reference).slice(0, 32), reference: cleanRef(input.reference, 64) || undefined,
        returnUrl: back(input), integration: { test: ctx.mode !== 'live' },
        ...(input.customer_email ? { customer: { email: input.customer_email } } : {})
      })
    });
    const url = r.json?.links?.redirect || r.json?.links?.checkout;
    if (!r.ok || !r.json?.id || !url) throw paynlError(r);
    return { status: 'pending', provider_ref: String(r.json.id), pay_url: String(url), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${PAYNL}/orders/${encodeURIComponent(ref)}/status`, { headers: json({ Authorization: paynlAuth(ctx) }) });
    if (!r.ok) throw paynlError(r);
    const action = String(r.json?.status?.action || '').toUpperCase();
    const code = Number(r.json?.status?.code);
    if (action === 'PAID' || code === 100) return { status: 'approved', detail: null };
    if (action === 'AUTHORIZE' || code === 95) return { status: 'pending', detail: 'Pay.nl reserved the money; capture it in the PAY. admin panel' };
    if (action === 'DENIED' || code === -63) return { status: 'declined', detail: null };
    if (action === 'CANCEL' || action === 'EXPIRED' || code === -90 || code === -80) return { status: 'cancelled', detail: null };
    if (action === 'FAILURE' || action === 'FAILED') return { status: 'failed', detail: null };
    return pending();
  }
};

// ---- LiqPay (Ukraine) -------------------------------------------------------------------------------
// The checkout page itself only opens from a browser form POST, so we use the server API "invoice_send",
// which returns a hosted invoice link (href) the customer can open with a plain GET. Sign: base64(sha1(key+data+key)).
const LIQPAY = 'https://www.liqpay.ua/api/request';
async function liqpayCall(ctx: Ctx, params: Record<string, unknown>) {
  const publicKey = need(ctx.config.public_key, 'Add your LiqPay public key in Shop settings');
  const key = ctx.secret || '';
  const data = Buffer.from(JSON.stringify({ version: 3, public_key: publicKey, ...params })).toString('base64');
  const signature = createHash('sha1').update(key + data + key).digest('base64');
  return providerFetch(LIQPAY, {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: new URLSearchParams({ data, signature }).toString()
  });
}
const liqpayError = (r: { status: number; json: any }) => providerError('LiqPay', { status: r.status, json: { message: r.json?.err_description || r.json?.err_code, ...r.json } });
const liqpay: ExtraAdapter = {
  async start(ctx, input) {
    if (!input.customer_email && !input.phone) throw new RouteError('LiqPay needs the customer’s email or phone to send the invoice. Add one to the customer first.');
    const r = await liqpayCall(ctx, {
      action: 'invoice_send', amount: Number(decimal(input.amount, input.currency)), currency: input.currency,
      description: (input.description || input.reference).slice(0, 500), order_id: input.reference.slice(0, 255),
      ...(input.customer_email ? { email: input.customer_email } : { phone: String(input.phone).replace(/[^\d+]/g, '') }),
      action_payment: 'pay', result_url: back(input), language: 'en'
    });
    if (!r.ok || r.json?.result === 'error' || r.json?.status === 'error' || !r.json?.href) throw liqpayError(r);
    return { status: 'pending', provider_ref: input.reference.slice(0, 255), pay_url: String(r.json.href), detail: null };
  },
  async check(ctx, ref) {
    const r = await liqpayCall(ctx, { action: 'status', order_id: ref });
    if (!r.ok) throw liqpayError(r);
    const s = String(r.json?.status || '');
    if (s === 'success' || (s === 'sandbox' && ctx.mode === 'test')) return { status: 'approved', detail: null };
    if (s === 'failure') return { status: 'declined', detail: r.json?.err_description ? String(r.json.err_description).slice(0, 200) : null };
    if (s === 'reversed' || s === 'invoice_cancel' || s === 'unsubscribed') return { status: 'cancelled', detail: null };
    if (s === 'wait_accept') return { status: 'pending', detail: 'LiqPay took the money but holds it until your LiqPay shop is verified' };
    if (s === 'error') {
      if (r.json?.err_code === 'payment_not_found') return pending();   // invoice not paid yet
      return { status: 'failed', detail: r.json?.err_description ? String(r.json.err_description).slice(0, 200) : null };
    }
    return pending();   // invoice_wait, processing, wait_secure, 3ds_verify, ...
  }
};

// ---- WayForPay (Ukraine) ------------------------------------------------------------------------------
// CREATE_INVOICE returns invoiceUrl (a GET link); CHECK_STATUS reads the result. HMAC-MD5 with the SecretKey.
const WAYFORPAY = 'https://api.wayforpay.com/api';
const wfpSign = (secret: string, parts: (string | number)[]) => createHmac('md5', secret).update(parts.map(String).join(';'), 'utf8').digest('hex');
const wfpError = (r: { status: number; json: any }) => providerError('WayForPay', { status: r.status, json: { message: r.json?.reason || r.json?.reasonCode, ...r.json } });
const wayforpay: ExtraAdapter = {
  async start(ctx, input) {
    const account = need(ctx.config.merchant_account, 'Add your WayForPay merchant account (login) in Shop settings');
    const domain = need(ctx.config.merchant_domain, 'Add your shop domain as registered with WayForPay in Shop settings');
    const amount = Number(decimal(input.amount, input.currency));
    const name = (input.description || input.reference).slice(0, 200);
    const orderDate = Math.floor(Date.now() / 1000);
    const orderReference = input.reference.slice(0, 200);
    const { first, last } = nameParts(input);
    const r = await providerFetch(WAYFORPAY, {
      method: 'POST', headers: json({}),
      body: JSON.stringify({
        transactionType: 'CREATE_INVOICE', merchantAccount: account, merchantAuthType: 'SimpleSignature', merchantDomainName: domain,
        merchantSignature: wfpSign(ctx.secret || '', [account, domain, orderReference, orderDate, amount, input.currency, name, 1, amount]),
        apiVersion: 1, language: 'EN', orderReference, orderDate, amount, currency: input.currency, orderTimeout: 86400,
        productName: [name], productPrice: [amount], productCount: [1],
        ...(input.customer_name ? { clientFirstName: first, clientLastName: last } : {}),
        ...(input.customer_email ? { clientEmail: input.customer_email } : {})
      })
    });
    if (!r.ok || !r.json?.invoiceUrl) throw wfpError(r);
    return { status: 'pending', provider_ref: orderReference, pay_url: String(r.json.invoiceUrl), detail: null };
  },
  async check(ctx, ref) {
    const account = need(ctx.config.merchant_account, 'Add your WayForPay merchant account (login) in Shop settings');
    const r = await providerFetch(WAYFORPAY, {
      method: 'POST', headers: json({}),
      body: JSON.stringify({ transactionType: 'CHECK_STATUS', merchantAccount: account, orderReference: ref, merchantSignature: wfpSign(ctx.secret || '', [account, ref]), apiVersion: 1 })
    });
    if (!r.ok) throw wfpError(r);
    const s = String(r.json?.transactionStatus || '');
    if (s === 'Approved') return { status: 'approved', detail: null };
    if (s === 'Declined') return { status: 'declined', detail: r.json?.reason ? String(r.json.reason).slice(0, 200) : null };
    if (s === 'Expired' || s === 'Voided' || s === 'Refunded' || s === 'RefundInProcessing') return { status: 'cancelled', detail: null };
    return pending();   // InProcessing, Pending, WaitingAuthComplete, or invoice not paid yet
  }
};

// ---- Fondy / CloudIpsp ----------------------------------------------------------------------------------
// signature = sha1(key | values of the non-empty params sorted by name, joined by |)
const FONDY_HOSTS: Record<string, string> = { eu: 'https://pay.fondy.eu', com: 'https://pay.fondy.com' };
const fondyBase = (ctx: Ctx) => FONDY_HOSTS[String(ctx.config.host || 'eu')] || FONDY_HOSTS.eu;
const fondySign = (key: string, params: Record<string, string | number>) => {
  const values = Object.keys(params).sort().map((k) => String(params[k] ?? '')).filter((v) => v !== '');
  return createHash('sha1').update([key, ...values].join('|'), 'utf8').digest('hex');
};
async function fondyCall(ctx: Ctx, path: string, params: Record<string, string | number>) {
  return providerFetch(`${fondyBase(ctx)}${path}`, {
    method: 'POST', headers: json({}),
    body: JSON.stringify({ request: { ...params, signature: fondySign(ctx.secret || '', params) } })
  });
}
const fondyError = (r: { status: number; json: any }) => providerError('Fondy', { status: r.status, json: { message: r.json?.response?.error_message, ...r.json } });
const fondy: ExtraAdapter = {
  async start(ctx, input) {
    const merchant = need(ctx.config.merchant_id, 'Add your Fondy merchant id in Shop settings');
    const r = await fondyCall(ctx, '/api/checkout/url/', {
      merchant_id: merchant, order_id: input.reference.slice(0, 1024), order_desc: (input.description || input.reference).slice(0, 1024),
      amount: minor(input.amount, input.currency), currency: input.currency, response_url: back(input),
      ...(input.customer_email ? { sender_email: input.customer_email } : {})
    });
    const res = r.json?.response || {};
    if (!r.ok || res.response_status !== 'success' || !res.checkout_url) throw fondyError(r);
    return { status: 'pending', provider_ref: input.reference.slice(0, 1024), pay_url: String(res.checkout_url), detail: null };
  },
  async check(ctx, ref) {
    const merchant = need(ctx.config.merchant_id, 'Add your Fondy merchant id in Shop settings');
    const r = await fondyCall(ctx, '/api/status/order_id', { merchant_id: merchant, order_id: ref });
    const res = r.json?.response || {};
    if (!r.ok || res.response_status === 'failure') {
      if (/not found/i.test(String(res.error_message || ''))) return pending();
      throw fondyError(r);
    }
    const s = String(res.order_status || '');
    if (s === 'approved') return { status: 'approved', detail: null };
    if (s === 'declined') return { status: 'declined', detail: res.response_description ? String(res.response_description).slice(0, 200) : null };
    if (s === 'expired' || s === 'reversed') return { status: 'cancelled', detail: null };
    return pending();   // created, processing
  }
};

// ---- Buckaroo (Netherlands, Belgium) JSON API ------------------------------------------------------------
// Authorization: hmac <websiteKey>:<base64 HMAC-SHA256(websiteKey+METHOD+uri+timestamp+nonce+base64(md5(body)))>:<nonce>:<timestamp>
// No payment method is sent and ContinueOnIncomplete=RedirectToHTML, so the shopper picks one on Buckaroo's page.
const buckarooHost = (ctx: Ctx) => (ctx.mode === 'live' ? 'checkout.buckaroo.nl' : 'testcheckout.buckaroo.nl');
function buckarooAuth(ctx: Ctx, method: string, url: string, body: string) {
  const websiteKey = need(ctx.config.website_key, 'Add your Buckaroo website key in Shop settings');
  const uri = encodeURIComponent(url.replace(/^https?:\/\//, '')).toLowerCase();
  const content = body ? createHash('md5').update(body, 'utf8').digest('base64') : '';
  const nonce = randomBytes(16).toString('hex');
  const time = String(Math.floor(Date.now() / 1000));
  const sig = createHmac('sha256', ctx.secret || '').update(`${websiteKey}${method}${uri}${time}${nonce}${content}`, 'utf8').digest('base64');
  return `hmac ${websiteKey}:${sig}:${nonce}:${time}`;
}
const buckarooError = (r: { status: number; json: any }) => {
  const errs = r.json?.RequestErrors || {};
  const first = [...(errs.ChannelErrors || []), ...(errs.ServiceErrors || []), ...(errs.ActionErrors || []), ...(errs.ParameterErrors || []), ...(errs.CustomParameterErrors || [])][0];
  return providerError('Buckaroo', { status: r.status, json: { message: first?.ErrorMessage || r.json?.Status?.SubCode?.Description || r.json?.Status?.Code?.Description || r.json?.Message, ...r.json } });
};
const buckarooStatus = (code: number, detail: string | null): Checked => {
  if (code === 190) return { status: 'approved', detail: null };
  if (code === 490 || code === 491 || code === 492) return { status: 'failed', detail };
  if (code === 690) return { status: 'declined', detail };
  if (code === 890 || code === 891) return { status: 'cancelled', detail: null };
  return { status: 'pending', detail: null };   // 790 pending input, 791 processing, 792 awaiting consumer, 793 on hold
};
const buckaroo: ExtraAdapter = {
  async start(ctx, input) {
    const url = `https://${buckarooHost(ctx)}/json/Transaction`;
    const ret = back(input);
    const body = JSON.stringify({
      Currency: input.currency, AmountDebit: Number(decimal(input.amount, input.currency)), Invoice: input.reference.slice(0, 255),
      Description: (input.description || input.reference).slice(0, 255), ReturnURL: ret, ReturnURLCancel: ret, ReturnURLError: ret, ReturnURLReject: ret,
      ContinueOnIncomplete: 'RedirectToHTML',
      ...(ctx.config.services ? { ServicesSelectableByClient: String(ctx.config.services) } : {}),
      ...(input.ip ? { ClientIP: { Type: input.ip.includes(':') ? 1 : 0, Address: input.ip } } : {})
    });
    const r = await providerFetch(url, { method: 'POST', headers: json({ Authorization: buckarooAuth(ctx, 'POST', url, body), Culture: 'en-US' }), body });
    const redirect = r.json?.RequiredAction?.RedirectURL;
    if (!r.ok || !r.json?.Key || !redirect) throw buckarooError(r);
    return { status: 'pending', provider_ref: String(r.json.Key), pay_url: String(redirect), detail: null };
  },
  async check(ctx, ref) {
    const url = `https://${buckarooHost(ctx)}/json/Transaction/Status/${encodeURIComponent(ref)}`;
    const r = await providerFetch(url, { headers: json({ Authorization: buckarooAuth(ctx, 'GET', url, ''), Culture: 'en-US' }) });
    if (!r.ok) throw buckarooError(r);
    const desc = r.json?.Status?.SubCode?.Description || r.json?.Status?.Code?.Description;
    return buckarooStatus(Number(r.json?.Status?.Code?.Code), desc ? String(desc).slice(0, 200) : null);
  }
};

// ---- Klarna (Hosted Payment Page over Klarna Payments) -------------------------------------------------------
// 1) Klarna Payments session, 2) HPP session pointing at it with place_order_mode CAPTURE_ORDER, so a
// COMPLETED HPP session carries an order_id for an order Klarna already placed and captured.
const KLARNA_HOSTS: Record<string, { live: string; test: string }> = {
  eu: { live: 'https://api.klarna.com', test: 'https://api.playground.klarna.com' },
  na: { live: 'https://api-na.klarna.com', test: 'https://api-na.playground.klarna.com' },
  oc: { live: 'https://api-oc.klarna.com', test: 'https://api-oc.playground.klarna.com' }
};
const klarnaBase = (ctx: Ctx) => (KLARNA_HOSTS[String(ctx.config.region || 'eu')] || KLARNA_HOSTS.eu)[ctx.mode === 'live' ? 'live' : 'test'];
const klarnaAuth = (ctx: Ctx) => basic(need(ctx.config.username, 'Add your Klarna API username in Shop settings'), ctx.secret || '');
const klarnaError = (r: { status: number; json: any }) => providerError('Klarna', { status: r.status, json: { message: r.json?.error_messages?.[0] || r.json?.error_code, ...r.json } });
const klarna: ExtraAdapter = {
  async start(ctx, input) {
    const country = need(ctx.config.country, 'Add the country your Klarna account sells in (e.g. SE, DE, GB) in Shop settings').toUpperCase();
    const base = klarnaBase(ctx);
    const auth = klarnaAuth(ctx);
    const total = minor(input.amount, input.currency);
    const name = (input.description || input.reference).slice(0, 255);
    const kp = await providerFetch(`${base}/payments/v1/sessions`, {
      method: 'POST', headers: json({ Authorization: auth }),
      body: JSON.stringify({
        intent: 'buy', purchase_country: country, purchase_currency: input.currency, locale: String(ctx.config.locale || `en-${country}`),
        order_amount: total, order_tax_amount: 0, merchant_reference1: input.reference.slice(0, 255),
        order_lines: [{ type: 'physical', name, quantity: 1, unit_price: total, tax_rate: 0, total_amount: total, total_tax_amount: 0 }],
        ...(input.customer_email ? { billing_address: { email: input.customer_email, country } } : {})
      })
    });
    if (!kp.ok || !kp.json?.session_id) throw klarnaError(kp);
    const ret = back(input);
    const r = await providerFetch(`${base}/hpp/v1/sessions`, {
      method: 'POST', headers: json({ Authorization: auth }),
      body: JSON.stringify({
        payment_session_url: `${base}/payments/v1/sessions/${kp.json.session_id}`,
        merchant_urls: { success: ret, cancel: ret, back: ret, failure: ret, error: ret },
        options: { place_order_mode: 'CAPTURE_ORDER' }
      })
    });
    if (!r.ok || !r.json?.session_id || !r.json?.redirect_url) throw klarnaError(r);
    return { status: 'pending', provider_ref: String(r.json.session_id), pay_url: String(r.json.redirect_url), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${klarnaBase(ctx)}/hpp/v1/sessions/${encodeURIComponent(ref)}`, { headers: json({ Authorization: klarnaAuth(ctx) }) });
    if (!r.ok) throw klarnaError(r);
    const s = String(r.json?.status || '');
    if (s === 'COMPLETED') return r.json?.order_id ? { status: 'approved', detail: null } : { status: 'pending', detail: 'Klarna authorised the payment but no order was placed' };
    if (s === 'FAILED') return { status: 'declined', detail: null };
    if (s === 'CANCELLED' || s === 'DISABLED') return { status: 'cancelled', detail: null };
    if (s === 'ERROR') return { status: 'failed', detail: null };
    const exp = Date.parse(String(r.json?.expires_at || ''));
    if (Number.isFinite(exp) && exp < Date.now()) return { status: 'cancelled', detail: 'The Klarna session expired' };
    return pending();   // WAITING, IN_PROGRESS
  }
};

// ---- Helcim (Canada, United States) -------------------------------------------------------------------------
// HelcimPay.js is a modal only, so we create a Helcim invoice and send the customer to its online view
// (https://<subdomain>.myhelcim.com/order/?token=...), where Helcim takes the payment.
const HELCIM = 'https://api.helcim.com/v2';
const helcimError = (r: { status: number; json: any }) => {
  const e = r.json?.errors;
  const msg = Array.isArray(e) ? e[0] : e && typeof e === 'object' ? Object.values(e)[0] : undefined;
  return providerError('Helcim', { status: r.status, json: { message: msg, ...r.json } });
};
const helcim: ExtraAdapter = {
  async start(ctx, input) {
    const sub = need(ctx.config.subdomain, 'Add your Helcim subdomain (the part before .myhelcim.com) in Shop settings').toLowerCase();
    if (!/^[a-z0-9-]+$/.test(sub)) throw new RouteError('The Helcim subdomain should be just the part before .myhelcim.com');
    if (input.currency !== 'CAD' && input.currency !== 'USD') throw new RouteError('Helcim takes CAD and USD only');
    const r = await providerFetch(`${HELCIM}/invoices`, {
      method: 'POST', headers: json({ 'api-token': ctx.secret || '' }),
      body: JSON.stringify({
        currency: input.currency, invoiceNumber: input.reference.slice(0, 50), type: 'INVOICE', status: 'DUE',
        lineItems: [{ description: (input.description || input.reference).slice(0, 255), quantity: 1, price: Number(decimal(input.amount, input.currency)) }],
        notes: input.description.slice(0, 500)
      })
    });
    if (!r.ok || !r.json?.invoiceId || !r.json?.token) throw helcimError(r);
    return { status: 'pending', provider_ref: String(r.json.invoiceId), pay_url: `https://${sub}.myhelcim.com/order/?token=${encodeURIComponent(String(r.json.token))}`, detail: null };
  },
  async check(ctx, ref) {
    if (!/^\d+$/.test(ref)) throw new RouteError('That Helcim invoice reference isn’t valid');
    const r = await providerFetch(`${HELCIM}/invoices/${ref}`, { headers: json({ 'api-token': ctx.secret || '' }) });
    if (!r.ok) throw helcimError(r);
    const s = String(r.json?.status || '').toUpperCase();
    const due = Number(r.json?.amountDue);
    const paid = Number(r.json?.amountPaid);
    if (s === 'PAID' || s === 'COMPLETED' || s === 'SHIPPED' || (paid > 0 && due === 0)) return { status: 'approved', detail: null };
    if (s === 'CANCELLED') return { status: 'cancelled', detail: null };
    if (s === 'REFUNDED') return { status: 'cancelled', detail: 'The invoice was refunded' };
    return pending();   // DUE, OVERDUE, IN_PROGRESS
  }
};

// ---- Afterpay / Clearpay (AU, NZ, US, CA, UK) -------------------------------------------------------------
// Global API. The checkout token is the reference; check() runs Capture Full Payment, which Afterpay makes
// idempotent on the token: 412 = the shopper has not confirmed yet, 402 = token expired or invalid.
const afterpayBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://global-api.afterpay.com' : 'https://global-api-sandbox.afterpay.com');
const afterpayHeaders = (ctx: Ctx) => {
  const merchant = need(ctx.config.merchant_id, 'Add your Afterpay / Clearpay merchant id in Shop settings');
  return json({ Authorization: basic(merchant, ctx.secret || ''), 'User-Agent': `GetlyERP/1.0 (Merchant/${merchant})` });
};
const afterpay: ExtraAdapter = {
  async start(ctx, input) {
    if (!input.customer_email) throw new RouteError('Afterpay / Clearpay needs the customer’s email. Add it to the customer first.');
    const { first, last } = nameParts(input);
    const ret = back(input);
    const r = await providerFetch(`${afterpayBase(ctx)}/v2/checkouts`, {
      method: 'POST', headers: afterpayHeaders(ctx),
      body: JSON.stringify({
        amount: { amount: decimal(input.amount, input.currency), currency: input.currency },
        consumer: { email: input.customer_email, givenNames: first, surname: last },
        merchant: { redirectConfirmUrl: ret, redirectCancelUrl: ret },
        merchantReference: input.reference.slice(0, 128),
        items: [{ name: (input.description || input.reference).slice(0, 255), quantity: 1, price: { amount: decimal(input.amount, input.currency), currency: input.currency } }]
      })
    });
    if (!r.ok || !r.json?.token || !r.json?.redirectCheckoutUrl) throw providerError('Afterpay', r);
    return { status: 'pending', provider_ref: String(r.json.token), pay_url: String(r.json.redirectCheckoutUrl), detail: null };
  },
  async check(ctx, ref) {
    const r = await providerFetch(`${afterpayBase(ctx)}/v2/payments/capture`, {
      method: 'POST', headers: afterpayHeaders(ctx), body: JSON.stringify({ token: ref })
    });
    if (r.status === 412) return pending();   // invalid_order_transaction_status: shopper hasn't confirmed yet
    if (r.status === 402) return { status: 'cancelled', detail: 'The Afterpay checkout expired' };
    if (!r.ok) throw providerError('Afterpay', r);
    const st = String(r.json?.status || '');
    const state = String(r.json?.paymentState || '');
    if (st === 'APPROVED' && (state === 'CAPTURED' || state === '')) return { status: 'approved', detail: null };
    if (st === 'DECLINED' || state === 'CAPTURE_DECLINED' || state === 'AUTH_DECLINED') return { status: 'declined', detail: null };
    if (state === 'VOIDED' || state === 'EXPIRED' || state === 'REVERSED') return { status: 'cancelled', detail: null };
    return pending();
  }
};

export const ADAPTERS: Record<string, ExtraAdapter> = {
  payu, swedbank_pay, vipps_mobilepay, comgate, paynl, liqpay, wayforpay, fondy, buckaroo, klarna, helcim, afterpay
};
