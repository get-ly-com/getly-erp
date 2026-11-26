import { createHmac, createHash, randomBytes } from 'crypto';
import { RouteError, back, basic, decimal, json, minor, providerError, providerFetch } from '@/lib/payAdapters';
import type { Checked, Ctx, StartInput, Started, Status } from '@/lib/payAdapters';
import type { ExtraAdapter } from '@/lib/payExtra/types';

// Europe, group 1: Rapyd, Airwallex, Revolut, Viva, MultiSafepay, Payplug, Stancer, Unzer, Przelewy24, Tpay,
// Barion, GoPay and Nexi Nets Easy. Every call uses the company's OWN keys; status is always polled from the
// gateway itself (no webhooks, never a browser redirect). Nothing here runs at import time, because
// payAdapters imports this file back through lib/payExtra.

const pending = (provider_ref: string, pay_url: string): Started => ({ status: 'pending', provider_ref, pay_url, detail: null });
const done = (status: Status, detail: string | null = null): Checked => ({ status, detail });
const need = (value: unknown, message: string) => {
  const v = String(value ?? '').trim();
  if (!v) throw new RouteError(message);
  return v;
};
const secretOf = (ctx: Ctx, name: string) => need(ctx.secret, `Add your ${name} key in Shop settings`);
// Two-part secrets are stored as JSON in the one Vault secret
const twoSecrets = (ctx: Ctx, name: string, keys: string[]) => {
  let v: any = null;
  try { v = JSON.parse(String(ctx.secret || '')); } catch { /* fall through */ }
  if (!v || typeof v !== 'object' || !keys.every((k) => typeof v[k] === 'string' && v[k].trim())) {
    throw new RouteError(`Re-enter the ${name} keys in Shop settings (${keys.join(' and ')})`);
  }
  return Object.fromEntries(keys.map((k) => [k, String(v[k]).trim()])) as Record<string, string>;
};
const enc = encodeURIComponent;

// ---- Rapyd -----------------------------------------------------------------------------------------------
// Signed headers: signature = base64(hex(HMAC-SHA256(lower(method) + path + salt + timestamp + access_key + secret_key + body, secret_key)))
const rapydBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://api.rapyd.net' : 'https://sandboxapi.rapyd.net');
async function rapydCall(ctx: Ctx, method: 'get' | 'post', path: string, payload?: Record<string, unknown>, idempotency?: string) {
  const accessKey = need(ctx.config.access_key, 'Add your Rapyd access key in Shop settings');
  const secretKey = secretOf(ctx, 'Rapyd secret');
  const body = payload ? JSON.stringify(payload) : '';
  const salt = randomBytes(8).toString('hex');
  const timestamp = String(Math.floor(Date.now() / 1000));
  const hex = createHmac('sha256', secretKey).update(`${method}${path}${salt}${timestamp}${accessKey}${secretKey}${body}`).digest('hex');
  const signature = Buffer.from(hex).toString('base64');
  const r = await providerFetch(`${rapydBase(ctx)}${path}`, {
    method: method.toUpperCase(),
    headers: json({ access_key: accessKey, salt, timestamp, signature, ...(idempotency ? { idempotency } : {}) }),
    ...(payload ? { body } : {})
  });
  if (!r.ok || r.json?.status?.status === 'ERROR') {
    throw providerError('Rapyd', { status: r.status, json: { message: r.json?.status?.message || r.json?.status?.error_code, ...(r.json || {}) } });
  }
  return r.json?.data || {};
}

// ---- Airwallex -------------------------------------------------------------------------------------------
const airwallexBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://api.airwallex.com' : 'https://api.sandbox.airwallex.com');
async function airwallexToken(ctx: Ctx) {
  const clientId = need(ctx.config.client_id, 'Add your Airwallex client ID in Shop settings');
  const r = await providerFetch(`${airwallexBase(ctx)}/api/v1/authentication/login`, {
    method: 'POST', headers: json({ 'x-client-id': clientId, 'x-api-key': secretOf(ctx, 'Airwallex API') }), body: '{}'
  });
  if (!r.ok || !r.json?.token) throw providerError('Airwallex', r);
  return String(r.json.token);
}

// ---- Revolut Merchant API ----------------------------------------------------------------------------------
const revolutBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://merchant.revolut.com' : 'https://sandbox-merchant.revolut.com');
const revolutHeaders = (ctx: Ctx) => json({ Authorization: `Bearer ${secretOf(ctx, 'Revolut secret API')}`, 'Revolut-Api-Version': '2024-05-01' });

// ---- Viva (Smart Checkout payment order, Basic auth with Merchant ID + API key) -----------------------------
// Order codes are 16-digit numbers that can pass JavaScript's safe integer range, so the create answer is read
// as text (same timeout and no-redirect rules as providerFetch) to keep every digit.
const vivaWeb = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://www.vivapayments.com' : 'https://demo.vivapayments.com');
const VIVA_CURRENCY: Record<string, number> = { EUR: 978, GBP: 826, RON: 946, PLN: 985, CZK: 203, HUF: 348, SEK: 752, DKK: 208 };
const vivaAuth = (ctx: Ctx) => basic(need(ctx.config.merchant_id, 'Add your Viva Merchant ID in Shop settings'), secretOf(ctx, 'Viva API'));
async function vivaCreate(ctx: Ctx, body: string) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  try {
    const res = await fetch(`${vivaWeb(ctx)}/api/orders`, { method: 'POST', headers: json({ Authorization: vivaAuth(ctx) }), body, signal: controller.signal, redirect: 'error' });
    const text = await res.text();
    let parsed: any = null;
    try { parsed = JSON.parse(text); } catch { /* not JSON */ }
    const code = /"orderCode"\s*:\s*"?(\d{6,})"?/i.exec(text)?.[1] || '';
    return { ok: res.ok, status: res.status, json: parsed, code };
  } catch (err: any) {
    throw new RouteError(err?.name === 'AbortError' ? 'The payment provider took too long to answer' : 'The payment provider couldn’t be reached', 502);
  } finally {
    clearTimeout(timer);
  }
}

// ---- MultiSafepay ------------------------------------------------------------------------------------------
const mspBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://api.multisafepay.com/v1/json' : 'https://testapi.multisafepay.com/v1/json');
const mspHeaders = (ctx: Ctx) => json({ api_key: secretOf(ctx, 'MultiSafepay API') });

// ---- Payplug (one host; the key decides test or live) ------------------------------------------------------
const PAYPLUG = 'https://api.payplug.com/v1';
const payplugHeaders = (ctx: Ctx) => json({ Authorization: `Bearer ${secretOf(ctx, 'Payplug secret')}`, 'PayPlug-Version': '2019-08-06' });

// ---- Stancer (one host; stest_ / sprod_ key decides the mode) ----------------------------------------------
const STANCER = 'https://api.stancer.com/v2';
const STANCER_CURRENCIES = ['EUR', 'AUD', 'CAD', 'CHF', 'DKK', 'GBP', 'NOK', 'PLN', 'SEK', 'USD'];

// ---- Unzer (Payment Page v1, Basic auth with the private key) ----------------------------------------------
const unzerBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://api.unzer.com/v1' : 'https://sbx-api.unzer.com/v1');
const unzerAuth = (ctx: Ctx) => basic(secretOf(ctx, 'Unzer private'), '');

// ---- Przelewy24 (REST v1) ----------------------------------------------------------------------------------
const p24Base = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://secure.przelewy24.pl' : 'https://sandbox.przelewy24.pl');
const p24Ids = (ctx: Ctx) => {
  const merchantId = Number(need(ctx.config.merchant_id, 'Add your Przelewy24 merchant ID in Shop settings'));
  const posId = Number(String(ctx.config.pos_id || '').trim() || merchantId);
  if (!Number.isInteger(merchantId) || !Number.isInteger(posId)) throw new RouteError('The Przelewy24 merchant ID and POS ID must be numbers');
  return { merchantId, posId };
};
const p24Keys = (ctx: Ctx) => twoSecrets(ctx, 'Przelewy24', ['api_key', 'crc']);
const p24Sign = (fields: Record<string, unknown>) => createHash('sha384').update(JSON.stringify(fields)).digest('hex');
const p24Auth = (ctx: Ctx) => basic(String(p24Ids(ctx).posId), p24Keys(ctx).api_key);

// ---- Tpay OpenAPI ------------------------------------------------------------------------------------------
const tpayBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://api.tpay.com' : 'https://openapi.sandbox.tpay.com');
async function tpayToken(ctx: Ctx) {
  const clientId = need(ctx.config.client_id, 'Add your Tpay client ID in Shop settings');
  const r = await providerFetch(`${tpayBase(ctx)}/oauth/auth`, {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: new URLSearchParams({ client_id: clientId, client_secret: secretOf(ctx, 'Tpay client secret') }).toString()
  });
  if (!r.ok || !r.json?.access_token) throw providerError('Tpay', r);
  return String(r.json.access_token);
}
const tpayError = (r: { status: number; json: any }) =>
  providerError('Tpay', { status: r.status, json: { message: r.json?.errors?.[0]?.errorMessage || r.json?.errors?.[0]?.message, ...(r.json || {}) } });

// ---- Barion (POS key in the x-pos-key header) --------------------------------------------------------------
const barionBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://api.barion.com' : 'https://api.test.barion.com');
const barionError = (r: { status: number; json: any }) =>
  providerError('Barion', { status: r.status, json: { message: r.json?.Errors?.[0]?.Description || r.json?.Errors?.[0]?.Title || r.json?.errors?.[0]?.description, ...(r.json || {}) } });

// ---- GoPay -------------------------------------------------------------------------------------------------
const gopayBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://gate.gopay.cz/api' : 'https://gw.sandbox.gopay.com/api');
async function gopayToken(ctx: Ctx) {
  const clientId = need(ctx.config.client_id, 'Add your GoPay client ID in Shop settings');
  const r = await providerFetch(`${gopayBase(ctx)}/oauth2/token`, {
    method: 'POST',
    headers: { Authorization: basic(clientId, secretOf(ctx, 'GoPay client secret')), 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: 'grant_type=client_credentials&scope=payment-all'
  });
  if (!r.ok || !r.json?.access_token) throw providerError('GoPay', r);
  return String(r.json.access_token);
}
const gopayError = (r: { status: number; json: any }) =>
  providerError('GoPay', { status: r.status, json: { message: r.json?.errors?.[0]?.message || r.json?.errors?.[0]?.error_name, ...(r.json || {}) } });

// ---- Nexi Nets Easy (hosted payment page) ------------------------------------------------------------------
const netsBase = (ctx: Ctx) => (ctx.mode === 'live' ? 'https://api.dibspayment.eu/v1' : 'https://test.api.dibspayment.eu/v1');
const netsHeaders = (ctx: Ctx) => json({ Authorization: secretOf(ctx, 'Nets Easy secret') });
const netsError = (r: { status: number; json: any }) => {
  const errs = r.json?.errors;
  const first = errs && typeof errs === 'object' ? Object.values(errs).flat()[0] : null;
  return providerError('Nets Easy', { status: r.status, json: { message: first || r.json?.message, ...(r.json || {}) } });
};

export const ADAPTERS: Record<string, ExtraAdapter> = {
  rapyd: {
    async start(ctx: Ctx, input: StartInput) {
      const country = need(ctx.config.country, 'Add your Rapyd country (two letters, e.g. GB) in Shop settings').toUpperCase();
      const data = await rapydCall(ctx, 'post', '/v1/checkout', {
        amount: Number(decimal(input.amount, input.currency)), currency: input.currency, country,
        merchant_reference_id: input.reference.slice(0, 255), description: input.description.slice(0, 255),
        complete_checkout_url: back(input), cancel_checkout_url: back(input),
        complete_payment_url: back(input), error_payment_url: back(input),
        metadata: { reference: input.reference }
      }, input.reference);
      if (!data.id || !data.redirect_url) throw new RouteError('Rapyd did not return a checkout page', 502);
      return pending(String(data.id), String(data.redirect_url));
    },
    async check(ctx: Ctx, ref: string) {
      const data = await rapydCall(ctx, 'get', `/v1/checkout/${enc(ref)}`);
      const pay = data.payment || {};
      const ps = String(pay.status || '').toUpperCase();
      if (ps === 'CLO' || pay.paid === true) return done('approved');
      if (ps === 'CAN') return done('cancelled');
      if (ps === 'EXP' || String(data.status || '').toUpperCase() === 'EXP') return done('cancelled', 'The checkout page expired');
      if (ps === 'ERR') return done('failed', pay.failure_message ? String(pay.failure_message).slice(0, 200) : null);
      if (ps === 'REV') return done('cancelled', 'The payment was reversed');
      return done('pending');   // NEW checkout, or ACT (e.g. bank transfer or cash still waiting)
    }
  },

  airwallex: {
    // Single-use Payment Link (fixed amount). Airwallex keeps the shopper on its own result page; it has no return URL.
    async start(ctx: Ctx, input: StartInput) {
      const token = await airwallexToken(ctx);
      const r = await providerFetch(`${airwallexBase(ctx)}/api/v1/pa/payment_links/create`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
        body: JSON.stringify({
          title: (input.description || input.reference).slice(0, 100), description: input.description.slice(0, 500),
          amount: Number(decimal(input.amount, input.currency)), currency: input.currency, reusable: false,
          reference: input.reference.slice(0, 64), metadata: { reference: input.reference }
        })
      });
      if (!r.ok || !r.json?.id || !r.json?.url) throw providerError('Airwallex', r);
      return pending(String(r.json.id), String(r.json.url));
    },
    async check(ctx: Ctx, ref: string) {
      const token = await airwallexToken(ctx);
      const r = await providerFetch(`${airwallexBase(ctx)}/api/v1/pa/payment_links/${enc(ref)}`, { headers: json({ Authorization: `Bearer ${token}` }) });
      if (!r.ok) throw providerError('Airwallex', r);
      if (String(r.json?.status || '').toUpperCase() === 'PAID') return done('approved');
      if (r.json?.active === false) return done('cancelled', 'The pay link was turned off or expired');
      return done('pending');
    }
  },

  revolut_pay: {
    async start(ctx: Ctx, input: StartInput) {
      const r = await providerFetch(`${revolutBase(ctx)}/api/orders`, {
        method: 'POST', headers: revolutHeaders(ctx),
        body: JSON.stringify({
          amount: minor(input.amount, input.currency), currency: input.currency, description: input.description.slice(0, 1024),
          redirect_url: back(input), merchant_order_data: { reference: input.reference.slice(0, 1024) },
          ...(input.customer_email ? { customer: { email: input.customer_email } } : {})
        })
      });
      if (!r.ok || !r.json?.id || !r.json?.checkout_url) throw providerError('Revolut', r);
      return pending(String(r.json.id), String(r.json.checkout_url));
    },
    async check(ctx: Ctx, ref: string) {
      const r = await providerFetch(`${revolutBase(ctx)}/api/orders/${enc(ref)}`, { headers: revolutHeaders(ctx) });
      if (!r.ok) throw providerError('Revolut', r);
      const s = String(r.json?.state || '').toLowerCase();
      if (s === 'completed' || s === 'authorised') return done('approved');   // authorised only shows up with manual capture
      if (s === 'cancelled') return done('cancelled');
      if (s === 'failed') return done('failed');
      return done('pending');   // pending, processing
    }
  },

  viva_wallet: {
    // Success / failure return pages are set on the Viva payment source, not per order.
    async start(ctx: Ctx, input: StartInput) {
      const sourceCode = need(ctx.config.source_code, 'Add your Viva payment source code in Shop settings');
      const currencyCode = VIVA_CURRENCY[input.currency];
      if (!currencyCode) throw new RouteError(`Viva Smart Checkout can’t take ${input.currency}. It supports ${Object.keys(VIVA_CURRENCY).join(', ')}.`);
      const r = await vivaCreate(ctx, JSON.stringify({
        amount: minor(input.amount, input.currency), currencyCode, sourceCode,
        customerTrns: input.description.slice(0, 2048), merchantTrns: input.reference.slice(0, 2048),
        ...(input.customer_email ? { email: input.customer_email } : {}),
        ...(input.customer_name ? { fullName: input.customer_name.slice(0, 100) } : {})
      }));
      if (!r.ok || !r.code) throw providerError('Viva', { status: r.status, json: { message: r.json?.ErrorText || r.json?.message, ...(r.json || {}) } });
      return pending(r.code, `${vivaWeb(ctx)}/web/checkout?ref=${r.code}`);
    },
    async check(ctx: Ctx, ref: string) {
      if (!/^\d{6,}$/.test(ref)) throw new RouteError('That Viva order code isn’t valid');
      const r = await providerFetch(`${vivaWeb(ctx)}/api/orders/${ref}`, { headers: json({ Authorization: vivaAuth(ctx) }) });
      if (!r.ok) throw providerError('Viva', { status: r.status, json: { message: r.json?.ErrorText, ...(r.json || {}) } });
      const state = Number(r.json?.StateId ?? r.json?.stateId);
      if (state === 3) return done('approved');               // Paid
      if (state === 1) return done('cancelled', 'The payment order expired');
      if (state === 2) return done('cancelled');
      return done('pending');                                  // 0 = pending
    }
  },

  multisafepay: {
    async start(ctx: Ctx, input: StartInput) {
      const orderId = input.reference.slice(0, 50);
      const r = await providerFetch(`${mspBase(ctx)}/orders`, {
        method: 'POST', headers: mspHeaders(ctx),
        body: JSON.stringify({
          type: 'redirect', order_id: orderId, currency: input.currency, amount: minor(input.amount, input.currency),
          description: input.description.slice(0, 200),
          payment_options: { redirect_url: back(input), cancel_url: back(input) },
          ...(input.customer_email ? { customer: { email: input.customer_email } } : {})
        })
      });
      const url = r.json?.data?.payment_url;
      if (!r.ok || r.json?.success === false || !url) throw providerError('MultiSafepay', { status: r.status, json: { message: r.json?.error_info, ...(r.json || {}) } });
      return pending(String(r.json?.data?.order_id || orderId), String(url));
    },
    async check(ctx: Ctx, ref: string) {
      const r = await providerFetch(`${mspBase(ctx)}/orders/${enc(ref)}`, { headers: mspHeaders(ctx) });
      if (!r.ok || r.json?.success === false) throw providerError('MultiSafepay', { status: r.status, json: { message: r.json?.error_info, ...(r.json || {}) } });
      const s = String(r.json?.data?.status || '').toLowerCase();
      if (s === 'completed') return done('approved');
      if (s === 'declined') return done('declined');
      if (s === 'expired') return done('cancelled', 'The payment page expired');
      if (s === 'void' || s === 'cancelled' || s === 'canceled') return done('cancelled');
      if (s === 'refunded' || s === 'chargedback') return done('cancelled', `The payment was ${s === 'refunded' ? 'refunded' : 'charged back'}`);
      return done('pending');   // initialized, uncleared (waiting for a manual capture), shipped
    }
  },

  payplug: {
    async start(ctx: Ctx, input: StartInput) {
      if (input.currency !== 'EUR') throw new RouteError('Payplug only takes payments in EUR');
      const person: Record<string, string> = {};
      if (input.customer_email) person.email = input.customer_email;
      if (input.customer_name) {
        const [first, ...rest] = input.customer_name.trim().split(/\s+/);
        person.first_name = first.slice(0, 100);
        if (rest.length) person.last_name = rest.join(' ').slice(0, 100);
      }
      const r = await providerFetch(`${PAYPLUG}/payments`, {
        method: 'POST', headers: payplugHeaders(ctx),
        body: JSON.stringify({
          amount: minor(input.amount, 'EUR'), currency: 'EUR',
          billing: person, shipping: { ...person, delivery_type: 'DIGITAL_GOODS' },
          hosted_payment: { return_url: back(input), cancel_url: back(input) },
          metadata: { reference: input.reference.slice(0, 255), description: input.description.slice(0, 255) }
        })
      });
      const url = r.json?.hosted_payment?.payment_url;
      if (!r.ok || !r.json?.id || !url) throw providerError('Payplug', r);
      return pending(String(r.json.id), String(url));
    },
    async check(ctx: Ctx, ref: string) {
      const r = await providerFetch(`${PAYPLUG}/payments/${enc(ref)}`, { headers: payplugHeaders(ctx) });
      if (!r.ok) throw providerError('Payplug', r);
      if (r.json?.is_paid === true) return done('approved');
      const code = String(r.json?.failure?.code || '');
      if (code) {
        const msg = r.json?.failure?.message ? String(r.json.failure.message).slice(0, 200) : null;
        return done(['aborted', 'canceled', 'cancelled', 'timeout'].includes(code) ? 'cancelled' : 'declined', msg);
      }
      return done('pending');
    }
  },

  stancer: {
    async start(ctx: Ctx, input: StartInput) {
      if (!STANCER_CURRENCIES.includes(input.currency)) throw new RouteError(`Stancer can’t take ${input.currency}`);
      const desc = input.description.slice(0, 64).padEnd(3, '.');
      const r = await providerFetch(`${STANCER}/payment_intents/`, {
        method: 'POST', headers: json({ Authorization: basic(secretOf(ctx, 'Stancer secret'), '') }),
        body: JSON.stringify({
          amount: minor(input.amount, input.currency), currency: input.currency.toLowerCase(), description: desc,
          order_id: input.reference.slice(0, 36), unique_id: input.reference.slice(0, 36), return_url: back(input)
        })
      });
      if (!r.ok || !r.json?.id || !r.json?.url) throw providerError('Stancer', r);
      return pending(String(r.json.id), String(r.json.url));
    },
    async check(ctx: Ctx, ref: string) {
      const r = await providerFetch(`${STANCER}/payment_intents/${enc(ref)}`, { headers: json({ Authorization: basic(secretOf(ctx, 'Stancer secret'), '') }) });
      if (!r.ok) throw providerError('Stancer', r);
      const s = String(r.json?.status || '');
      if (s === 'captured' || s === 'authorized') return done('approved');   // capture defaults to true, so authorized goes on to captured
      if (s === 'canceled') return done('cancelled');
      if (s === 'unpaid') return done('declined');
      return done('pending');   // require_payment_method, require_authentication, require_authorization, processing
    }
  },

  unzer: {
    async start(ctx: Ctx, input: StartInput) {
      const r = await providerFetch(`${unzerBase(ctx)}/paypage/charge`, {
        method: 'POST', headers: json({ Authorization: unzerAuth(ctx) }),
        body: JSON.stringify({
          amount: Number(decimal(input.amount, input.currency)), currency: input.currency, returnUrl: back(input),
          orderId: input.reference.slice(0, 64), shopName: String(ctx.company || '').slice(0, 100) || undefined
        })
      });
      const paymentId = r.json?.resources?.paymentId;
      if (!r.ok || r.json?.isError || !paymentId || !r.json?.redirectUrl) {
        throw providerError('Unzer', { status: r.status, json: { message: r.json?.errors?.[0]?.merchantMessage, ...(r.json || {}) } });
      }
      return pending(String(paymentId), String(r.json.redirectUrl));
    },
    async check(ctx: Ctx, ref: string) {
      const r = await providerFetch(`${unzerBase(ctx)}/payments/${enc(ref)}`, { headers: json({ Authorization: unzerAuth(ctx) }) });
      if (!r.ok || r.json?.isError) throw providerError('Unzer', { status: r.status, json: { message: r.json?.errors?.[0]?.merchantMessage, ...(r.json || {}) } });
      const s = String(r.json?.state?.name || '').toLowerCase();
      if (s === 'completed') return done('approved');
      if (s === 'canceled' || s === 'cancelled') return done('cancelled');
      if (s === 'chargeback') return done('cancelled', 'The payment was charged back');
      return done('pending');   // create, pending, partly, payment_review
    }
  },

  przelewy24: {
    async start(ctx: Ctx, input: StartInput) {
      if (!input.customer_email) throw new RouteError('Przelewy24 needs the customer’s email. Add it to the customer first.');
      const { merchantId, posId } = p24Ids(ctx);
      const { crc } = p24Keys(ctx);
      const sessionId = input.reference.slice(0, 100);
      const amount = minor(input.amount, input.currency);
      const r = await providerFetch(`${p24Base(ctx)}/api/v1/transaction/register`, {
        method: 'POST', headers: json({ Authorization: p24Auth(ctx) }),
        body: JSON.stringify({
          merchantId, posId, sessionId, amount, currency: input.currency, description: input.description.slice(0, 1024),
          email: input.customer_email, ...(input.customer_name ? { client: input.customer_name.slice(0, 40) } : {}),
          country: String(ctx.config.country || 'PL').toUpperCase(), language: String(ctx.config.language || 'pl').toLowerCase(),
          urlReturn: back(input), encoding: 'UTF-8',
          sign: p24Sign({ sessionId, merchantId, amount, currency: input.currency, crc })
        })
      });
      const token = r.json?.data?.token;
      if (!r.ok || !token) throw providerError('Przelewy24', r);
      return pending(sessionId, `${p24Base(ctx)}/trnRequest/${enc(String(token))}`);
    },
    async check(ctx: Ctx, ref: string) {
      const r = await providerFetch(`${p24Base(ctx)}/api/v1/transaction/by/sessionId/${enc(ref)}`, { headers: json({ Authorization: p24Auth(ctx) }) });
      if (r.status === 404) return done('pending');   // not paid yet
      if (!r.ok) throw providerError('Przelewy24', r);
      const t = r.json?.data || {};
      const status = Number(t.status);
      if (status === 2) return done('approved');
      if (status === 3) return done('cancelled', 'The payment was returned');
      if (status === 1) {
        // Paid but not yet verified: Przelewy24 returns the money unless the merchant verifies it
        const { merchantId, posId } = p24Ids(ctx);
        const { crc } = p24Keys(ctx);
        const orderId = Number(t.orderId);
        const v = await providerFetch(`${p24Base(ctx)}/api/v1/transaction/verify`, {
          method: 'PUT', headers: json({ Authorization: p24Auth(ctx) }),
          body: JSON.stringify({
            merchantId, posId, sessionId: ref, amount: Number(t.amount), currency: t.currency, orderId,
            sign: p24Sign({ sessionId: ref, orderId, amount: Number(t.amount), currency: t.currency, crc })
          })
        });
        if (!v.ok) throw providerError('Przelewy24', v);
        return String(v.json?.data?.status || '').toLowerCase() === 'success' ? done('approved') : done('pending');
      }
      return done('pending');   // 0 = no payment yet
    }
  },

  tpay: {
    async start(ctx: Ctx, input: StartInput) {
      if (!input.customer_email) throw new RouteError('Tpay needs the customer’s email. Add it to the customer first.');
      const token = await tpayToken(ctx);
      const r = await providerFetch(`${tpayBase(ctx)}/transactions`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
        body: JSON.stringify({
          amount: Number(decimal(input.amount, input.currency)), currency: input.currency,
          description: input.description.slice(0, 128), hiddenDescription: input.reference.slice(0, 255),
          payer: { email: input.customer_email, name: (input.customer_name || 'Customer').slice(0, 255) },
          callbacks: { payerUrls: { success: back(input), error: back(input) }, notification: { url: `${input.origin}/pay/done` } }
        })
      });
      if (!r.ok || r.json?.result === 'failed' || !r.json?.transactionId || !r.json?.transactionPaymentUrl) throw tpayError(r);
      return pending(String(r.json.transactionId), String(r.json.transactionPaymentUrl));
    },
    async check(ctx: Ctx, ref: string) {
      const token = await tpayToken(ctx);
      const r = await providerFetch(`${tpayBase(ctx)}/transactions/${enc(ref)}`, { headers: json({ Authorization: `Bearer ${token}` }) });
      if (!r.ok) throw tpayError(r);
      const s = String(r.json?.status || '').toLowerCase();
      if (s === 'correct' || s === 'paid') return done('approved');
      if (s === 'canceled' || s === 'cancelled') return done('cancelled');
      if (s === 'refund') return done('cancelled', 'The payment was refunded');
      return done('pending');
    }
  },

  barion: {
    async start(ctx: Ctx, input: StartInput) {
      const payee = need(ctx.config.payee_email, 'Add the email of your Barion wallet (payee) in Shop settings');
      const total = Number(decimal(input.amount, input.currency));
      const r = await providerFetch(`${barionBase(ctx)}/v2/Payment/Start`, {
        method: 'POST', headers: json({ 'x-pos-key': secretOf(ctx, 'Barion POS') }),
        body: JSON.stringify({
          PaymentType: 'Immediate', GuestCheckOut: true, FundingSources: ['All'],
          PaymentRequestId: input.reference.slice(0, 100), OrderNumber: input.reference.slice(0, 100),
          ...(input.customer_email ? { PayerHint: input.customer_email } : {}),
          RedirectUrl: back(input), CallbackUrl: `${input.origin}/pay/done`,   // Barion requires a callback URL; status is still polled
          Locale: String(ctx.config.locale || 'en-US'), Currency: input.currency,
          Transactions: [{
            POSTransactionId: input.reference.slice(0, 100), Payee: payee, Total: total,
            Items: [{ Name: input.description.slice(0, 250) || input.reference, Description: input.description.slice(0, 500) || input.reference, Quantity: 1, Unit: 'pcs', UnitPrice: total, ItemTotal: total }]
          }]
        })
      });
      if (!r.ok || !r.json?.PaymentId || !r.json?.GatewayUrl) throw barionError(r);
      return pending(String(r.json.PaymentId), String(r.json.GatewayUrl));
    },
    async check(ctx: Ctx, ref: string) {
      const r = await providerFetch(`${barionBase(ctx)}/v4/payment/${enc(ref)}/paymentstate`, { headers: json({ 'x-pos-key': secretOf(ctx, 'Barion POS') }) });
      if (!r.ok) throw barionError(r);
      const s = String(r.json?.Status ?? '');
      if (s === 'Succeeded' || s === '40') return done('approved');
      if (s === 'Canceled' || s === '30') return done('cancelled');
      if (s === 'Expired' || s === '70') return done('cancelled', 'The payment expired');
      if (s === 'Failed' || s === '50') return done('failed');
      return done('pending');   // Prepared, Started, InProgress, Waiting, PartiallySucceeded
    }
  },

  gopay: {
    async start(ctx: Ctx, input: StartInput) {
      const goid = need(ctx.config.goid, 'Add your GoPay GoID in Shop settings');
      const token = await gopayToken(ctx);
      const amount = minor(input.amount, input.currency);
      const r = await providerFetch(`${gopayBase(ctx)}/payments/payment`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
        body: JSON.stringify({
          ...(input.customer_email ? { payer: { contact: { email: input.customer_email } } } : {}),
          target: { type: 'ACCOUNT', goid: Number(goid) },
          amount, currency: input.currency, order_number: input.reference.slice(0, 128), order_description: input.description.slice(0, 256),
          items: [{ name: (input.description || input.reference).slice(0, 256), amount, count: 1 }],
          callback: { return_url: back(input), notification_url: `${input.origin}/pay/done` },   // GoPay requires a notification URL
          lang: String(ctx.config.lang || 'EN').toUpperCase()
        })
      });
      if (!r.ok || !r.json?.id || !r.json?.gw_url) throw gopayError(r);
      return pending(String(r.json.id), String(r.json.gw_url));
    },
    async check(ctx: Ctx, ref: string) {
      if (!/^\d+$/.test(ref)) throw new RouteError('That GoPay payment id isn’t valid');
      const token = await gopayToken(ctx);
      const r = await providerFetch(`${gopayBase(ctx)}/payments/payment/${ref}`, { headers: json({ Authorization: `Bearer ${token}` }) });
      if (!r.ok) throw gopayError(r);
      const s = String(r.json?.state || '').toUpperCase();
      if (s === 'PAID' || s === 'AUTHORIZED') return done('approved');
      if (s === 'CANCELED') return done('cancelled');
      if (s === 'TIMEOUTED') return done('cancelled', 'The payment timed out');
      if (s === 'REFUNDED' || s === 'PARTIALLY_REFUNDED') return done('cancelled', 'The payment was refunded');
      return done('pending');   // CREATED, PAYMENT_METHOD_CHOSEN
    }
  },

  nets_easy: {
    async start(ctx: Ctx, input: StartInput) {
      const termsUrl = need(ctx.config.terms_url, 'Add the link to your terms and conditions in Shop settings (Nets Easy requires it)');
      const amount = minor(input.amount, input.currency);
      const r = await providerFetch(`${netsBase(ctx)}/payments`, {
        method: 'POST', headers: netsHeaders(ctx),
        body: JSON.stringify({
          order: {
            items: [{ reference: input.reference.slice(0, 128), name: (input.description || input.reference).slice(0, 128), quantity: 1, unit: 'pcs', unitPrice: amount, grossTotalAmount: amount, netTotalAmount: amount }],
            amount, currency: input.currency, reference: input.reference.slice(0, 128)
          },
          checkout: {
            integrationType: 'HostedPaymentPage', returnUrl: back(input), cancelUrl: back(input), termsUrl, charge: true,
            ...(input.customer_email ? { consumer: { email: input.customer_email } } : {})
          }
        })
      });
      if (!r.ok || !r.json?.paymentId || !r.json?.hostedPaymentPageUrl) throw netsError(r);
      return pending(String(r.json.paymentId), String(r.json.hostedPaymentPageUrl));
    },
    async check(ctx: Ctx, ref: string) {
      const r = await providerFetch(`${netsBase(ctx)}/payments/${enc(ref)}`, { headers: netsHeaders(ctx) });
      if (!r.ok) throw netsError(r);
      const p = r.json?.payment || {};
      const due = Number(p.orderDetails?.amount || 0);
      const sum = p.summary || {};
      const charged = Number(sum.chargedAmount || 0);
      const reserved = Number(sum.reservedAmount || 0);
      if (charged > 0 && charged >= due) return done('approved');
      if (reserved > 0 && reserved >= due) return done('approved');   // reserved = authorised; charge:true captures it
      if (Number(sum.cancelledAmount || 0) > 0 || p.terminated) return done('cancelled');
      return done('pending');
    }
  }
};
