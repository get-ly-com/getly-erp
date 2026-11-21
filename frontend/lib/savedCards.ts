import { RouteError } from '@/lib/serverDb';
import { minor } from '@/lib/payAdapters';

// Saved cards for no-show and late-cancel fees (migration 981), through the company's OWN Stripe account.
// Get-ly never sees a card number: Stripe Checkout (setup mode) collects it, Get-ly keeps the customer and
// payment method ids, and fees are charged off-session with them. Server-side only.

const STRIPE = 'https://api.stripe.com/v1';

// Stripe takes form-encoded bodies with bracketed keys
const form = (data: Record<string, unknown>) => {
  const out = new URLSearchParams();
  for (const [key, value] of Object.entries(data)) {
    if (value === undefined || value === null || value === '') continue;
    out.append(key, String(value));
  }
  return out.toString();
};

async function stripe(secret: string, method: 'GET' | 'POST', path: string, body?: Record<string, unknown>, idempotency?: string) {
  if (!secret || !/^(sk|rk)_(test|live)_/.test(secret)) throw new RouteError('This company’s Stripe key isn’t a secret key', 502);
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 20000);
  try {
    const response = await fetch(`${STRIPE}${path}`, {
      method,
      headers: {
        Authorization: `Bearer ${secret}`,
        'Content-Type': 'application/x-www-form-urlencoded',
        ...(idempotency ? { 'Idempotency-Key': idempotency } : {})
      },
      body: body ? form(body) : undefined,
      signal: controller.signal,
      redirect: 'error'
    });
    const json: any = await response.json().catch(() => null);
    return { ok: response.ok, status: response.status, json };
  } catch (err: any) {
    throw new RouteError(err?.name === 'AbortError' ? 'Stripe took too long to answer' : 'Stripe couldn’t be reached', 502);
  } finally {
    clearTimeout(timer);
  }
}

const fail = (r: { status: number; json: any }) => {
  if (r.status === 401 || r.status === 403) return new RouteError('Stripe refused the company’s key. Check it in Shop settings.', 502);
  return new RouteError(`Stripe said: ${String(r.json?.error?.message || `error ${r.status}`).slice(0, 200)}`, 502);
};

const email = (value: unknown) => (typeof value === 'string' && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value) ? value : undefined);

// A Stripe Checkout page in setup mode that shows the consent wording above the button
export async function startCardSetup(secret: string, input: {
  customer_ref: string | null; name: string; email: string | null; consent: string; success_url: string; cancel_url: string; booking: string;
}) {
  let customer = input.customer_ref;
  if (!customer) {
    const created = await stripe(secret, 'POST', '/customers', {
      name: input.name?.slice(0, 200), email: email(input.email), 'metadata[getly_booking]': input.booking
    });
    if (!created.ok || !created.json?.id) throw fail(created);
    customer = String(created.json.id);
  }
  const session = await stripe(secret, 'POST', '/checkout/sessions', {
    mode: 'setup',
    customer,
    'payment_method_types[0]': 'card',
    success_url: input.success_url,
    cancel_url: input.cancel_url,
    'custom_text[submit][message]': input.consent.slice(0, 1200),
    'setup_intent_data[metadata][getly_booking]': input.booking,
    'setup_intent_data[description]': 'Card saved for no-show and late cancellation fees'
  });
  if (!session.ok || !session.json?.id || !session.json?.url) throw fail(session);
  return { session: String(session.json.id), url: String(session.json.url), customer };
}

// The card the customer saved, after Stripe sends them back
export async function finishCardSetup(secret: string, sessionId: string, expectedCustomer: string) {
  if (!/^cs_[A-Za-z0-9_]{8,200}$/.test(sessionId)) throw new RouteError('That card setup wasn’t found', 404);
  const r = await stripe(secret, 'GET', `/checkout/sessions/${encodeURIComponent(sessionId)}?expand[]=setup_intent.payment_method`);
  if (!r.ok) throw fail(r);
  const s = r.json;
  if (s?.customer !== expectedCustomer) throw new RouteError('That card setup doesn’t match this booking', 400);
  if (s?.status !== 'complete' || s?.setup_intent?.status !== 'succeeded') return null;
  const pm = s.setup_intent.payment_method;
  if (!pm?.id) return null;
  return { method: String(pm.id), brand: pm.card?.brand || null, last4: pm.card?.last4 || null, exp_month: pm.card?.exp_month || null, exp_year: pm.card?.exp_year || null };
}

export type FeeCharge = { status: 'charged' | 'needs_customer' | 'failed'; ref: string | null; detail: string | null };

// Charge a fee to the saved card without the customer present. If the bank wants the customer to
// authenticate (3-D Secure) or declines, the fee falls back to a pay link.
export async function chargeSavedCard(secret: string, input: {
  amount: number; currency: string; customer_ref: string; method_ref: string; description: string; fee_id: string; attempt: number;
}): Promise<FeeCharge> {
  const currency = input.currency.toUpperCase();
  const r = await stripe(secret, 'POST', '/payment_intents', {
    amount: minor(input.amount, currency),
    currency: currency.toLowerCase(),
    customer: input.customer_ref,
    payment_method: input.method_ref,
    off_session: 'true',
    confirm: 'true',
    description: input.description.slice(0, 200),
    'metadata[getly_fee]': input.fee_id
  }, `getly-fee-${input.fee_id}-${input.method_ref}`);   // same fee + same card can never be charged twice, even if a run is retried
  const pi = r.ok ? r.json : r.json?.error?.payment_intent;
  if (r.ok && pi?.status === 'succeeded') return { status: 'charged', ref: String(pi.id), detail: null };
  const code = r.json?.error?.code || r.json?.error?.decline_code || pi?.last_payment_error?.code || '';
  const message = String(r.json?.error?.message || pi?.last_payment_error?.message || '').slice(0, 200);
  if (pi?.status === 'requires_action' || code === 'authentication_required') {
    return { status: 'needs_customer', ref: pi?.id || null, detail: 'The card’s bank wants the customer to confirm this payment. Send them the pay link.' };
  }
  if (r.status === 402 || ['card_declined', 'expired_card', 'insufficient_funds', 'incorrect_cvc', 'processing_error'].includes(code)) {
    return { status: 'needs_customer', ref: pi?.id || null, detail: `The card was declined${message ? `: ${message}` : ''}. Send the customer the pay link.` };
  }
  if (r.status === 401 || r.status === 403) return { status: 'failed', ref: null, detail: 'Stripe refused the company’s key. Check it in Shop settings.' };
  return { status: 'failed', ref: pi?.id || null, detail: message || `Stripe error ${r.status}` };
}
