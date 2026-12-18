import { RouteError } from '@/lib/serverDb';
import { minor } from '@/lib/payAdapters';
import type { CardSaver, ChargeInput, FeeCharge, Gateway, SavedCard, SetupRow, StartInput, Started } from '@/lib/cardSavers/common';
import { adyenSaver } from '@/lib/cardSavers/adyen';
import { tapSaver } from '@/lib/cardSavers/tap';
import { mollieSaver } from '@/lib/cardSavers/mollie';

export type { CardSaver, FeeCharge, Gateway } from '@/lib/cardSavers/common';

// Saved cards for no-show and late-cancel fees (migrations 981 and 1040), through the company's OWN gateway.
// ErpJoy never sees a card number: the gateway's hosted page collects it, ErpJoy keeps the gateway's customer
// and card ids plus brand and last 4, and fees are charged off-session with them. Server-side only.
// Stripe was first (Checkout in setup mode); Adyen, Tap and Mollie have adapters in lib/cardSavers.
// Checkout.com, Moyasar, Square and PayPal have no hosted page that saves a card without charging it, and
// Razorpay needs a 36-hour notice before each charge, so they stay without saved cards.

const STRIPE = 'https://api.stripe.com/v1';

// Bank debits a company can offer through its own Stripe account (billing.settings.bank_debit, migration 6972)
export const BANK_METHODS = new Set(['sepa_debit', 'us_bank_account', 'bacs_debit', 'au_becs_debit']);
const BANK_NAMES: Record<string, string> = {
  sepa_debit: 'SEPA Direct Debit', us_bank_account: 'US bank account', bacs_debit: 'Bacs Direct Debit', au_becs_debit: 'BECS Direct Debit'
};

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

// Read-only Stripe call with the company's own key (gateway events are fetched back from Stripe, never trusted from the request)
export const stripeGet = (secret: string, path: string) => stripe(secret, 'GET', path);

const fail = (r: { status: number; json: any }) => {
  if (r.status === 401 || r.status === 403) return new RouteError('Stripe refused the company’s key. Check it in Shop settings.', 502);
  return new RouteError(`Stripe said: ${String(r.json?.error?.message || `error ${r.status}`).slice(0, 200)}`, 502);
};

const email = (value: unknown) => (typeof value === 'string' && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value) ? value : undefined);

// A Stripe Checkout page in setup mode that shows the consent wording above the button
export async function startCardSetup(secret: string, input: {
  customer_ref: string | null; name: string; email: string | null; consent: string; success_url: string; cancel_url: string; booking: string;
  purpose?: string; methods?: string[]; currency?: string;
}) {
  let customer = input.customer_ref;
  if (!customer) {
    const created = await stripe(secret, 'POST', '/customers', {
      name: input.name?.slice(0, 200), email: email(input.email), 'metadata[getly_booking]': input.booking
    });
    if (!created.ok || !created.json?.id) throw fail(created);
    customer = String(created.json.id);
  }
  // a card, plus any bank debits the company switched on (each works in one currency, checked in the database)
  const banks = (input.methods || []).filter((m) => BANK_METHODS.has(m));
  const types: Record<string, string> = { 'payment_method_types[0]': 'card' };
  banks.forEach((m, i) => { types[`payment_method_types[${i + 1}]`] = m; });
  const session = await stripe(secret, 'POST', '/checkout/sessions', {
    mode: 'setup',
    customer,
    ...types,
    currency: banks.length && input.currency ? input.currency.toLowerCase() : undefined,
    success_url: input.success_url,
    cancel_url: input.cancel_url,
    'custom_text[submit][message]': input.consent.slice(0, 1200),
    'setup_intent_data[metadata][getly_booking]': input.booking,
    'setup_intent_data[description]': (input.purpose || 'Card saved for no-show and late cancellation fees').slice(0, 200)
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
  if (pm.type && pm.type !== 'card' && BANK_METHODS.has(pm.type)) {
    // a bank account: no expiry; the brand names the kind of debit
    const bank = pm[pm.type] || {};
    return { method: String(pm.id), brand: BANK_NAMES[pm.type], last4: bank.last4 || null, exp_month: null, exp_year: null };
  }
  return { method: String(pm.id), brand: pm.card?.brand || null, last4: pm.card?.last4 || null, exp_month: pm.card?.exp_month || null, exp_year: pm.card?.exp_year || null };
}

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
  // bank debits: Stripe accepted it, the bank confirms in a few days (payment_intent.succeeded / payment_failed webhook)
  if (r.ok && pi?.status === 'processing' && pi?.id) return { status: 'pending', ref: String(pi.id), detail: 'Bank debit sent. The bank takes a few days to confirm it.' };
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

// Stripe as an adapter: the same three calls as before, unchanged
export const stripeSaver: CardSaver = {
  name: 'Stripe',
  async start(gw: Gateway, input: StartInput): Promise<Started> {
    const s = await startCardSetup(gw.secret, {
      customer_ref: input.customer_ref, name: input.name, email: input.email, consent: input.consent,
      // Stripe fills in its own session id
      success_url: input.return_url.replace(input.setup_id, '{CHECKOUT_SESSION_ID}'),
      cancel_url: input.cancel_url, booking: input.booking, purpose: input.purpose, methods: input.methods, currency: input.currency
    });
    return { session: s.session, provider_ref: null, url: s.url, customer: s.customer };
  },
  async finish(gw: Gateway, setup: SetupRow): Promise<SavedCard | null> {
    const card = await finishCardSetup(gw.secret, setup.session, setup.customer_ref);
    return card ? { ...card, agreement: null } : null;
  },
  charge(gw: Gateway, input: ChargeInput) {
    return chargeSavedCard(gw.secret, input);
  }
};

const SAVERS: Record<string, CardSaver> = { stripe: stripeSaver, adyen: adyenSaver, tap: tapSaver, mollie: mollieSaver };

// The adapter for a gateway, or null when that gateway can't save cards for later fees.
// Keep this list the same as scheduler.card_saver_ok (migration 1040).
export const cardSaverFor = (provider: string | null | undefined): CardSaver | null => (provider && Object.prototype.hasOwnProperty.call(SAVERS, provider) ? SAVERS[provider] : null);
export const CARD_SAVER_PROVIDERS = Object.keys(SAVERS);
