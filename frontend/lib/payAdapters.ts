import { RouteError } from '@/lib/serverDb';

// Server-side adapters for the payment partners built into the till (see supabase-migration-130).
// Each one starts a payment and later checks it. Most return a pay link the till shows as a QR code;
// M-Pesa pushes a prompt straight to the customer's phone. Keys come from Vault via
// commerce.card_server_context and never reach the browser.

export type Status = 'pending' | 'approved' | 'declined' | 'cancelled' | 'failed';
export type Started = { status: Status; provider_ref: string; pay_url: string | null; detail: string | null };
export type Checked = { status: Status; detail: string | null };
export type Ctx = { provider: string; partner: string | null; mode: 'test' | 'live'; config: Record<string, any>; secret: string | null; currency: string; company: string };
export type StartInput = { amount: number; currency: string; reference: string; description: string; origin: string; phone?: string };

const ZERO_DECIMAL = new Set(['BIF', 'CLP', 'DJF', 'GNF', 'JPY', 'KMF', 'KRW', 'MGA', 'PYG', 'RWF', 'UGX', 'VND', 'VUV', 'XAF', 'XOF', 'XPF']);
export const minor = (amount: number, currency: string) => Math.round(amount * (ZERO_DECIMAL.has(currency) ? 1 : 100));

export const mapStatus = (raw: any): Status => {
  const s = String(raw || '').toLowerCase();
  if (['approved', 'paid', 'succeeded', 'success', 'successful', 'captured', 'completed', 'complete', 'authorized', 'settled'].includes(s)) return 'approved';
  if (['declined', 'rejected', 'denied'].includes(s)) return 'declined';
  if (['cancelled', 'canceled', 'expired', 'voided', 'reversed'].includes(s)) return 'cancelled';
  if (['failed', 'error'].includes(s)) return 'failed';
  return 'pending';
};

export async function providerFetch(url: string, init: RequestInit) {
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

export const providerError = (name: string, r: { status: number; json: any }) => {
  const j = r.json || {};
  const msg = j.error?.message || j.error?.description || j.errorMessage || j.message || j.error_message || (typeof j.error === 'string' ? j.error : '') || j.errors?.[0]?.message;
  if (r.status === 401 || r.status === 403) return new RouteError(`${name} refused the key. Check it in Shop settings.`, 502);
  return new RouteError(`${name} said: ${msg ? String(msg).slice(0, 200) : `error ${r.status}`}`, 502);
};

const basic = (user: string, pass: string) => `Basic ${Buffer.from(`${user}:${pass}`).toString('base64')}`;
const json = (headers: Record<string, string>) => ({ 'Content-Type': 'application/json', Accept: 'application/json', ...headers });
const doneUrl = (origin: string) => `${origin}/pay/done`;

// Safaricom wants 2547XXXXXXXX
export const kenyanPhone = (raw: string) => {
  const digits = String(raw || '').replace(/\D/g, '');
  if (/^254[17]\d{8}$/.test(digits)) return digits;
  if (/^0[17]\d{8}$/.test(digits)) return `254${digits.slice(1)}`;
  if (/^[17]\d{8}$/.test(digits)) return `254${digits}`;
  return '';
};

// ---- M-Pesa (Daraja STK push) -----------------------------------------------------------------
const mpesaBase = (mode: string) => (mode === 'live' ? 'https://api.safaricom.co.ke' : 'https://sandbox.safaricom.co.ke');
const mpesaSecrets = (secret: string) => {
  try { const s = JSON.parse(secret); return { consumer_secret: String(s.consumer_secret || ''), passkey: String(s.passkey || '') }; }
  catch { throw new RouteError('Re-enter the M-Pesa consumer secret and passkey in Shop settings'); }
};
const nairobiStamp = () => {
  const parts = new Intl.DateTimeFormat('en-GB', { timeZone: 'Africa/Nairobi', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false })
    .formatToParts(new Date()).reduce((acc: Record<string, string>, p) => ({ ...acc, [p.type]: p.value }), {});
  return `${parts.year}${parts.month}${parts.day}${parts.hour === '24' ? '00' : parts.hour}${parts.minute}${parts.second}`;
};
async function mpesaToken(ctx: Ctx) {
  const { consumer_secret } = mpesaSecrets(ctx.secret || '');
  const r = await providerFetch(`${mpesaBase(ctx.mode)}/oauth/v1/generate?grant_type=client_credentials`, { headers: { Authorization: basic(ctx.config.consumer_key, consumer_secret) } });
  if (!r.ok || !r.json?.access_token) throw providerError('M-Pesa', r);
  return r.json.access_token as string;
}
const mpesaPassword = (ctx: Ctx, stamp: string) => Buffer.from(`${ctx.config.shortcode}${mpesaSecrets(ctx.secret || '').passkey}${stamp}`).toString('base64');

// ---- Start ----------------------------------------------------------------------------------
export async function startPayment(ctx: Ctx, input: StartInput): Promise<Started> {
  const { amount, currency, reference, description, origin } = input;
  const secret = ctx.secret || '';
  const live = ctx.mode === 'live';

  switch (ctx.provider) {
    case 'paystack': {
      const r = await providerFetch('https://api.paystack.co/transaction/initialize', {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}` }),
        body: JSON.stringify({ email: ctx.config.email, amount: minor(amount, currency), currency, reference, callback_url: doneUrl(origin), metadata: { description } })
      });
      if (!r.ok || !r.json?.status || !r.json?.data?.authorization_url) throw providerError('Paystack', r);
      return { status: 'pending', provider_ref: r.json.data.reference || reference, pay_url: r.json.data.authorization_url, detail: null };
    }
    case 'flutterwave': {
      const r = await providerFetch('https://api.flutterwave.com/v3/payments', {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}` }),
        body: JSON.stringify({ tx_ref: reference, amount, currency, redirect_url: doneUrl(origin), customer: { email: ctx.config.email }, customizations: { title: ctx.company, description } })
      });
      if (!r.ok || r.json?.status !== 'success' || !r.json?.data?.link) throw providerError('Flutterwave', r);
      return { status: 'pending', provider_ref: reference, pay_url: r.json.data.link, detail: null };
    }
    case 'mpesa': {
      if (currency !== 'KES') throw new RouteError('M-Pesa takes payments in Kenyan shillings (KES). Set the shop currency to KES.');
      const phone = kenyanPhone(input.phone || '');
      if (!phone) throw new RouteError('Enter the customer’s M-Pesa phone number, like 0712 345 678');
      const token = await mpesaToken(ctx);
      const stamp = nairobiStamp();
      const r = await providerFetch(`${mpesaBase(ctx.mode)}/mpesa/stkpush/v1/processrequest`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
        body: JSON.stringify({
          BusinessShortCode: ctx.config.shortcode, Password: mpesaPassword(ctx, stamp), Timestamp: stamp,
          TransactionType: ctx.config.kind === 'till' ? 'CustomerBuyGoodsOnline' : 'CustomerPayBillOnline',
          Amount: Math.max(1, Math.round(amount)), PartyA: phone, PartyB: ctx.config.party_b || ctx.config.shortcode, PhoneNumber: phone,
          CallBackURL: `${origin}/api/pos/mpesa-callback`, AccountReference: reference.slice(-12), TransactionDesc: 'Shop sale'
        })
      });
      if (!r.ok || String(r.json?.ResponseCode) !== '0' || !r.json?.CheckoutRequestID) throw providerError('M-Pesa', r);
      return { status: 'pending', provider_ref: r.json.CheckoutRequestID, pay_url: null, detail: 'A payment prompt was sent to the customer’s phone. They enter their M-Pesa PIN to pay.' };
    }
    case 'mercadopago': {
      const r = await providerFetch('https://api.mercadopago.com/checkout/preferences', {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}`, 'X-Idempotency-Key': reference }),
        body: JSON.stringify({ items: [{ title: description, quantity: 1, unit_price: amount, currency_id: currency }], external_reference: reference, back_urls: { success: doneUrl(origin) } })
      });
      const url = live ? r.json?.init_point : (r.json?.sandbox_init_point || r.json?.init_point);
      if (!r.ok || !url) throw providerError('Mercado Pago', r);
      return { status: 'pending', provider_ref: reference, pay_url: url, detail: null };
    }
    case 'xendit': {
      const r = await providerFetch('https://api.xendit.co/v2/invoices', {
        method: 'POST', headers: json({ Authorization: basic(secret, '') }),
        body: JSON.stringify({ external_id: reference, amount, currency, description, success_redirect_url: doneUrl(origin) })
      });
      if (!r.ok || !r.json?.id || !r.json?.invoice_url) throw providerError('Xendit', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.invoice_url, detail: null };
    }
    case 'moyasar': {
      const r = await providerFetch('https://api.moyasar.com/v1/invoices', {
        method: 'POST', headers: json({ Authorization: basic(secret, '') }),
        body: JSON.stringify({ amount: minor(amount, currency), currency, description, success_url: doneUrl(origin), metadata: { reference } })
      });
      if (!r.ok || !r.json?.id || !r.json?.url) throw providerError('Moyasar', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.url, detail: null };
    }
    case 'sumup': {
      const r = await providerFetch('https://api.sumup.com/v0.1/checkouts', {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}` }),
        body: JSON.stringify({ checkout_reference: reference, amount, currency, merchant_code: ctx.config.merchant_code, description, redirect_url: doneUrl(origin), hosted_checkout: { enabled: true } })
      });
      const url = r.json?.hosted_checkout_url;
      if (!r.ok || !r.json?.id || !url) throw providerError('SumUp', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: url, detail: null };
    }
    case 'adyen': {
      const base = live ? `https://${ctx.config.live_prefix}-checkout-live.adyenpayments.com/checkout/v71` : 'https://checkout-test.adyen.com/v71';
      const r = await providerFetch(`${base}/paymentLinks`, {
        method: 'POST', headers: json({ 'X-API-Key': secret, 'Idempotency-Key': reference }),
        body: JSON.stringify({ amount: { value: minor(amount, currency), currency }, merchantAccount: ctx.config.merchant_account, reference, description, returnUrl: doneUrl(origin) })
      });
      if (!r.ok || !r.json?.id || !r.json?.url) throw providerError('Adyen', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.url, detail: null };
    }
    default:
      throw new RouteError('This payment provider isn’t built in');
  }
}

// ---- Check ----------------------------------------------------------------------------------
export async function checkPayment(ctx: Ctx, ref: string): Promise<Checked> {
  const secret = ctx.secret || '';
  const live = ctx.mode === 'live';
  switch (ctx.provider) {
    case 'paystack': {
      const r = await providerFetch(`https://api.paystack.co/transaction/verify/${encodeURIComponent(ref)}`, { headers: { Authorization: `Bearer ${secret}` } });
      if (r.status === 400 || r.status === 404) return { status: 'pending', detail: null };
      if (!r.ok) throw providerError('Paystack', r);
      const s = String(r.json?.data?.status || '');
      if (s === 'success') return { status: 'approved', detail: null };
      if (s === 'failed') return { status: 'declined', detail: r.json?.data?.gateway_response || null };
      if (s === 'reversed') return { status: 'cancelled', detail: 'Reversed' };
      return { status: 'pending', detail: null };   // abandoned / ongoing: the customer can still pay
    }
    case 'flutterwave': {
      const r = await providerFetch(`https://api.flutterwave.com/v3/transactions/verify_by_reference?tx_ref=${encodeURIComponent(ref)}`, { headers: { Authorization: `Bearer ${secret}` } });
      if (r.status === 400 || r.status === 404) return { status: 'pending', detail: null };
      if (!r.ok) throw providerError('Flutterwave', r);
      const s = String(r.json?.data?.status || '').toLowerCase();
      return { status: s === 'successful' ? 'approved' : s === 'failed' ? 'declined' : 'pending', detail: r.json?.data?.processor_response || null };
    }
    case 'mpesa': {
      const token = await mpesaToken(ctx);
      const stamp = nairobiStamp();
      const r = await providerFetch(`${mpesaBase(ctx.mode)}/mpesa/stkpushquery/v1/query`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
        body: JSON.stringify({ BusinessShortCode: ctx.config.shortcode, Password: mpesaPassword(ctx, stamp), Timestamp: stamp, CheckoutRequestID: ref })
      });
      // Still waiting for the customer's PIN
      if (String(r.json?.errorCode || '') === '500.001.1001') return { status: 'pending', detail: null };
      if (!r.ok) throw providerError('M-Pesa', r);
      const code = String(r.json?.ResultCode ?? '');
      if (code === '0') return { status: 'approved', detail: null };
      if (code === '1032') return { status: 'cancelled', detail: 'The customer cancelled on their phone' };
      if (code === '1037') return { status: 'failed', detail: 'The customer’s phone couldn’t be reached' };
      if (code === '') return { status: 'pending', detail: null };
      return { status: 'declined', detail: r.json?.ResultDesc || null };
    }
    case 'mercadopago': {
      const r = await providerFetch(`https://api.mercadopago.com/v1/payments/search?external_reference=${encodeURIComponent(ref)}&sort=date_created&criteria=desc`, { headers: { Authorization: `Bearer ${secret}` } });
      if (!r.ok) throw providerError('Mercado Pago', r);
      const results: any[] = r.json?.results || [];
      if (results.some((p) => p.status === 'approved')) return { status: 'approved', detail: null };
      if (results.length && results.every((p) => p.status === 'rejected')) return { status: 'pending', detail: 'The last card was rejected; the customer can try another' };
      return { status: 'pending', detail: null };
    }
    case 'xendit': {
      const r = await providerFetch(`https://api.xendit.co/v2/invoices/${encodeURIComponent(ref)}`, { headers: { Authorization: basic(secret, '') } });
      if (!r.ok) throw providerError('Xendit', r);
      return { status: mapStatus(r.json?.status), detail: null };
    }
    case 'moyasar': {
      const r = await providerFetch(`https://api.moyasar.com/v1/invoices/${encodeURIComponent(ref)}`, { headers: { Authorization: basic(secret, '') } });
      if (!r.ok) throw providerError('Moyasar', r);
      const s = String(r.json?.status || '');
      return { status: s === 'paid' ? 'approved' : s === 'canceled' || s === 'expired' ? 'cancelled' : 'pending', detail: null };
    }
    case 'sumup': {
      const r = await providerFetch(`https://api.sumup.com/v0.1/checkouts/${encodeURIComponent(ref)}`, { headers: { Authorization: `Bearer ${secret}` } });
      if (!r.ok) throw providerError('SumUp', r);
      return { status: mapStatus(r.json?.status), detail: null };
    }
    case 'adyen': {
      const base = live ? `https://${ctx.config.live_prefix}-checkout-live.adyenpayments.com/checkout/v71` : 'https://checkout-test.adyen.com/v71';
      const r = await providerFetch(`${base}/paymentLinks/${encodeURIComponent(ref)}`, { headers: { 'X-API-Key': secret } });
      if (!r.ok) throw providerError('Adyen', r);
      const s = String(r.json?.status || '');
      return { status: s === 'completed' ? 'approved' : s === 'expired' ? 'cancelled' : 'pending', detail: null };
    }
    default:
      throw new RouteError('This payment provider isn’t built in');
  }
}

export const BUILT_IN = new Set(['paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen']);
