import { RouteError } from '@/lib/serverDb';
import {
  NEEDS_AUTH, declined, gatewayError, last4, month, refused, send, validEmail,
  type CardSaver, type ChargeInput, type FeeCharge, type Gateway, type Reply, type SavedCard, type SetupRow, type StartInput, type Started
} from './common';

// Mollie: a zero-amount "first" credit card payment on Mollie's hosted checkout creates a mandate (mdt_...)
// for the customer (cst_...); fees are later charged as "recurring" payments on that mandate.
// Docs: docs.mollie.com/docs/recurring-payments, /reference/create-payment, /reference/get-mandate.

const API = 'https://api.mollie.com/v2';
const NAME = 'Mollie';
const ZERO_DECIMAL = new Set(['JPY', 'ISK', 'HUF']);
export const mollieValue = (amount: number, currency: string) => (ZERO_DECIMAL.has(currency.toUpperCase()) ? Math.round(amount).toFixed(0) : amount.toFixed(2));

export const MOLLIE_IDS = { customer: /^cst_[A-Za-z0-9]{4,64}$/, method: /^mdt_[A-Za-z0-9]{4,64}$/, payment: /^tr_[A-Za-z0-9]{4,64}$/ };

const headers = (gw: Gateway, idempotency?: string) => {
  if (!/^(test|live)_[A-Za-z0-9]{20,}$/.test(gw.secret || '')) throw new RouteError('This company’s Mollie key isn’t an API key (test_… or live_…)', 502);
  return { Authorization: `Bearer ${gw.secret}`, 'Content-Type': 'application/json', Accept: 'application/json', ...(idempotency ? { 'Idempotency-Key': idempotency } : {}) };
};
const message = (r: Reply) => r.json?.detail || r.json?.title;

export const mollieSaver: CardSaver = {
  name: NAME,

  async start(gw: Gateway, input: StartInput): Promise<Started> {
    let customer = input.customer_ref && MOLLIE_IDS.customer.test(input.customer_ref) ? input.customer_ref : null;
    if (!customer) {
      const c = await send(NAME, `${API}/customers`, {
        method: 'POST', headers: headers(gw, `getly-cust-${input.setup_id}`),
        body: JSON.stringify({ name: input.name?.slice(0, 200) || undefined, email: validEmail(input.email), metadata: { getly_contact: input.contact_id } })
      });
      if (!c.ok || !MOLLIE_IDS.customer.test(String(c.json?.id || ''))) throw gatewayError(NAME, c, message(c));
      customer = String(c.json.id);
    }
    const currency = input.currency.toUpperCase();
    const p = await send(NAME, `${API}/payments`, {
      method: 'POST', headers: headers(gw, `getly-setup-${input.setup_id}`),
      body: JSON.stringify({
        amount: { currency, value: mollieValue(0, currency) },
        description: 'Card saved for no-show and late cancellation fees',
        sequenceType: 'first', customerId: customer, method: 'creditcard',
        redirectUrl: input.return_url, cancelUrl: input.cancel_url,
        metadata: { getly_booking: input.booking, getly_setup: input.setup_id }
      })
    });
    const url = p.json?._links?.checkout?.href;
    if (!p.ok || !MOLLIE_IDS.payment.test(String(p.json?.id || '')) || !url) throw gatewayError(NAME, p, message(p));
    return { session: input.setup_id, provider_ref: String(p.json.id), url: String(url), customer };
  },

  async finish(gw: Gateway, setup: SetupRow): Promise<SavedCard | null> {
    if (!setup.provider_ref || !MOLLIE_IDS.payment.test(setup.provider_ref)) throw new RouteError('That card setup wasn’t found', 404);
    const p = await send(NAME, `${API}/payments/${encodeURIComponent(setup.provider_ref)}`, { headers: headers(gw) });
    if (!p.ok) throw gatewayError(NAME, p, message(p));
    if (p.json?.customerId !== setup.customer_ref) throw new RouteError('That card setup doesn’t match this booking', 400);
    if (!['paid', 'authorized'].includes(String(p.json?.status)) || !MOLLIE_IDS.method.test(String(p.json?.mandateId || ''))) return null;
    const m = await send(NAME, `${API}/customers/${encodeURIComponent(setup.customer_ref)}/mandates/${encodeURIComponent(p.json.mandateId)}`, { headers: headers(gw) });
    if (!m.ok) throw gatewayError(NAME, m, message(m));
    if (!['valid', 'pending'].includes(String(m.json?.status)) || m.json?.method !== 'creditcard') return null;
    const d = m.json?.details || {};
    const [y, mo] = String(d.cardExpiryDate || '').split('-');
    return {
      method: String(m.json.id), agreement: null,
      brand: d.cardLabel ? String(d.cardLabel).toLowerCase().slice(0, 30) : null,
      last4: last4(d.cardNumber), exp_month: month(mo), exp_year: Number(y) > 2000 ? Number(y) : null
    };
  },

  async charge(gw: Gateway, input: ChargeInput): Promise<FeeCharge> {
    const currency = input.currency.toUpperCase();
    const r = await send(NAME, `${API}/payments`, {
      method: 'POST', headers: headers(gw, `getly-fee-${input.fee_id}-${input.method_ref}`),   // Mollie keeps keys for an hour
      body: JSON.stringify({
        amount: { currency, value: mollieValue(input.amount, currency) },
        description: input.description.slice(0, 255),
        sequenceType: 'recurring', customerId: input.customer_ref, mandateId: input.method_ref,
        metadata: { getly_fee: input.fee_id }
      })
    });
    if (r.status === 401 || r.status === 403) return { status: 'failed', ref: null, detail: refused(NAME).message };
    if (!r.ok) {
      // 422: the mandate is no longer valid, or the amount is refused
      if (r.status === 422) return { ref: null, ...declined(String(message(r) || '')) };
      return { status: 'failed', ref: null, detail: `Mollie said: ${String(message(r) || `error ${r.status}`).slice(0, 200)}` };
    }
    let payment = r.json;
    // Recurring card payments can sit in "pending" for a moment; look again a few times before giving up
    for (let i = 0; i < 3 && ['open', 'pending', 'authorized'].includes(String(payment?.status)) && MOLLIE_IDS.payment.test(String(payment?.id || '')); i++) {
      await new Promise((done) => setTimeout(done, mollieWait.ms));
      const again = await send(NAME, `${API}/payments/${encodeURIComponent(payment.id)}`, { headers: headers(gw) });
      if (again.ok) payment = again.json;
    }
    return mollieOutcome(payment);
  }
};

// Exposed so tests can skip the wait
export const mollieWait = { ms: 2000 };

export function mollieOutcome(payment: any): FeeCharge {
  const id = MOLLIE_IDS.payment.test(String(payment?.id || '')) ? String(payment.id) : null;
  const status = String(payment?.status || '');
  if (status === 'paid' && id) return { status: 'charged', ref: id, detail: null };
  const reason = String(payment?.details?.failureReason || '');
  if (reason === 'authentication_required') return { status: 'needs_customer', ref: id, detail: NEEDS_AUTH };
  if (['failed', 'canceled', 'expired'].includes(status)) {
    return { ref: id, ...declined(String(payment?.details?.failureMessage || reason.replace(/_/g, ' ') || '')) };
  }
  return { status: 'failed', ref: id, detail: `Mollie is still processing this payment${id ? ` (${id})` : ''}. Check it in Mollie before trying again.` };
}
