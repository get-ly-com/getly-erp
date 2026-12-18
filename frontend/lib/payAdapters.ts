import { createHmac, createPrivateKey, createSign, randomBytes, timingSafeEqual } from 'crypto';
import { publicUrl } from '@/lib/publicAddress';
import { RouteError } from '@/lib/serverDb';
import { EXTRA_ADAPTERS } from '@/lib/payExtra';
import { EXTRA_SPECS } from '@/lib/gatewaySpecs';

export { RouteError };

// Server-side adapters for every payment gateway a company can connect with its OWN keys
// (migrations 130 and 953). The till and invoice "Pay now" links both use them.
// Each one starts a payment and later checks it with the gateway itself. Most return a pay link
// (the till shows it as a QR code; invoice links redirect to it); M-Pesa pushes a prompt straight to
// the customer's phone. Keys come from Vault (commerce.card_server_context /
// accounting.paylink_context) and never reach the browser.

export type Status = 'pending' | 'approved' | 'declined' | 'cancelled' | 'failed';
export type Started = { status: Status; provider_ref: string; pay_url: string | null; detail: string | null };
export type Checked = { status: Status; detail: string | null };
export type Ctx = { provider: string; partner: string | null; mode: 'test' | 'live'; config: Record<string, any>; secret: string | null; currency: string; company: string };
export type StartInput = {
  amount: number; currency: string; reference: string; description: string; origin: string; phone?: string;
  return_url?: string;                       // where the gateway sends the customer back (default: /pay/done)
  customer_name?: string; customer_email?: string;
  ip?: string;                               // the customer's IP (iyzico and PayTR need it)
};

export const ZERO_DECIMAL = new Set(['BIF', 'CLP', 'DJF', 'GNF', 'JPY', 'KMF', 'KRW', 'MGA', 'PYG', 'RWF', 'UGX', 'VND', 'VUV', 'XAF', 'XOF', 'XPF']);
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

export const basic = (user: string, pass: string) => `Basic ${Buffer.from(`${user}:${pass}`).toString('base64')}`;
export const json = (headers: Record<string, string>) => ({ 'Content-Type': 'application/json', Accept: 'application/json', ...headers });
export const back = (input: StartInput) => input.return_url || `${input.origin}/pay/done`;
// Decimal amount as a string, the way PayPal and Mollie want it
export const decimal = (amount: number, currency: string) => (ZERO_DECIMAL.has(currency) || currency === 'HUF' || currency === 'TWD' ? Math.round(amount).toFixed(0) : amount.toFixed(2));

// Safaricom wants 2547XXXXXXXX
export const kenyanPhone = (raw: string) => {
  const digits = String(raw || '').replace(/\D/g, '');
  if (/^254[17]\d{8}$/.test(digits)) return digits;
  if (/^0[17]\d{8}$/.test(digits)) return `254${digits.slice(1)}`;
  if (/^[17]\d{8}$/.test(digits)) return `254${digits}`;
  return '';
};


// ---- Alipay through Antom (Ant International's merchant API) --------------------------------------
// Every request is signed with the merchant's own RSA private key (from the Antom dashboard):
// "POST <path>\n<client-id>.<request-time>.<body>", SHA256withRSA, base64, URL-encoded.
// Sandbox uses the same host with /ams/sandbox/api instead of /ams/api.
const ANTOM_HOSTS: Record<string, string> = {
  sea: 'https://open-sea-global.alipay.com', na: 'https://open-na-global.alipay.com',
  de: 'https://open-de-global.alipay.com', us: 'https://open.antglobal-us.com'
};
export const ANTOM_METHODS = ['ALIPAY_CN', 'ALIPAY_HK', 'GCASH', 'DANA', 'KAKAOPAY', 'TRUEMONEY', 'TNG', 'BOOST', 'RABBIT_LINE_PAY', 'EZLINK', 'NAVERPAY', 'TOSSPAY', 'PAYPAY'];
function antomKey(secret: string) {
  const raw = String(secret || '').trim();
  // Antom shows the key as one long line; accept that or a full PEM block, even with the line breaks lost
  const body = raw.replace(/-----(BEGIN|END)[A-Z ]*-----/g, '').replace(/\s+/g, '');
  if (!/^[A-Za-z0-9+/=]{200,}$/.test(body)) throw new RouteError('Re-enter your Antom private key in Shop settings');
  const lines = body.match(/.{1,64}/g)!.join('\n');
  for (const type of ['PRIVATE KEY', 'RSA PRIVATE KEY']) {
    try { return createPrivateKey(`-----BEGIN ${type}-----\n${lines}\n-----END ${type}-----\n`); } catch { /* try the other format */ }
  }
  throw new RouteError('That Antom private key could not be read. Paste the private key you generated, not the public key.');
}
async function antomCall(ctx: Ctx, endpoint: 'payments/pay' | 'payments/inquiryPayment', payload: Record<string, unknown>) {
  const clientId = String(ctx.config.client_id || '');
  if (!clientId) throw new RouteError('Add your Antom client id in Shop settings');
  const host = ANTOM_HOSTS[String(ctx.config.region || 'sea')] || ANTOM_HOSTS.sea;
  const path = `${ctx.mode === 'live' ? '/ams/api' : '/ams/sandbox/api'}/v1/${endpoint}`;
  const body = JSON.stringify(payload);
  const time = String(Date.now());
  const signature = encodeURIComponent(createSign('RSA-SHA256').update(`POST ${path}\n${clientId}.${time}.${body}`).sign(antomKey(ctx.secret || ''), 'base64'));
  return providerFetch(`${host}${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json; charset=UTF-8', 'client-id': clientId, 'request-time': time, signature: `algorithm=RSA256,keyVersion=1,signature=${signature}` },
    body
  });
}
const antomError = (r: { status: number; json: any }) => {
  const res = r.json?.result || {};
  if (res.resultCode === 'INVALID_SIGNATURE' || res.resultCode === 'KEY_NOT_FOUND' || res.resultCode === 'INVALID_CLIENT') return new RouteError('Antom refused the client id or key. Check them in Shop settings, and that the public key is uploaded to Antom.', 502);
  return new RouteError(`Alipay said: ${String(res.resultMessage || res.resultCode || `error ${r.status}`).slice(0, 200)}`, 502);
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


// ---- Tabby and Tamara (Gulf buy now, pay later) -------------------------------------------------------
// Both send the customer to a hosted checkout; once the customer finishes, we confirm and capture.
const TABBY = 'https://api.tabby.ai/api/v2';
const tamaraBase = (mode: string) => (mode === 'live' ? 'https://api.tamara.co' : 'https://api-sandbox.tamara.co');
const BNPL_COUNTRY: Record<string, string> = { SAR: 'SA', AED: 'AE', KWD: 'KW', BHD: 'BH', QAR: 'QA', OMR: 'OM' };
const bnplBuyer = (input: StartInput, name: string) => {
  if (!input.customer_email || !input.phone) throw new RouteError(`${name} needs the customer's email and mobile number. Add them to the customer first.`);
  const [first, ...rest] = String(input.customer_name || 'Customer').trim().split(/\s+/);
  return { first: first.slice(0, 50), last: rest.join(' ').slice(0, 50) || first.slice(0, 50), email: input.customer_email, phone: String(input.phone).replace(/[^\d+]/g, '') };
};

// ---- "Your own API": any local gateway or bank -------------------------------------------------
// Their API must be a public https host, never something inside our network
export const safeUrl = (raw: string) => {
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

// ---- PayPal ---------------------------------------------------------------------------------------
const paypalBase = (mode: string) => (mode === 'live' ? 'https://api-m.paypal.com' : 'https://api-m.sandbox.paypal.com');
async function paypalToken(ctx: Ctx) {
  const r = await providerFetch(`${paypalBase(ctx.mode)}/v1/oauth2/token`, {
    method: 'POST', headers: { Authorization: basic(ctx.config.client_id, ctx.secret || ''), 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: 'grant_type=client_credentials'
  });
  if (!r.ok || !r.json?.access_token) throw providerError('PayPal', r);
  return r.json.access_token as string;
}

// ---- Square, PayTabs, Checkout.com ------------------------------------------------------------------
const squareBase = (mode: string) => (mode === 'live' ? 'https://connect.squareup.com' : 'https://connect.squareupsandbox.com');
const squareHeaders = (secret: string) => json({ Authorization: `Bearer ${secret}`, 'Square-Version': '2024-10-17' });
const PAYTABS_HOST: Record<string, string> = {
  sa: 'secure.paytabs.sa', ae: 'secure.paytabs.com', eg: 'secure-egypt.paytabs.com', om: 'secure-oman.paytabs.com',
  jo: 'secure-jordan.paytabs.com', iq: 'secure-iraq.paytabs.com', global: 'secure-global.paytabs.com'
};
const paytabsBase = (ctx: Ctx) => `https://${PAYTABS_HOST[ctx.config.region] || PAYTABS_HOST.global}`;
const checkoutBase = (mode: string) => (mode === 'live' ? 'https://api.checkout.com' : 'https://api.sandbox.checkout.com');


// ---- dLocal (Pakistan, Turkey and ~35 emerging markets) ---------------------------------------------
const dlocalBase = (mode: string) => (mode === 'live' ? 'https://api.dlocal.com' : 'https://sandbox.dlocal.com');
const jsonSecret = (secret: string, name: string, keys: string[]) => {
  try {
    const v = JSON.parse(secret);
    if (keys.every((k) => typeof v[k] === 'string' && v[k])) return v as Record<string, string>;
  } catch { /* fall through */ }
  throw new RouteError(`Re-enter the ${name} keys in Shop settings`);
};
function dlocalHeaders(ctx: Ctx, body: string) {
  const { trans_key, secret_key } = jsonSecret(ctx.secret || '', 'dLocal', ['trans_key', 'secret_key']);
  const date = new Date().toISOString();
  const sig = createHmac('sha256', secret_key).update(`${ctx.config.login}${date}${body}`).digest('hex');
  return json({ 'X-Date': date, 'X-Login': ctx.config.login, 'X-Trans-Key': trans_key, 'X-Version': '2.1', Authorization: `V2-HMAC-SHA256, Signature: ${sig}` });
}

// ---- iyzico (Turkey) ----------------------------------------------------------------------------------
const iyzicoBase = (mode: string) => (mode === 'live' ? 'https://api.iyzipay.com' : 'https://sandbox-api.iyzipay.com');
function iyzicoHeaders(ctx: Ctx, path: string, body: string) {
  const rnd = `${Date.now()}${randomBytes(4).toString('hex')}`;
  const sig = createHmac('sha256', ctx.secret || '').update(rnd + path + body).digest('hex');
  const auth = Buffer.from(`apiKey:${ctx.config.api_key}&randomKey:${rnd}&signature:${sig}`).toString('base64');
  return json({ Authorization: `IYZWSv2 ${auth}`, 'x-iyzi-rnd': rnd });
}

// ---- PayTR (Turkey) -----------------------------------------------------------------------------------
const paytrToken = (key: string, salt: string, text: string) => createHmac('sha256', key).update(text + salt).digest('base64');
const form = (fields: Record<string, string | number>) => new URLSearchParams(Object.entries(fields).map(([k, v]) => [k, String(v)])).toString();


// ---- SSLCommerz and bKash (Bangladesh) ------------------------------------------------------------------
const sslBase = (mode: string) => (mode === 'live' ? 'https://securepay.sslcommerz.com' : 'https://sandbox.sslcommerz.com');
const bkashBase = (mode: string) => (mode === 'live' ? 'https://tokenized.pay.bka.sh/v1.2.0-beta' : 'https://tokenized.sandbox.bka.sh/v1.2.0-beta');
async function bkashToken(ctx: Ctx) {
  const { password, app_secret } = jsonSecret(ctx.secret || '', 'bKash', ['password', 'app_secret']);
  const r = await providerFetch(`${bkashBase(ctx.mode)}/tokenized/checkout/token/grant`, {
    method: 'POST', headers: json({ username: ctx.config.username, password }),
    body: JSON.stringify({ app_key: ctx.config.app_key, app_secret })
  });
  if (!r.ok || !r.json?.id_token) throw providerError('bKash', { status: r.status, json: { message: r.json?.statusMessage || r.json?.msg, ...r.json } });
  return r.json.id_token as string;
}
const bkashHeaders = (ctx: Ctx, token: string) => json({ Authorization: token, 'X-APP-Key': ctx.config.app_key });

// ---- Paymob (Egypt, plus KSA, UAE, Oman, Pakistan) ----------------------------------------------------
const PAYMOB_HOST: Record<string, string> = { egypt: 'accept.paymob.com', ksa: 'ksa.paymob.com', uae: 'uae.paymob.com', oman: 'oman.paymob.com', pakistan: 'pakistan.paymob.com' };
const paymobBase = (ctx: Ctx) => `https://${PAYMOB_HOST[ctx.config.region] || PAYMOB_HOST.egypt}`;


// ---- Monnify (Nigeria) ---------------------------------------------------------------------------------
const monnifyBase = (mode: string) => (mode === 'live' ? 'https://api.monnify.com' : 'https://sandbox.monnify.com');
async function monnifyToken(ctx: Ctx) {
  const r = await providerFetch(`${monnifyBase(ctx.mode)}/api/v1/auth/login`, { method: 'POST', headers: json({ Authorization: basic(ctx.config.api_key, ctx.secret || '') }), body: '{}' });
  if (!r.ok || !r.json?.responseBody?.accessToken) throw providerError('Monnify', { status: r.status, json: { message: r.json?.responseMessage, ...r.json } });
  return r.json.responseBody.accessToken as string;
}

// ---- Pesapal (Kenya, Uganda, Tanzania, Rwanda, Malawi, Zambia, Zimbabwe) ----------------------------------
const pesapalBase = (mode: string) => (mode === 'live' ? 'https://pay.pesapal.com/v3' : 'https://cybqa.pesapal.com/pesapalv3');
async function pesapalToken(ctx: Ctx) {
  const r = await providerFetch(`${pesapalBase(ctx.mode)}/api/Auth/RequestToken`, {
    method: 'POST', headers: json({}), body: JSON.stringify({ consumer_key: ctx.config.consumer_key, consumer_secret: ctx.secret || '' })
  });
  if (!r.ok || !r.json?.token) throw providerError('Pesapal', { status: r.status, json: { message: r.json?.error?.message || r.json?.message, ...r.json } });
  return r.json.token as string;
}
// Pesapal wants a registered notification URL on every order; register ours once per key and reuse it
const pesapalIpn = new Map<string, string>();
async function pesapalIpnId(ctx: Ctx, token: string, origin: string) {
  const cacheKey = `${ctx.mode}:${ctx.config.consumer_key}:${origin}`;
  const known = pesapalIpn.get(cacheKey);
  if (known) return known;
  const r = await providerFetch(`${pesapalBase(ctx.mode)}/api/URLSetup/RegisterIPN`, {
    method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
    body: JSON.stringify({ url: `${origin}/api/paylink/pesapal-ipn`, ipn_notification_type: 'GET' })
  });
  if (!r.ok || !r.json?.ipn_id) throw providerError('Pesapal', r);
  pesapalIpn.set(cacheKey, r.json.ipn_id);
  return r.json.ipn_id as string;
}


// ---- Midtrans (Indonesia) ---------------------------------------------------------------------------------
const midtransSnap = (mode: string) => (mode === 'live' ? 'https://app.midtrans.com' : 'https://app.sandbox.midtrans.com');
const midtransApi = (mode: string) => (mode === 'live' ? 'https://api.midtrans.com' : 'https://api.sandbox.midtrans.com');

// ---- VNPay and MoMo (Vietnam) -----------------------------------------------------------------------------
const vnpayPay = (mode: string) => (mode === 'live' ? 'https://pay.vnpay.vn/vpcpay.html' : 'https://sandbox.vnpayment.vn/paymentv2/vpcpay.html');
const vnpayApi = (mode: string) => (mode === 'live' ? 'https://merchant.vnpay.vn/merchant_webapi/api/transaction' : 'https://sandbox.vnpayment.vn/merchant_webapi/api/transaction');
// VNPay wants Vietnam time as yyyyMMddHHmmss
const hanoiStamp = (d = new Date()) => new Date(d.getTime() + 7 * 3600000).toISOString().replace(/[-:T]/g, '').slice(0, 14);
const vnpaySign = (secret: string, data: string) => createHmac('sha512', secret).update(Buffer.from(data, 'utf-8')).digest('hex');
const momoBase = (mode: string) => (mode === 'live' ? 'https://payment.momo.vn' : 'https://test-payment.momo.vn');
const momoSign = (secret: string, raw: string) => createHmac('sha256', secret).update(raw).digest('hex');
// The redirect helper turns gateway returns (which add their own ?params) into a clean visit to the pay page
const viaBack = (input: StartInput) => (input.return_url ? `${input.origin}/api/paylink/back?to=${encodeURIComponent(input.return_url)}` : back(input));


// ---- PayMongo (Philippines) -------------------------------------------------------------------------------
const PAYMONGO = 'https://api.paymongo.com/v1';

// ---- 2C2P (Thailand and South-East Asia): every request and answer is a JWT signed with the merchant secret ---
const twoc2pBase = (mode: string) => (mode === 'live' ? 'https://pgw.2c2p.com/payment/4.3' : 'https://sandbox-pgw.2c2p.com/payment/4.3');
const b64url = (buf: Buffer | string) => Buffer.from(buf).toString('base64').replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_');
function jwtSign(secret: string, payload: Record<string, unknown>) {
  const head = b64url(JSON.stringify({ alg: 'HS256', typ: 'JWT' }));
  const body = b64url(JSON.stringify(payload));
  return `${head}.${body}.${b64url(createHmac('sha256', secret).update(`${head}.${body}`).digest())}`;
}
// Only trust an answer whose signature checks out against the merchant secret
function jwtRead(secret: string, token: string) {
  const [head, body, sig] = String(token || '').split('.');
  const want = Buffer.from(b64url(createHmac('sha256', secret).update(`${head}.${body}`).digest()));
  const got = Buffer.from(String(sig || ''));
  // Timing-safe: a plain !== leaks how much of the signature matched
  if (!head || !body || !sig || want.length !== got.length || !timingSafeEqual(want, got)) throw new RouteError('2C2P sent an answer that could not be verified', 502);
  return JSON.parse(Buffer.from(body.replace(/-/g, '+').replace(/_/g, '/'), 'base64').toString('utf8'));
}


// ---- Billplz (Malaysia) and HitPay (Singapore, Malaysia, Philippines) ---------------------------------------
const billplzBase = (mode: string) => (mode === 'live' ? 'https://www.billplz.com/api/v3' : 'https://www-sandbox.billplz.com/api/v3');
const hitpayBase = (mode: string) => (mode === 'live' ? 'https://api.hit-pay.com/v1' : 'https://api.sandbox.hit-pay.com/v1');


// ---- KOMOJU (Japan, South Korea) ----------------------------------------------------------------------------
const KOMOJU = 'https://komoju.com/api/v1';

// ---- Start ----------------------------------------------------------------------------------
export async function startPayment(ctx: Ctx, input: StartInput): Promise<Started> {
  const { amount, currency, reference, description, origin } = input;
  const secret = ctx.secret || '';
  const live = ctx.mode === 'live';

  switch (ctx.provider) {
    case 'paystack': {
      const r = await providerFetch('https://api.paystack.co/transaction/initialize', {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}` }),
        body: JSON.stringify({ email: ctx.config.email, amount: minor(amount, currency), currency, reference, callback_url: back(input), metadata: { description } })
      });
      if (!r.ok || !r.json?.status || !r.json?.data?.authorization_url) throw providerError('Paystack', r);
      return { status: 'pending', provider_ref: r.json.data.reference || reference, pay_url: r.json.data.authorization_url, detail: null };
    }
    case 'flutterwave': {
      const r = await providerFetch('https://api.flutterwave.com/v3/payments', {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}` }),
        body: JSON.stringify({ tx_ref: reference, amount, currency, redirect_url: back(input), customer: { email: ctx.config.email }, customizations: { title: ctx.company, description } })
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
        body: JSON.stringify({ items: [{ title: description, quantity: 1, unit_price: amount, currency_id: currency }], external_reference: reference, back_urls: { success: back(input) } })
      });
      const url = live ? r.json?.init_point : (r.json?.sandbox_init_point || r.json?.init_point);
      if (!r.ok || !url) throw providerError('Mercado Pago', r);
      return { status: 'pending', provider_ref: reference, pay_url: url, detail: null };
    }
    case 'xendit': {
      const r = await providerFetch('https://api.xendit.co/v2/invoices', {
        method: 'POST', headers: json({ Authorization: basic(secret, '') }),
        body: JSON.stringify({ external_id: reference, amount, currency, description, success_redirect_url: back(input) })
      });
      if (!r.ok || !r.json?.id || !r.json?.invoice_url) throw providerError('Xendit', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.invoice_url, detail: null };
    }
    case 'moyasar': {
      const r = await providerFetch('https://api.moyasar.com/v1/invoices', {
        method: 'POST', headers: json({ Authorization: basic(secret, '') }),
        body: JSON.stringify({ amount: minor(amount, currency), currency, description, success_url: back(input), metadata: { reference } })
      });
      if (!r.ok || !r.json?.id || !r.json?.url) throw providerError('Moyasar', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.url, detail: null };
    }
    case 'sumup': {
      const r = await providerFetch('https://api.sumup.com/v0.1/checkouts', {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}` }),
        body: JSON.stringify({ checkout_reference: reference, amount, currency, merchant_code: ctx.config.merchant_code, description, redirect_url: back(input), hosted_checkout: { enabled: true } })
      });
      const url = r.json?.hosted_checkout_url;
      if (!r.ok || !r.json?.id || !url) throw providerError('SumUp', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: url, detail: null };
    }
    case 'adyen': {
      const base = live ? `https://${ctx.config.live_prefix}-checkout-live.adyenpayments.com/checkout/v71` : 'https://checkout-test.adyen.com/v71';
      const r = await providerFetch(`${base}/paymentLinks`, {
        method: 'POST', headers: json({ 'X-API-Key': secret, 'Idempotency-Key': reference }),
        body: JSON.stringify({ amount: { value: minor(amount, currency), currency }, merchantAccount: ctx.config.merchant_account, reference, description, returnUrl: back(input) })
      });
      if (!r.ok || !r.json?.id || !r.json?.url) throw providerError('Adyen', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.url, detail: null };
    }
    case 'stripe': {
      const body = new URLSearchParams({
        mode: 'payment',
        'line_items[0][quantity]': '1',
        'line_items[0][price_data][currency]': currency.toLowerCase(),
        'line_items[0][price_data][unit_amount]': String(minor(amount, currency)),
        'line_items[0][price_data][product_data][name]': description,
        success_url: back(input),
        'metadata[reference]': reference,
        client_reference_id: reference
      });
      if (input.customer_email) body.set('customer_email', input.customer_email);
      const r = await providerFetch('https://api.stripe.com/v1/checkout/sessions', {
        method: 'POST', headers: { Authorization: `Bearer ${secret}`, 'Content-Type': 'application/x-www-form-urlencoded', 'Idempotency-Key': reference }, body
      });
      if (!r.ok || !r.json?.id) throw providerError('Stripe', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.url, detail: null };
    }
    case 'razorpay': {
      const r = await providerFetch('https://api.razorpay.com/v1/payment_links', {
        method: 'POST', headers: json({ Authorization: basic(ctx.config?.key_id, secret) }),
        body: JSON.stringify({ amount: minor(amount, currency), currency, reference_id: reference.slice(0, 40), description, reminder_enable: false,
          ...(input.return_url ? { callback_url: input.return_url, callback_method: 'get' } : {}) })
      });
      if (!r.ok || !r.json?.id) throw providerError('Razorpay', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.short_url, detail: null };
    }
    case 'paypal': {
      const token = await paypalToken(ctx);
      const r = await providerFetch(`${paypalBase(ctx.mode)}/v2/checkout/orders`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${token}`, 'PayPal-Request-Id': reference }),
        body: JSON.stringify({
          intent: 'CAPTURE',
          purchase_units: [{ reference_id: reference.slice(0, 256), description: description.slice(0, 127), amount: { currency_code: currency, value: decimal(amount, currency) } }],
          application_context: { brand_name: String(ctx.company || '').slice(0, 127) || undefined, user_action: 'PAY_NOW', shipping_preference: 'NO_SHIPPING', return_url: back(input), cancel_url: back(input) }
        })
      });
      const url = (r.json?.links || []).find((l: any) => l.rel === 'approve' || l.rel === 'payer-action')?.href;
      if (!r.ok || !r.json?.id || !url) throw providerError('PayPal', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: url, detail: null };
    }
    case 'mollie': {
      const r = await providerFetch('https://api.mollie.com/v2/payments', {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}`, 'Idempotency-Key': reference }),
        body: JSON.stringify({ amount: { currency, value: decimal(amount, currency) }, description: description.slice(0, 255), redirectUrl: back(input), metadata: { reference } })
      });
      const url = r.json?._links?.checkout?.href;
      if (!r.ok || !r.json?.id || !url) throw providerError('Mollie', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: url, detail: null };
    }
    case 'square': {
      const r = await providerFetch(`${squareBase(ctx.mode)}/v2/online-checkout/payment-links`, {
        method: 'POST', headers: squareHeaders(secret),
        body: JSON.stringify({
          idempotency_key: reference.slice(0, 45),
          quick_pay: { name: description.slice(0, 255), price_money: { amount: minor(amount, currency), currency }, location_id: ctx.config.location_id },
          checkout_options: { redirect_url: back(input) },
          ...(input.customer_email ? { pre_populated_data: { buyer_email: input.customer_email } } : {})
        })
      });
      const link = r.json?.payment_link;
      if (!r.ok || !link?.url || !link?.order_id) throw providerError('Square', r);
      return { status: 'pending', provider_ref: link.order_id, pay_url: link.url, detail: null };
    }
    case 'tap': {
      const email = input.customer_email || ctx.config.email;
      const [first, ...rest] = String(input.customer_name || ctx.company || 'Customer').trim().split(/\s+/);
      const r = await providerFetch('https://api.tap.company/v2/charges/', {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}` }),
        body: JSON.stringify({
          amount, currency, threeDSecure: true, save_card: false, description: description.slice(0, 255),
          reference: { transaction: reference.slice(0, 50), order: reference.slice(0, 50) },
          customer: { first_name: first.slice(0, 50), last_name: rest.join(' ').slice(0, 50) || undefined, ...(email ? { email } : {}) },
          source: { id: 'src_all' }, redirect: { url: back(input) }
        })
      });
      const url = r.json?.transaction?.url;
      if (!r.ok || !r.json?.id || !url) throw providerError('Tap', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: url, detail: null };
    }
    case 'paytabs': {
      // PayTabs sends the customer back with a POST, so it needs a URL that accepts one
      const r = await providerFetch(`${paytabsBase(ctx)}/payment/request`, {
        method: 'POST', headers: json({ authorization: secret }),
        body: JSON.stringify({
          profile_id: Number(ctx.config.profile_id), tran_type: 'sale', tran_class: 'ecom',
          cart_id: reference.slice(0, 64), cart_currency: currency, cart_amount: amount, cart_description: description.slice(0, 128),
          return: input.return_url ? `${input.origin}/api/paylink/back?to=${encodeURIComponent(input.return_url)}` : back(input),
          hide_shipping: true
        })
      });
      if (!r.ok || !r.json?.tran_ref || !r.json?.redirect_url) throw providerError('PayTabs', r);
      return { status: 'pending', provider_ref: r.json.tran_ref, pay_url: r.json.redirect_url, detail: null };
    }
    case 'checkout': {
      const r = await providerFetch(`${checkoutBase(ctx.mode)}/payment-links`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}`, 'Cko-Idempotency-Key': reference }),
        body: JSON.stringify({
          amount: minor(amount, currency), currency, reference: reference.slice(0, 50), description: description.slice(0, 100),
          billing: { address: { country: ctx.config.country } }, return_url: back(input),
          ...(ctx.config.processing_channel_id ? { processing_channel_id: ctx.config.processing_channel_id } : {}),
          ...(input.customer_email ? { customer: { email: input.customer_email, name: input.customer_name || undefined } } : {})
        })
      });
      const url = r.json?._links?.redirect?.href;
      if (!r.ok || !r.json?.id || !url) throw providerError('Checkout.com', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: url, detail: null };
    }
    case 'custom': {
      const header = ctx.config?.auth_header || 'Authorization';
      const r = await providerFetch(await safePublicUrl(ctx.config?.create_url), {
        method: 'POST', headers: json({ [header]: secret, 'Idempotency-Key': reference }),
        body: JSON.stringify({ amount, amount_minor: minor(amount, currency), currency, reference, description, mode: ctx.mode,
          return_url: back(input), customer_name: input.customer_name || null, customer_email: input.customer_email || null })
      });
      if (!r.ok) throw providerError('Your payment API', r);
      const id = r.json?.id ?? r.json?.payment_id ?? r.json?.reference;
      if (!id) throw new RouteError('Your payment API answered without an id. It must return { "id": "...", "status": "..." }.', 502);
      return { status: mapStatus(r.json?.status), provider_ref: String(id), pay_url: typeof r.json?.pay_url === 'string' ? r.json.pay_url : null, detail: r.json?.message ? String(r.json.message) : null };
    }
    case 'dlocal': {
      const body = JSON.stringify({
        amount, currency, country: ctx.config.country, payment_method_flow: 'REDIRECT', order_id: reference, description: description.slice(0, 100),
        payer: { name: input.customer_name || ctx.company || 'Customer', email: input.customer_email || ctx.config.email || undefined },
        callback_url: back(input)
      });
      const r = await providerFetch(`${dlocalBase(ctx.mode)}/payments`, { method: 'POST', headers: dlocalHeaders(ctx, body), body });
      if (!r.ok || !r.json?.id || !r.json?.redirect_url) throw providerError('dLocal', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.redirect_url, detail: null };
    }
    case 'iyzico': {
      // iyzico sends the customer back with a POST, so the callback goes through our redirect helper
      const path = '/payment/iyzipos/checkoutform/initialize/auth/ecom';
      const [first, ...rest] = String(input.customer_name || ctx.company || 'Customer').trim().split(/\s+/);
      const city = ctx.config.city || 'Istanbul';
      const address = ctx.config.address || city;
      const price = amount.toFixed(2);
      const body = JSON.stringify({
        locale: 'en', conversationId: reference, price, paidPrice: price, currency, basketId: reference, paymentGroup: 'PRODUCT',
        callbackUrl: input.return_url ? `${input.origin}/api/paylink/back?to=${encodeURIComponent(input.return_url)}` : back(input),
        enabledInstallments: [1],
        buyer: { id: reference, name: first.slice(0, 50), surname: rest.join(' ').slice(0, 50) || first.slice(0, 50), email: input.customer_email || ctx.config.email || 'customer@example.com',
          identityNumber: '11111111111', registrationAddress: address, city, country: 'Turkey', ip: input.ip || '127.0.0.1' },
        billingAddress: { contactName: (input.customer_name || ctx.company || 'Customer').slice(0, 100), city, country: 'Turkey', address },
        basketItems: [{ id: reference, name: description.slice(0, 100), category1: 'Invoice', itemType: 'VIRTUAL', price }]
      });
      const r = await providerFetch(`${iyzicoBase(ctx.mode)}${path}`, { method: 'POST', headers: iyzicoHeaders(ctx, path, body), body });
      if (!r.ok || r.json?.status !== 'success' || !r.json?.token || !r.json?.paymentPageUrl) throw providerError('iyzico', { status: r.status, json: { message: r.json?.errorMessage, ...r.json } });
      return { status: 'pending', provider_ref: r.json.token, pay_url: r.json.paymentPageUrl, detail: null };
    }
    case 'paytr': {
      const { merchant_key, merchant_salt } = jsonSecret(secret, 'PayTR', ['merchant_key', 'merchant_salt']);
      const oid = reference.replace(/[^A-Za-z0-9]/g, '').slice(0, 64);
      const email = input.customer_email || ctx.config.email || 'customer@example.com';
      const ip = input.ip || '127.0.0.1';
      const paymentAmount = Math.round(amount * 100);
      const basket = Buffer.from(JSON.stringify([[description.slice(0, 100), amount.toFixed(2), 1]])).toString('base64');
      const testMode = live ? '0' : '1';
      const tok = paytrToken(merchant_key, merchant_salt, `${ctx.config.merchant_id}${ip}${oid}${email}${paymentAmount}${basket}10${currency === 'TRY' ? 'TL' : currency}${testMode}`);
      const r = await providerFetch('https://www.paytr.com/odeme/api/get-token', {
        method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
        body: form({
          merchant_id: ctx.config.merchant_id, user_ip: ip, merchant_oid: oid, email, payment_amount: paymentAmount, paytr_token: tok,
          user_basket: basket, debug_on: 0, no_installment: 1, max_installment: 0, user_name: (input.customer_name || 'Customer').slice(0, 60),
          user_address: ctx.config.address || 'Turkey', user_phone: ctx.config.phone || '0000000000',
          merchant_ok_url: back(input), merchant_fail_url: back(input), timeout_limit: 30,
          currency: currency === 'TRY' ? 'TL' : currency, test_mode: testMode, lang: 'en'
        })
      });
      if (!r.ok || r.json?.status !== 'success' || !r.json?.token) throw providerError('PayTR', { status: r.status, json: { message: r.json?.reason, ...r.json } });
      return { status: 'pending', provider_ref: oid, pay_url: `https://www.paytr.com/odeme/guvenli/${r.json.token}`, detail: null };
    }
    case 'sslcommerz': {
      // SSLCommerz posts the customer back, so the return goes through our redirect helper
      const backUrl = input.return_url ? `${input.origin}/api/paylink/back?to=${encodeURIComponent(input.return_url)}` : back(input);
      const tran = reference.replace(/[^A-Za-z0-9_-]/g, '').slice(0, 30);
      const r = await providerFetch(`${sslBase(ctx.mode)}/gwprocess/v4/api.php`, {
        method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
        body: form({
          store_id: ctx.config.store_id, store_passwd: secret, total_amount: amount.toFixed(2), currency, tran_id: tran,
          success_url: backUrl, fail_url: backUrl, cancel_url: backUrl,
          cus_name: (input.customer_name || 'Customer').slice(0, 50), cus_email: input.customer_email || ctx.config.email || 'customer@example.com',
          cus_add1: 'Dhaka', cus_city: 'Dhaka', cus_country: 'Bangladesh', cus_phone: ctx.config.phone || '01700000000',
          shipping_method: 'NO', product_name: description.slice(0, 100), product_category: 'Invoice', product_profile: 'non-physical-goods'
        })
      });
      if (!r.ok || String(r.json?.status).toUpperCase() !== 'SUCCESS' || !r.json?.GatewayPageURL) throw providerError('SSLCommerz', { status: r.status, json: { message: r.json?.failedreason, ...r.json } });
      return { status: 'pending', provider_ref: tran, pay_url: r.json.GatewayPageURL, detail: null };
    }
    case 'bkash': {
      const token = await bkashToken(ctx);
      const r = await providerFetch(`${bkashBase(ctx.mode)}/tokenized/checkout/create`, {
        method: 'POST', headers: bkashHeaders(ctx, token),
        body: JSON.stringify({
          mode: '0011', payerReference: reference.slice(0, 50), intent: 'sale', currency, amount: amount.toFixed(2),
          merchantInvoiceNumber: reference.slice(0, 50),
          // bKash adds ?paymentID=…&status=… to this URL; our redirect helper only keeps the pay page
          callbackURL: input.return_url ? `${input.origin}/api/paylink/back?to=${encodeURIComponent(input.return_url)}` : back(input)
        })
      });
      if (!r.ok || !r.json?.paymentID || !r.json?.bkashURL) throw providerError('bKash', { status: r.status, json: { message: r.json?.statusMessage, ...r.json } });
      return { status: 'pending', provider_ref: r.json.paymentID, pay_url: r.json.bkashURL, detail: null };
    }
    case 'paymob': {
      const { secret_key } = jsonSecret(secret, 'Paymob', ['secret_key', 'api_key']);
      const [first, ...rest] = String(input.customer_name || ctx.company || 'Customer').trim().split(/\s+/);
      const country = ({ egypt: 'EG', ksa: 'SA', uae: 'AE', oman: 'OM', pakistan: 'PK' } as Record<string, string>)[ctx.config.region || 'egypt'] || 'EG';
      const r = await providerFetch(`${paymobBase(ctx)}/v1/intention/`, {
        method: 'POST', headers: json({ Authorization: `Token ${secret_key}` }),
        body: JSON.stringify({
          amount: minor(amount, currency), currency, payment_methods: [Number(ctx.config.integration_id)],
          items: [{ name: description.slice(0, 50), amount: minor(amount, currency), description: description.slice(0, 100), quantity: 1 }],
          billing_data: { first_name: first.slice(0, 50), last_name: rest.join(' ').slice(0, 50) || 'NA', email: input.customer_email || ctx.config.email || 'customer@example.com',
            phone_number: ctx.config.phone || '+200000000000', apartment: 'NA', street: 'NA', building: 'NA', floor: 'NA', city: 'NA', state: 'NA', country },
          special_reference: reference, redirection_url: back(input)
        })
      });
      if (!r.ok || !r.json?.client_secret) throw providerError('Paymob', { status: r.status, json: { message: r.json?.detail, ...r.json } });
      return { status: 'pending', provider_ref: reference, pay_url: `${paymobBase(ctx)}/unifiedcheckout/?publicKey=${encodeURIComponent(ctx.config.public_key)}&clientSecret=${encodeURIComponent(r.json.client_secret)}`, detail: null };
    }
    case 'monnify': {
      const token = await monnifyToken(ctx);
      const r = await providerFetch(`${monnifyBase(ctx.mode)}/api/v1/merchant/transactions/init-transaction`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
        body: JSON.stringify({
          amount, currencyCode: currency, paymentReference: reference, paymentDescription: description.slice(0, 100), contractCode: ctx.config.contract_code,
          customerName: (input.customer_name || 'Customer').slice(0, 100), customerEmail: input.customer_email || ctx.config.email || 'customer@example.com',
          redirectUrl: back(input), paymentMethods: ['CARD', 'ACCOUNT_TRANSFER', 'USSD']
        })
      });
      const body = r.json?.responseBody;
      if (!r.ok || !r.json?.requestSuccessful || !body?.checkoutUrl) throw providerError('Monnify', { status: r.status, json: { message: r.json?.responseMessage, ...r.json } });
      return { status: 'pending', provider_ref: reference, pay_url: body.checkoutUrl, detail: null };
    }
    case 'pesapal': {
      const token = await pesapalToken(ctx);
      const ipn = await pesapalIpnId(ctx, token, input.origin);
      const [first, ...rest] = String(input.customer_name || 'Customer').trim().split(/\s+/);
      const r = await providerFetch(`${pesapalBase(ctx.mode)}/api/Transactions/SubmitOrderRequest`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${token}` }),
        body: JSON.stringify({
          id: reference.slice(0, 50), currency, amount, description: description.slice(0, 100), callback_url: back(input), notification_id: ipn,
          billing_address: { email_address: input.customer_email || ctx.config.email || 'customer@example.com', first_name: first.slice(0, 50), last_name: rest.join(' ').slice(0, 50) || undefined }
        })
      });
      if (!r.ok || !r.json?.order_tracking_id || !r.json?.redirect_url) throw providerError('Pesapal', { status: r.status, json: { message: r.json?.error?.message, ...r.json } });
      return { status: 'pending', provider_ref: r.json.order_tracking_id, pay_url: r.json.redirect_url, detail: null };
    }
    case 'midtrans': {
      const r = await providerFetch(`${midtransSnap(ctx.mode)}/snap/v1/transactions`, {
        method: 'POST', headers: json({ Authorization: basic(secret, '') }),
        body: JSON.stringify({
          transaction_details: { order_id: reference.slice(0, 50), gross_amount: Math.round(amount) },
          item_details: [{ id: reference.slice(0, 50), price: Math.round(amount), quantity: 1, name: description.slice(0, 50) }],
          customer_details: { first_name: (input.customer_name || 'Customer').slice(0, 50), ...(input.customer_email ? { email: input.customer_email } : {}) },
          callbacks: { finish: back(input) }
        })
      });
      if (!r.ok || !r.json?.redirect_url) throw providerError('Midtrans', { status: r.status, json: { message: r.json?.error_messages?.[0], ...r.json } });
      return { status: 'pending', provider_ref: reference.slice(0, 50), pay_url: r.json.redirect_url, detail: null };
    }
    case 'vnpay': {
      if (currency !== 'VND') throw new RouteError('VNPay takes payments in Vietnamese dong (VND). Invoice this customer in VND.');
      const txn = reference.replace(/[^A-Za-z0-9]/g, '').slice(0, 30);
      const created = hanoiStamp();
      const params: Record<string, string> = {
        vnp_Version: '2.1.0', vnp_Command: 'pay', vnp_TmnCode: ctx.config.tmn_code, vnp_Locale: 'vn', vnp_CurrCode: 'VND',
        vnp_TxnRef: txn, vnp_OrderInfo: description.normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[^\w .,-]/g, '').slice(0, 200) || txn, vnp_OrderType: 'other',
        vnp_Amount: String(Math.round(amount) * 100), vnp_ReturnUrl: viaBack(input), vnp_IpAddr: input.ip || '127.0.0.1',
        vnp_CreateDate: created, vnp_ExpireDate: hanoiStamp(new Date(Date.now() + 60 * 60000))
      };
      const query = Object.keys(params).sort().map((k) => `${encodeURIComponent(k)}=${encodeURIComponent(params[k]).replace(/%20/g, '+')}`).join('&');
      const url = `${vnpayPay(ctx.mode)}?${query}&vnp_SecureHash=${vnpaySign(secret, query)}`;
      // The status check needs the original date, so it travels in the reference
      return { status: 'pending', provider_ref: `${txn}.${created}`, pay_url: url, detail: null };
    }
    case 'momo': {
      if (currency !== 'VND') throw new RouteError('MoMo takes payments in Vietnamese dong (VND). Invoice this customer in VND.');
      const orderId = reference.replace(/[^A-Za-z0-9_-]/g, '').slice(0, 50);
      const requestId = `${orderId}-${Date.now().toString(36)}`.slice(0, 50);
      const redirectUrl = viaBack(input);
      const ipnUrl = `${input.origin}/api/paylink/momo-ipn`;
      const orderInfo = description.slice(0, 100);
      const requestType = 'captureWallet';
      const extraData = '';
      const amt = String(Math.round(amount));
      const raw = `accessKey=${ctx.config.access_key}&amount=${amt}&extraData=${extraData}&ipnUrl=${ipnUrl}&orderId=${orderId}&orderInfo=${orderInfo}&partnerCode=${ctx.config.partner_code}&redirectUrl=${redirectUrl}&requestId=${requestId}&requestType=${requestType}`;
      const r = await providerFetch(`${momoBase(ctx.mode)}/v2/gateway/api/create`, {
        method: 'POST', headers: json({}),
        body: JSON.stringify({ partnerCode: ctx.config.partner_code, requestId, amount: Number(amt), orderId, orderInfo, redirectUrl, ipnUrl, requestType, extraData, lang: 'en', signature: momoSign(secret, raw) })
      });
      if (!r.ok || Number(r.json?.resultCode) !== 0 || !r.json?.payUrl) throw providerError('MoMo', { status: r.status, json: { message: r.json?.message, ...r.json } });
      return { status: 'pending', provider_ref: orderId, pay_url: r.json.payUrl, detail: null };
    }
    case 'paymongo': {
      const r = await providerFetch(`${PAYMONGO}/checkout_sessions`, {
        method: 'POST', headers: json({ Authorization: basic(secret, '') }),
        body: JSON.stringify({ data: { attributes: {
          line_items: [{ amount: minor(amount, currency), currency, name: description.slice(0, 100), quantity: 1 }],
          payment_method_types: ['card', 'gcash', 'paymaya', 'grab_pay', 'qrph'],
          success_url: back(input), cancel_url: back(input), reference_number: reference.slice(0, 50), description: description.slice(0, 100),
          send_email_receipt: false, show_description: true, show_line_items: false,
          ...(input.customer_email ? { billing: { email: input.customer_email, name: input.customer_name || undefined } } : {})
        } } })
      });
      const url = r.json?.data?.attributes?.checkout_url;
      if (!r.ok || !r.json?.data?.id || !url) throw providerError('PayMongo', { status: r.status, json: { message: r.json?.errors?.[0]?.detail, ...r.json } });
      return { status: 'pending', provider_ref: r.json.data.id, pay_url: url, detail: null };
    }
    case 'twoc2p': {
      const invoiceNo = reference.replace(/[^A-Za-z0-9]/g, '').slice(0, 50);
      const r = await providerFetch(`${twoc2pBase(ctx.mode)}/paymentToken`, {
        method: 'POST', headers: json({}),
        body: JSON.stringify({ payload: jwtSign(secret, {
          merchantID: ctx.config.merchant_id, invoiceNo, description: description.slice(0, 100), amount: Number(amount.toFixed(2)), currencyCode: currency,
          frontendReturnUrl: viaBack(input)   // 2C2P posts the customer back
        }) })
      });
      if (!r.ok || !r.json?.payload) throw providerError('2C2P', { status: r.status, json: { message: r.json?.respDesc, ...r.json } });
      const out = jwtRead(secret, r.json.payload);
      if (out.respCode !== '0000' || !out.webPaymentUrl) throw providerError('2C2P', { status: 400, json: { message: out.respDesc } });
      return { status: 'pending', provider_ref: invoiceNo, pay_url: out.webPaymentUrl, detail: null };
    }
    case 'billplz': {
      if (currency !== 'MYR') throw new RouteError('Billplz takes payments in Malaysian ringgit (MYR). Invoice this customer in MYR.');
      const r = await providerFetch(`${billplzBase(ctx.mode)}/bills`, {
        method: 'POST', headers: { Authorization: basic(secret, ''), 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
        body: form({
          collection_id: ctx.config.collection_id, email: input.customer_email || ctx.config.email || 'customer@example.com',
          name: (input.customer_name || 'Customer').slice(0, 255), amount: minor(amount, currency), description: description.slice(0, 200),
          reference_1_label: 'Reference', reference_1: reference.slice(0, 120),
          callback_url: `${input.origin}/api/paylink/billplz-callback`, redirect_url: viaBack(input)
        })
      });
      if (!r.ok || !r.json?.id || !r.json?.url) throw providerError('Billplz', { status: r.status, json: { message: r.json?.error?.message?.[0] || r.json?.error?.message, ...r.json } });
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.url, detail: null };
    }
    case 'hitpay': {
      const r = await providerFetch(`${hitpayBase(ctx.mode)}/payment-requests`, {
        method: 'POST', headers: json({ 'X-BUSINESS-API-KEY': secret, 'X-Requested-With': 'XMLHttpRequest' }),
        body: JSON.stringify({
          amount: Number(amount.toFixed(2)), currency, purpose: description.slice(0, 100), reference_number: reference.slice(0, 50),
          redirect_url: viaBack(input), ...(input.customer_email ? { email: input.customer_email } : {}), ...(input.customer_name ? { name: input.customer_name.slice(0, 100) } : {})
        })
      });
      if (!r.ok || !r.json?.id || !r.json?.url) throw providerError('HitPay', r);
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.url, detail: null };
    }
    case 'tabby': {
      if (!['SAR', 'AED', 'KWD', 'BHD', 'QAR'].includes(currency)) throw new RouteError('Tabby takes SAR, AED, KWD, BHD or QAR. Invoice this customer in one of those.');
      const b = bnplBuyer(input, 'Tabby');
      const amt = amount.toFixed(currency === 'KWD' || currency === 'BHD' ? 3 : 2);
      const r = await providerFetch(`${TABBY}/checkout`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}` }),
        body: JSON.stringify({
          lang: 'en', merchant_code: ctx.config.merchant_code,
          merchant_urls: { success: back(input), cancel: back(input), failure: back(input) },
          payment: {
            amount: amt, currency, description: description.slice(0, 200),
            buyer: { name: `${b.first} ${b.last}`.trim(), email: b.email, phone: b.phone },
            order: { reference_id: reference.slice(0, 50), items: [{ title: description.slice(0, 100), quantity: 1, unit_price: amt, category: 'General', reference_id: reference.slice(0, 50) }] },
            buyer_history: { registered_since: new Date().toISOString(), loyalty_level: 0 },
            shipping_address: { city: 'N/A', address: 'N/A', zip: '00000' }
          }
        })
      });
      if (r.ok && r.json?.status === 'rejected') throw new RouteError('Tabby turned this customer down for pay later. Offer another way to pay.');
      const url = r.json?.configuration?.available_products?.installments?.[0]?.web_url;
      if (!r.ok || !r.json?.payment?.id || !url) throw providerError('Tabby', r);
      return { status: 'pending', provider_ref: r.json.payment.id, pay_url: url, detail: null };
    }
    case 'tamara': {
      const country = BNPL_COUNTRY[currency];
      if (!country) throw new RouteError('Tamara takes SAR, AED, KWD, BHD, QAR or OMR. Invoice this customer in one of those.');
      const b = bnplBuyer(input, 'Tamara');
      const money = { amount: Number(amount.toFixed(2)), currency };
      const zero = { amount: 0, currency };
      const r = await providerFetch(`${tamaraBase(ctx.mode)}/checkout`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${secret}` }),
        body: JSON.stringify({
          order_reference_id: reference.slice(0, 50), order_number: reference.slice(0, 50), total_amount: money, description: description.slice(0, 200),
          country_code: country, payment_type: 'PAY_BY_INSTALMENTS', locale: 'en_US',
          items: [{ reference_id: reference.slice(0, 50), type: 'Service', name: description.slice(0, 100), sku: reference.slice(0, 50), quantity: 1, total_amount: money }],
          consumer: { first_name: b.first, last_name: b.last, phone_number: b.phone, email: b.email },
          shipping_address: { first_name: b.first, last_name: b.last, line1: 'N/A', city: 'N/A', country_code: country },
          tax_amount: zero, shipping_amount: zero,
          merchant_url: { success: back(input), failure: back(input), cancel: back(input) }
        })
      });
      if (!r.ok || !r.json?.order_id || !r.json?.checkout_url) throw providerError('Tamara', r);
      return { status: 'pending', provider_ref: r.json.order_id, pay_url: r.json.checkout_url, detail: null };
    }
    case 'komoju': {
      const r = await providerFetch(`${KOMOJU}/sessions`, {
        method: 'POST', headers: json({ Authorization: basic(secret, ''), 'X-KOMOJU-IDEMPOTENCY': reference }),
        body: JSON.stringify({
          amount: minor(amount, currency), currency, return_url: back(input), external_order_num: reference.slice(0, 50),
          default_locale: currency === 'KRW' ? 'ko' : currency === 'JPY' ? 'ja' : 'en',
          ...(input.customer_email ? { email: input.customer_email } : {}),
          metadata: { description: description.slice(0, 100) }
        })
      });
      if (!r.ok || !r.json?.id || !r.json?.session_url) throw providerError('KOMOJU', { status: r.status, json: { message: r.json?.error?.message, ...r.json } });
      return { status: 'pending', provider_ref: r.json.id, pay_url: r.json.session_url, detail: null };
    }
    case 'antom': {
      const method = ANTOM_METHODS.includes(String(ctx.config.method)) ? String(ctx.config.method) : 'ALIPAY_CN';
      const money = { currency, value: String(minor(amount, currency)) };
      const requestId = reference.slice(0, 64);
      const r = await antomCall(ctx, 'payments/pay', {
        productCode: 'CASHIER_PAYMENT', paymentRequestId: requestId,
        order: { referenceOrderId: reference.slice(0, 64), orderDescription: description.slice(0, 256), orderAmount: money,
          ...(input.customer_email ? { buyer: { buyerEmail: input.customer_email } } : {}) },
        paymentAmount: money, paymentMethod: { paymentMethodType: method },
        paymentRedirectUrl: back(input),
        settlementStrategy: { settlementCurrency: /^[A-Z]{3}$/.test(String(ctx.config.settlement_currency || '')) ? String(ctx.config.settlement_currency) : currency },
        env: { terminalType: 'WEB' }
      });
      const res = r.json?.result || {};
      const url = r.json?.normalUrl || r.json?.applinkUrl || r.json?.appLinkUrl || r.json?.schemeUrl;
      if (res.resultStatus === 'F' || !url) throw antomError(r);
      return { status: 'pending', provider_ref: requestId, pay_url: String(url), detail: null };
    }
    default: {
      const extra = EXTRA_ADAPTERS[ctx.provider];
      if (extra) return extra.start(ctx, input);
      throw new RouteError('This payment provider isn’t built in');
    }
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
    case 'stripe': {
      if (ref.startsWith('pi_')) {
        // A wallet payment (Apple Pay / Google Pay) taken in the shop: see startWalletPayment
        const pi = await providerFetch(`https://api.stripe.com/v1/payment_intents/${encodeURIComponent(ref)}`, { headers: { Authorization: `Bearer ${secret}` } });
        if (!pi.ok) throw providerError('Stripe', pi);
        if (pi.json?.status === 'succeeded') return { status: 'approved', detail: null };
        if (pi.json?.status === 'canceled') return { status: 'cancelled', detail: 'The payment was cancelled' };
        return { status: 'pending', detail: null };
      }
      const r = await providerFetch(`https://api.stripe.com/v1/checkout/sessions/${encodeURIComponent(ref)}`, { headers: { Authorization: `Bearer ${secret}` } });
      if (!r.ok) throw providerError('Stripe', r);
      if (r.json?.payment_status === 'paid') return { status: 'approved', detail: null };
      if (r.json?.status === 'expired') return { status: 'cancelled', detail: 'The pay link expired' };
      return { status: 'pending', detail: null };
    }
    case 'razorpay': {
      const r = await providerFetch(`https://api.razorpay.com/v1/payment_links/${encodeURIComponent(ref)}`, { headers: { Authorization: basic(ctx.config?.key_id, secret) } });
      if (!r.ok) throw providerError('Razorpay', r);
      return { status: mapStatus(r.json?.status), detail: null };
    }
    case 'paypal': {
      const token = await paypalToken(ctx);
      const base = paypalBase(ctx.mode);
      const r = await providerFetch(`${base}/v2/checkout/orders/${encodeURIComponent(ref)}`, { headers: json({ Authorization: `Bearer ${token}` }) });
      if (!r.ok) throw providerError('PayPal', r);
      let s = String(r.json?.status || '');
      // The customer approved: take the money now
      if (s === 'APPROVED') {
        const c = await providerFetch(`${base}/v2/checkout/orders/${encodeURIComponent(ref)}/capture`, {
          method: 'POST', headers: json({ Authorization: `Bearer ${token}`, 'PayPal-Request-Id': `cap-${ref}` }), body: '{}'
        });
        if (!c.ok && c.json?.details?.[0]?.issue !== 'ORDER_ALREADY_CAPTURED') throw providerError('PayPal', c);
        s = String(c.json?.status || 'COMPLETED');
      }
      if (s === 'COMPLETED') return { status: 'approved', detail: null };
      if (s === 'VOIDED') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'mollie': {
      const r = await providerFetch(`https://api.mollie.com/v2/payments/${encodeURIComponent(ref)}`, { headers: { Authorization: `Bearer ${secret}` } });
      if (!r.ok) throw providerError('Mollie', r);
      return { status: mapStatus(r.json?.status), detail: null };
    }
    case 'square': {
      const r = await providerFetch(`${squareBase(ctx.mode)}/v2/orders/${encodeURIComponent(ref)}`, { headers: squareHeaders(secret) });
      if (!r.ok) throw providerError('Square', r);
      const o = r.json?.order || {};
      const due = Number(o.net_amount_due_money?.amount ?? o.total_money?.amount ?? 1);
      if (o.state === 'COMPLETED' || ((o.tenders || []).length > 0 && due === 0)) return { status: 'approved', detail: null };
      if (o.state === 'CANCELED') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'tap': {
      const r = await providerFetch(`https://api.tap.company/v2/charges/${encodeURIComponent(ref)}`, { headers: { Authorization: `Bearer ${secret}` } });
      if (!r.ok) throw providerError('Tap', r);
      const s = String(r.json?.status || '').toUpperCase();
      if (s === 'CAPTURED') return { status: 'approved', detail: null };
      if (['DECLINED', 'RESTRICTED', 'FAILED', 'TIMEDOUT'].includes(s)) return { status: 'declined', detail: r.json?.response?.message || null };
      if (['CANCELLED', 'VOID', 'ABANDONED'].includes(s)) return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'paytabs': {
      const r = await providerFetch(`${paytabsBase(ctx)}/payment/query`, {
        method: 'POST', headers: json({ authorization: secret }),
        body: JSON.stringify({ profile_id: Number(ctx.config.profile_id), tran_ref: ref })
      });
      if (!r.ok) throw providerError('PayTabs', r);
      const s = String(r.json?.payment_result?.response_status || '');
      if (s === 'A') return { status: 'approved', detail: null };
      if (s === 'D' || s === 'E') return { status: 'declined', detail: r.json?.payment_result?.response_message || null };
      if (s === 'V' || s === 'C') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'checkout': {
      const r = await providerFetch(`${checkoutBase(ctx.mode)}/payment-links/${encodeURIComponent(ref)}`, { headers: { Authorization: `Bearer ${secret}` } });
      if (!r.ok) throw providerError('Checkout.com', r);
      const s = String(r.json?.status || '');
      if (s === 'Payment Received') return { status: 'approved', detail: null };
      if (s === 'Expired') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'custom': {
      const header = ctx.config?.auth_header || 'Authorization';
      const r = await providerFetch(await safePublicUrl(String(ctx.config?.status_url || '').replace('{id}', encodeURIComponent(ref))), { headers: { [header]: secret, Accept: 'application/json' } });
      if (!r.ok) throw providerError('Your payment API', r);
      return { status: mapStatus(r.json?.status), detail: r.json?.message ? String(r.json.message) : null };
    }
    case 'dlocal': {
      const path = `/payments/${encodeURIComponent(ref)}`;
      const r = await providerFetch(`${dlocalBase(ctx.mode)}${path}`, { headers: dlocalHeaders(ctx, '') });
      if (!r.ok) throw providerError('dLocal', r);
      const s = String(r.json?.status || '').toUpperCase();
      if (s === 'PAID') return { status: 'approved', detail: null };
      if (s === 'REJECTED') return { status: 'declined', detail: r.json?.status_detail || null };
      if (s === 'CANCELLED' || s === 'EXPIRED') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'iyzico': {
      const path = '/payment/iyzipos/checkoutform/auth/ecom/detail';
      const body = JSON.stringify({ locale: 'en', token: ref });
      const r = await providerFetch(`${iyzicoBase(ctx.mode)}${path}`, { method: 'POST', headers: iyzicoHeaders(ctx, path, body), body });
      if (!r.ok) throw providerError('iyzico', r);
      if (r.json?.status === 'success' && String(r.json?.paymentStatus || '').toUpperCase() === 'SUCCESS') return { status: 'approved', detail: null };
      if (String(r.json?.paymentStatus || '').toUpperCase() === 'FAILURE') return { status: 'declined', detail: r.json?.errorMessage || null };
      return { status: 'pending', detail: null };
    }
    case 'paytr': {
      const { merchant_key, merchant_salt } = jsonSecret(secret, 'PayTR', ['merchant_key', 'merchant_salt']);
      const r = await providerFetch('https://www.paytr.com/odeme/durum-sorgu', {
        method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
        body: form({ merchant_id: ctx.config.merchant_id, merchant_oid: ref, paytr_token: paytrToken(merchant_key, merchant_salt, `${ctx.config.merchant_id}${ref}`) })
      });
      if (!r.ok) throw providerError('PayTR', r);
      // Only a completed payment comes back as success; anything else means not paid (yet)
      return { status: r.json?.status === 'success' && Number(r.json?.payment_amount ?? r.json?.payment_total ?? 0) > 0 ? 'approved' : 'pending', detail: null };
    }
    case 'sslcommerz': {
      const q = new URLSearchParams({ tran_id: ref, store_id: ctx.config.store_id, store_passwd: secret, format: 'json' });
      const r = await providerFetch(`${sslBase(ctx.mode)}/validator/api/merchantTransIDvalidationAPI.php?${q}`, { headers: { Accept: 'application/json' } });
      if (!r.ok) throw providerError('SSLCommerz', r);
      const rows: any[] = r.json?.element || [];
      if (rows.some((e) => ['VALID', 'VALIDATED'].includes(String(e.status).toUpperCase()))) return { status: 'approved', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'bkash': {
      const token = await bkashToken(ctx);
      const base = bkashBase(ctx.mode);
      const ask = () => providerFetch(`${base}/tokenized/checkout/payment/status`, { method: 'POST', headers: bkashHeaders(ctx, token), body: JSON.stringify({ paymentID: ref }) });
      let r = await ask();
      if (!r.ok) throw providerError('bKash', r);
      // The customer approved in the bKash app: take the money now
      if (String(r.json?.transactionStatus) === 'Initiated' || String(r.json?.transactionStatus) === 'Authorized') {
        await providerFetch(`${base}/tokenized/checkout/execute`, { method: 'POST', headers: bkashHeaders(ctx, token), body: JSON.stringify({ paymentID: ref }) });
        r = await ask();
      }
      const s = String(r.json?.transactionStatus || '');
      if (s === 'Completed') return { status: 'approved', detail: null };
      if (s === 'Failed' || s === 'Cancelled' || s === 'Expired') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'paymob': {
      const { api_key } = jsonSecret(secret, 'Paymob', ['secret_key', 'api_key']);
      const base = paymobBase(ctx);
      const auth = await providerFetch(`${base}/api/auth/tokens`, { method: 'POST', headers: json({}), body: JSON.stringify({ api_key }) });
      if (!auth.ok || !auth.json?.token) throw providerError('Paymob', auth);
      const r = await providerFetch(`${base}/api/ecommerce/orders/transaction_inquiry`, {
        method: 'POST', headers: json({ Authorization: `Bearer ${auth.json.token}` }), body: JSON.stringify({ merchant_order_id: ref })
      });
      if (r.status === 404) return { status: 'pending', detail: null };
      if (!r.ok) throw providerError('Paymob', r);
      if (r.json?.success === true && r.json?.pending === false && !r.json?.is_voided && !r.json?.is_refunded) return { status: 'approved', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'monnify': {
      const token = await monnifyToken(ctx);
      const r = await providerFetch(`${monnifyBase(ctx.mode)}/api/v2/merchant/transactions/query?paymentReference=${encodeURIComponent(ref)}`, { headers: json({ Authorization: `Bearer ${token}` }) });
      if (r.status === 404) return { status: 'pending', detail: null };
      if (!r.ok) throw providerError('Monnify', r);
      const s = String(r.json?.responseBody?.paymentStatus || '').toUpperCase();
      if (s === 'PAID' || s === 'OVERPAID') return { status: 'approved', detail: null };
      if (s === 'FAILED') return { status: 'declined', detail: null };
      if (s === 'CANCELLED' || s === 'EXPIRED' || s === 'REVERSED') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };   // PENDING, PARTIALLY_PAID
    }
    case 'pesapal': {
      const token = await pesapalToken(ctx);
      const r = await providerFetch(`${pesapalBase(ctx.mode)}/api/Transactions/GetTransactionStatus?orderTrackingId=${encodeURIComponent(ref)}`, { headers: json({ Authorization: `Bearer ${token}` }) });
      if (!r.ok) throw providerError('Pesapal', r);
      const code = Number(r.json?.status_code);
      if (code === 1) return { status: 'approved', detail: null };
      if (code === 2) return { status: 'declined', detail: r.json?.description || null };
      if (code === 3) return { status: 'cancelled', detail: 'Reversed' };
      return { status: 'pending', detail: null };
    }
    case 'midtrans': {
      const r = await providerFetch(`${midtransApi(ctx.mode)}/v2/${encodeURIComponent(ref)}/status`, { headers: json({ Authorization: basic(secret, '') }) });
      if (!r.ok) throw providerError('Midtrans', r);
      if (String(r.json?.status_code) === '404') return { status: 'pending', detail: null };
      const s = String(r.json?.transaction_status || '');
      if (s === 'settlement' || (s === 'capture' && r.json?.fraud_status !== 'challenge' && r.json?.fraud_status !== 'deny')) return { status: 'approved', detail: null };
      if (s === 'deny' || s === 'failure') return { status: 'declined', detail: null };
      if (s === 'cancel' || s === 'expire') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'vnpay': {
      const [txn, created] = ref.split('.');
      const requestId = `${Date.now()}${randomBytes(3).toString('hex')}`.slice(0, 32);
      const now = hanoiStamp();
      const ip = '127.0.0.1';
      const info = `Status ${txn}`;
      const data = [requestId, '2.1.0', 'querydr', ctx.config.tmn_code, txn, created, now, ip, info].join('|');
      const r = await providerFetch(vnpayApi(ctx.mode), {
        method: 'POST', headers: json({}),
        body: JSON.stringify({ vnp_RequestId: requestId, vnp_Version: '2.1.0', vnp_Command: 'querydr', vnp_TmnCode: ctx.config.tmn_code, vnp_TxnRef: txn,
          vnp_OrderInfo: info, vnp_TransactionDate: created, vnp_CreateDate: now, vnp_IpAddr: ip, vnp_SecureHash: vnpaySign(secret, data) })
      });
      if (!r.ok) throw providerError('VNPay', r);
      if (r.json?.vnp_ResponseCode === '00' && r.json?.vnp_TransactionStatus === '00') return { status: 'approved', detail: null };
      if (r.json?.vnp_ResponseCode === '00' && ['02', '04', '06', '07', '09'].includes(String(r.json?.vnp_TransactionStatus))) return { status: 'declined', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'momo': {
      const requestId = `${ref}-q${Date.now().toString(36)}`.slice(0, 50);
      const raw = `accessKey=${ctx.config.access_key}&orderId=${ref}&partnerCode=${ctx.config.partner_code}&requestId=${requestId}`;
      const r = await providerFetch(`${momoBase(ctx.mode)}/v2/gateway/api/query`, {
        method: 'POST', headers: json({}),
        body: JSON.stringify({ partnerCode: ctx.config.partner_code, requestId, orderId: ref, lang: 'en', signature: momoSign(secret, raw) })
      });
      if (!r.ok) throw providerError('MoMo', r);
      const code = Number(r.json?.resultCode);
      if (code === 0) return { status: 'approved', detail: null };
      if (code === 1000 || code === 7000 || code === 7002 || code === 9000) return { status: 'pending', detail: null };   // waiting for the customer or still processing
      if (code === 1006) return { status: 'cancelled', detail: 'The customer cancelled in MoMo' };
      return { status: 'pending', detail: r.json?.message || null };   // unknown order or a failed try: the customer can pay again
    }
    case 'paymongo': {
      const r = await providerFetch(`${PAYMONGO}/checkout_sessions/${encodeURIComponent(ref)}`, { headers: json({ Authorization: basic(secret, '') }) });
      if (!r.ok) throw providerError('PayMongo', r);
      const a = r.json?.data?.attributes || {};
      const payments: any[] = a.payments || [];
      if (payments.some((p) => p?.attributes?.status === 'paid') || a.payment_intent?.attributes?.status === 'succeeded') return { status: 'approved', detail: null };
      if (a.status === 'expired') return { status: 'cancelled', detail: 'The checkout expired' };
      return { status: 'pending', detail: null };
    }
    case 'twoc2p': {
      const r = await providerFetch(`${twoc2pBase(ctx.mode)}/paymentInquiry`, {
        method: 'POST', headers: json({}),
        body: JSON.stringify({ payload: jwtSign(secret, { merchantID: ctx.config.merchant_id, invoiceNo: ref, locale: 'en' }) })
      });
      if (!r.ok) throw providerError('2C2P', r);
      if (!r.json?.payload) return { status: 'pending', detail: null };   // not paid yet (2C2P answers with a plain error code)
      const out = jwtRead(secret, r.json.payload);
      if (out.respCode === '0000') return { status: 'approved', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'billplz': {
      const r = await providerFetch(`${billplzBase(ctx.mode)}/bills/${encodeURIComponent(ref)}`, { headers: { Authorization: basic(secret, ''), Accept: 'application/json' } });
      if (!r.ok) throw providerError('Billplz', r);
      if (r.json?.paid === true || r.json?.state === 'paid') return { status: 'approved', detail: null };
      if (r.json?.state === 'deleted') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'hitpay': {
      const r = await providerFetch(`${hitpayBase(ctx.mode)}/payment-requests/${encodeURIComponent(ref)}`, { headers: json({ 'X-BUSINESS-API-KEY': secret, 'X-Requested-With': 'XMLHttpRequest' }) });
      if (!r.ok) throw providerError('HitPay', r);
      const s = String(r.json?.status || '').toLowerCase();
      const paid = (r.json?.payments || []).some((p: any) => String(p?.status).toLowerCase() === 'succeeded');
      if (s === 'completed' || paid) return { status: 'approved', detail: null };
      if (s === 'expired' || s === 'canceled' || s === 'cancelled') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'tabby': {
      const r = await providerFetch(`${TABBY}/payments/${encodeURIComponent(ref)}`, { headers: json({ Authorization: `Bearer ${secret}` }) });
      if (!r.ok) throw providerError('Tabby', r);
      const s = String(r.json?.status || '').toUpperCase();
      if (s === 'AUTHORIZED') {   // the customer finished; take the money
        const cap = await providerFetch(`${TABBY}/payments/${encodeURIComponent(ref)}/captures`, {
          method: 'POST', headers: json({ Authorization: `Bearer ${secret}` }), body: JSON.stringify({ amount: r.json.amount, reference_id: `cap-${ref}`.slice(0, 50) })
        });
        if (!cap.ok) throw providerError('Tabby', cap);
        return { status: 'approved', detail: null };
      }
      if (s === 'CLOSED') return { status: 'approved', detail: null };
      if (s === 'REJECTED') return { status: 'declined', detail: 'Tabby turned the customer down' };
      if (s === 'EXPIRED') return { status: 'cancelled', detail: 'The Tabby checkout expired' };
      return { status: 'pending', detail: null };
    }
    case 'tamara': {
      const base = tamaraBase(ctx.mode);
      const auth = json({ Authorization: `Bearer ${secret}` });
      const r = await providerFetch(`${base}/orders/${encodeURIComponent(ref)}`, { headers: auth });
      if (!r.ok) throw providerError('Tamara', r);
      let s = String(r.json?.status || '').toLowerCase();
      if (s === 'approved') {   // the customer finished; authorise, then capture
        const a = await providerFetch(`${base}/orders/${encodeURIComponent(ref)}/authorise`, { method: 'POST', headers: auth, body: '{}' });
        if (!a.ok) throw providerError('Tamara', a);
        s = 'authorised';
      }
      if (s === 'authorised') {
        const c = await providerFetch(`${base}/payments/capture`, {
          method: 'POST', headers: auth,
          body: JSON.stringify({ order_id: ref, total_amount: r.json?.total_amount, shipping_info: { shipped_at: new Date().toISOString(), shipping_company: 'N/A' } })
        });
        if (!c.ok) throw providerError('Tamara', c);
        return { status: 'approved', detail: null };
      }
      if (s === 'fully_captured' || s === 'partially_captured') return { status: 'approved', detail: null };
      if (s === 'declined') return { status: 'declined', detail: 'Tamara turned the customer down' };
      if (s === 'expired' || s === 'canceled' || s === 'cancelled') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };
    }
    case 'komoju': {
      const r = await providerFetch(`${KOMOJU}/sessions/${encodeURIComponent(ref)}`, { headers: json({ Authorization: basic(secret, '') }) });
      if (!r.ok) throw providerError('KOMOJU', r);
      const pay = String(r.json?.payment?.status || '');
      if (pay === 'captured') return { status: 'approved', detail: null };
      if (pay === 'failed') return { status: 'declined', detail: null };
      if (r.json?.status === 'cancelled' || pay === 'cancelled' || pay === 'expired') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };   // includes konbini and bank transfer still waiting for the customer
    }
    case 'antom': {
      const r = await antomCall(ctx, 'payments/inquiryPayment', { paymentRequestId: ref });
      if (r.json?.result?.resultStatus === 'F') throw antomError(r);
      const st = String(r.json?.paymentStatus || '');
      if (st === 'SUCCESS') return { status: 'approved', detail: null };
      if (st === 'FAIL') return { status: 'declined', detail: r.json?.paymentResultMessage ? String(r.json.paymentResultMessage).slice(0, 200) : null };
      if (st === 'CANCELLED') return { status: 'cancelled', detail: null };
      return { status: 'pending', detail: null };   // PROCESSING, or PENDING while Alipay settles the result
    }
    default: {
      const extra = EXTRA_ADAPTERS[ctx.provider];
      if (extra) return extra.check(ctx, ref);
      throw new RouteError('This payment provider isn’t built in');
    }
  }
}

export const BUILT_IN = new Set(['stripe', 'razorpay', 'paystack', 'flutterwave', 'mpesa', 'mercadopago', 'xendit', 'moyasar', 'sumup', 'adyen',
  'paypal', 'mollie', 'square', 'tap', 'paytabs', 'checkout', 'dlocal', 'iyzico', 'paytr', 'sslcommerz', 'bkash', 'paymob', 'monnify', 'pesapal', 'midtrans', 'vnpay', 'momo', 'paymongo', 'twoc2p', 'billplz', 'hitpay', 'komoju', 'tabby', 'tamara', 'antom', 'custom']);

// Names customers see on the pay page
export const GATEWAY_NAME: Record<string, string> = {
  stripe: 'Stripe', razorpay: 'Razorpay', paystack: 'Paystack', flutterwave: 'Flutterwave', mpesa: 'M-Pesa', mercadopago: 'Mercado Pago',
  xendit: 'Xendit', moyasar: 'Moyasar', sumup: 'SumUp', adyen: 'Adyen', paypal: 'PayPal', mollie: 'Mollie', square: 'Square',
  tap: 'Tap', paytabs: 'PayTabs', checkout: 'Checkout.com', dlocal: 'dLocal', iyzico: 'iyzico', paytr: 'PayTR', sslcommerz: 'SSLCommerz', bkash: 'bKash', paymob: 'Paymob', monnify: 'Monnify', pesapal: 'Pesapal', midtrans: 'Midtrans', vnpay: 'VNPay', momo: 'MoMo', paymongo: 'PayMongo', twoc2p: '2C2P', billplz: 'Billplz', hitpay: 'HitPay', komoju: 'KOMOJU', tabby: 'Tabby', tamara: 'Tamara', antom: 'Alipay', custom: 'our payment partner'
};

// The extra gateways (lib/payExtra, one file per region) are built in too
for (const code of Object.keys(EXTRA_ADAPTERS)) BUILT_IN.add(code);
for (const spec of EXTRA_SPECS) if (!GATEWAY_NAME[spec.code]) GATEWAY_NAME[spec.code] = spec.name;

// Wallet checkout (Apple Pay, Google Pay, Link) on the shop's own page, Stripe only (migration 6978).
// Creates a PaymentIntent the browser confirms with the wallet's payment method. Nothing is recorded as
// paid here: checkPayment reads the PaymentIntent back from Stripe before the invoice is marked paid.
export async function startWalletPayment(ctx: Ctx, input: StartInput): Promise<{ provider_ref: string; client_secret: string }> {
  if (ctx.provider !== 'stripe') throw new RouteError('Wallet payments need a Stripe account', 400);
  if (!ctx.secret) throw new RouteError('This company’s payment gateway is missing its key.', 400);
  const body = new URLSearchParams({
    amount: String(minor(input.amount, input.currency)),
    currency: input.currency.toLowerCase(),
    'payment_method_types[]': 'card',
    description: input.description.slice(0, 120),
    'metadata[reference]': input.reference
  });
  if (input.customer_email) body.set('receipt_email', input.customer_email);
  const r = await providerFetch('https://api.stripe.com/v1/payment_intents', {
    method: 'POST', headers: { Authorization: `Bearer ${ctx.secret}`, 'Content-Type': 'application/x-www-form-urlencoded', 'Idempotency-Key': `w-${input.reference}` }, body
  });
  if (!r.ok || !r.json?.id || !r.json?.client_secret) throw providerError('Stripe', r);
  return { provider_ref: r.json.id, client_secret: r.json.client_secret };
}
