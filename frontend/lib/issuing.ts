// Server only: company card issuing through the company's own Stripe Issuing account.
// Stripe is the licensed issuer; Get-ly sends it requests with the company's key (read from Vault by
// spend.issuing_server_context) and answers its real-time authorization webhooks.
//
// Built from Stripe's public Issuing API reference. Not yet run against a real Stripe account, so the
// field names below are marked where we could not confirm them against a live response.
import { createHmac, timingSafeEqual } from 'node:crypto';

export const STRIPE_API = 'https://api.stripe.com/v1';
// Stripe signs webhooks with "t=<unix>,v1=<hex hmac>"; we refuse anything older than this
export const SIGNATURE_TOLERANCE_SECONDS = 300;

const ZERO_DECIMAL = new Set(['BIF', 'CLP', 'DJF', 'GNF', 'JPY', 'KMF', 'KRW', 'MGA', 'PYG', 'RWF', 'UGX', 'VND', 'VUV', 'XAF', 'XOF', 'XPF']);
export const toMinor = (amount: number, currency: string) => Math.round(amount * (ZERO_DECIMAL.has(currency.toUpperCase()) ? 1 : 100));
export const fromMinor = (minor: number, currency: string) => minor / (ZERO_DECIMAL.has(currency.toUpperCase()) ? 1 : 100);

// Stripe-Signature check: HMAC-SHA256 of "<t>.<raw body>" with the endpoint's whsec_ secret.
// Any of several v1 signatures may match (Stripe sends more than one while a secret is being rolled).
export function verifyStripeSignature(raw: Buffer | string, header: string | undefined, secret: string, nowSeconds = Math.floor(Date.now() / 1000)) {
  if (!secret || !header) return false;
  const parts = header.split(',').map((p) => p.trim().split('='));
  const t = parts.find(([k]) => k === 't')?.[1];
  const sigs = parts.filter(([k]) => k === 'v1').map(([, v]) => v || '');
  if (!t || !/^\d{1,12}$/.test(t) || sigs.length === 0) return false;
  if (Math.abs(nowSeconds - Number(t)) > SIGNATURE_TOLERANCE_SECONDS) return false;
  const body = typeof raw === 'string' ? raw : raw.toString('utf8');
  const expected = Buffer.from(createHmac('sha256', secret).update(`${t}.${body}`).digest('hex'));
  return sigs.some((s) => {
    const got = Buffer.from(s);
    return got.length === expected.length && timingSafeEqual(got, expected);
  });
}

// Stripe takes form-encoded bodies with bracketed keys: spending_controls[spending_limits][0][amount]=...
export function formEncode(value: unknown, prefix = '', out: string[] = []): string {
  if (value === undefined || value === null) return out.join('&');
  if (Array.isArray(value)) value.forEach((v, i) => formEncode(v, `${prefix}[${i}]`, out));
  else if (typeof value === 'object') {
    for (const [k, v] of Object.entries(value as Record<string, unknown>)) formEncode(v, prefix ? `${prefix}[${k}]` : k, out);
  } else out.push(`${encodeURIComponent(prefix)}=${encodeURIComponent(String(value))}`);
  return out.join('&');
}

export class StripeError extends Error {
  status: number;
  constructor(message: string, status = 502) { super(message); this.status = status; }
}

export async function stripe<T = any>(secret: string, method: 'GET' | 'POST', path: string, body?: Record<string, unknown>, idempotencyKey?: string, extraHeaders?: Record<string, string>): Promise<T> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  try {
    const response = await fetch(`${STRIPE_API}${path}`, {
      method,
      headers: {
        Authorization: `Bearer ${secret}`,
        'Content-Type': 'application/x-www-form-urlencoded',
        ...(idempotencyKey ? { 'Idempotency-Key': idempotencyKey } : {}),
        ...(extraHeaders || {})
      },
      body: body ? formEncode(body) : undefined,
      signal: controller.signal,
      redirect: 'error'
    });
    const json: any = await response.json().catch(() => null);
    if (!response.ok) {
      if (response.status === 401) throw new StripeError('Stripe refused the key. Check it in Spend, Card issuing.');
      const msg = json?.error?.message;
      throw new StripeError(`Stripe said: ${typeof msg === 'string' ? msg.slice(0, 240) : `error ${response.status}`}`);
    }
    return json as T;
  } catch (err: any) {
    if (err instanceof StripeError) throw err;
    throw new StripeError(err?.name === 'AbortError' ? 'Stripe took too long to answer' : 'Stripe couldn’t be reached');
  } finally {
    clearTimeout(timer);
  }
}

export type CardRequest = {
  cardholder: string; currency: string; perTxn?: number | null; monthly?: number | null; categories?: string[] | null;
};

// POST /v1/issuing/cards body for a virtual card with spending controls
export function cardBody(r: CardRequest) {
  const limits: { amount: number; interval: string }[] = [];
  if (r.perTxn) limits.push({ amount: toMinor(r.perTxn, r.currency), interval: 'per_authorization' });
  if (r.monthly) limits.push({ amount: toMinor(r.monthly, r.currency), interval: 'monthly' });
  return {
    cardholder: r.cardholder,
    currency: r.currency.toLowerCase(),
    type: 'virtual',
    status: 'active',
    spending_controls: {
      ...(limits.length ? { spending_limits: limits } : {}),
      ...(r.categories && r.categories.length ? { allowed_categories: r.categories } : {})
    }
  };
}

// What we need from an issuing_authorization.request event (data.object is an Issuing Authorization).
// pending_request.amount is what is being asked for right now; amount is 0 until approved.
export function authorizationFacts(obj: any) {
  const currency = String(obj?.pending_request?.currency || obj?.currency || 'usd').toUpperCase();
  const minor = Number(obj?.pending_request?.amount ?? obj?.amount ?? 0);
  return {
    authorization_id: String(obj?.id || ''),
    card: String(typeof obj?.card === 'string' ? obj.card : obj?.card?.id || ''),
    amount: fromMinor(minor, currency),
    currency,
    merchant: String(obj?.merchant_data?.name || ''),
    merchant_category: String(obj?.merchant_data?.category || '')
  };
}

// An Issuing Transaction (issuing_transaction.created). Stripe reports captures as negative amounts
// (money leaving the balance) and refunds as positive, so we flip the sign: charges positive, refunds negative.
export function transactionFacts(obj: any) {
  const currency = String(obj?.currency || 'usd').toUpperCase();
  const created = Number(obj?.created || 0);
  return {
    transaction_id: String(obj?.id || ''),
    card: String(typeof obj?.card === 'string' ? obj.card : obj?.card?.id || ''),
    amount: -fromMinor(Number(obj?.amount || 0), currency),
    currency,
    merchant: String(obj?.merchant_data?.name || ''),
    date: created ? new Date(created * 1000).toISOString().slice(0, 10) : undefined
  };
}
