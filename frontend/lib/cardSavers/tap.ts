import { RouteError } from '@/lib/serverDb';
import {
  NEEDS_AUTH, declined, gatewayError, last4, month, refused, send, twoDigitYear, validEmail,
  type CardSaver, type ChargeInput, type FeeCharge, type Gateway, type Reply, type SavedCard, type SetupRow, type StartInput, type Started
} from './common';

// Tap Payments: the card is saved on Tap's hosted card page through an Authorize with save_card, for the
// smallest amount, which Tap voids by itself after an hour (auto VOID). That gives a customer (cus_...),
// a saved card (card_...) and a payment agreement (payment_agreement_...). Fees are charged with a one-time
// token made from the saved card, merchant-initiated (customer_initiated false, no 3-D Secure).
// Card saving must be switched on for the merchant by Tap.
// Docs: developers.tap.company/docs/saved-cards, /docs/recurring-payments, /reference/create-an-authorize,
// /reference/create-a-token-from-saved-card, /reference/retrieve-a-card, /reference/charge-response-codes.

const API = 'https://api.tap.company/v2';
const NAME = 'Tap';
const THREE_DECIMAL = new Set(['KWD', 'BHD', 'OMR', 'JOD', 'IQD', 'LYD', 'TND']);

export const TAP_IDS = {
  customer: /^cus_[A-Za-z0-9]{6,64}$/, method: /^card_[A-Za-z0-9]{6,64}$/, agreement: /^payment_agreement_[A-Za-z0-9]{6,64}$/,
  authorize: /^auth_[A-Za-z0-9]{6,64}$/, charge: /^chg_[A-Za-z0-9]{6,64}$/, token: /^tok_[A-Za-z0-9]{6,64}$/
};

export const tapAmount = (amount: number, currency: string) => {
  const places = THREE_DECIMAL.has(currency.toUpperCase()) ? 3 : 2;
  return Math.round(amount * 10 ** places) / 10 ** places;
};
// The smallest hold Tap accepts (0.100 in three-decimal currencies, 1.00 otherwise)
export const tapHold = (currency: string) => (THREE_DECIMAL.has(currency.toUpperCase()) ? 0.1 : 1);

// Tap wants the phone split into country code and number
const CODES = ['1', '7', '20', '27', '30', '31', '32', '33', '34', '39', '41', '44', '49', '60', '61', '62', '63', '64', '65', '66', '81', '82', '86', '90', '91', '92', '93', '94', '212', '213', '216', '218', '234', '254', '880', '961', '962', '963', '964', '965', '966', '967', '968', '970', '971', '972', '973', '974'];
export function tapPhone(raw: string | null | undefined) {
  const digits = String(raw || '').trim();
  if (!digits.startsWith('+') && !digits.startsWith('00')) return undefined;
  const n = digits.replace(/^00/, '').replace(/\D/g, '');
  const code = [...CODES].sort((a, b) => b.length - a.length).find((c) => n.startsWith(c));
  if (!code || n.length - code.length < 6) return undefined;
  return { country_code: code, number: n.slice(code.length) };
}

const headers = (gw: Gateway) => {
  if (!/^sk_(test|live)_[A-Za-z0-9]{8,}$/.test(gw.secret || '')) throw new RouteError('This company’s Tap key isn’t a secret key (sk_test_… or sk_live_…)', 502);
  return { Authorization: `Bearer ${gw.secret}`, 'Content-Type': 'application/json', Accept: 'application/json' };
};
const message = (r: Reply) => r.json?.errors?.[0]?.description || r.json?.errors?.[0]?.message || r.json?.response?.message || r.json?.message;

export const tapSaver: CardSaver = {
  name: NAME,

  async start(gw: Gateway, input: StartInput): Promise<Started> {
    const currency = input.currency.toUpperCase();
    const [first, ...rest] = String(input.name || 'Customer').trim().split(/\s+/);
    const customer = input.customer_ref && TAP_IDS.customer.test(input.customer_ref)
      ? { id: input.customer_ref }
      : { first_name: first.slice(0, 50) || 'Customer', last_name: rest.join(' ').slice(0, 50) || undefined, email: validEmail(input.email), phone: tapPhone(input.phone) };
    const r = await send(NAME, `${API}/authorize`, {
      method: 'POST', headers: headers(gw),
      body: JSON.stringify({
        amount: tapHold(currency), currency, threeDSecure: true, save_card: true, customer_initiated: true,
        description: 'Card check for no-show and late cancellation fees (released automatically)',
        auto: { type: 'VOID', time: 1 },
        reference: { transaction: input.setup_id.slice(0, 50), order: input.booking.slice(0, 50) },
        metadata: { getly_booking: input.booking, getly_setup: input.setup_id },
        customer, source: { id: 'src_card' }, redirect: { url: input.return_url }
      })
    });
    const url = r.json?.transaction?.url;
    const cus = String(r.json?.customer?.id || (customer as any).id || '');
    if (!r.ok || !TAP_IDS.authorize.test(String(r.json?.id || '')) || !url) throw gatewayError(NAME, r, message(r));
    if (!TAP_IDS.customer.test(cus)) throw new RouteError('Tap didn’t return a customer for the card', 502);
    return { session: input.setup_id, provider_ref: String(r.json.id), url: String(url), customer: cus };
  },

  async finish(gw: Gateway, setup: SetupRow): Promise<SavedCard | null> {
    if (!setup.provider_ref || !TAP_IDS.authorize.test(setup.provider_ref)) throw new RouteError('That card setup wasn’t found', 404);
    const r = await send(NAME, `${API}/authorize/${encodeURIComponent(setup.provider_ref)}`, { headers: headers(gw) });
    if (!r.ok) throw gatewayError(NAME, r, message(r));
    return tapSavedCard(r.json, setup.customer_ref, async (cus, card) => {
      const c = await send(NAME, `${API}/card/${encodeURIComponent(cus)}/${encodeURIComponent(card)}`, { headers: headers(gw) });
      return c.ok ? c.json : null;
    });
  },

  async charge(gw: Gateway, input: ChargeInput): Promise<FeeCharge> {
    if (!input.agreement_ref) return { status: 'needs_customer', ref: null, detail: 'This card was saved without a Tap payment agreement. Send the customer the pay link.' };
    const t = await send(NAME, `${API}/tokens`, {
      method: 'POST', headers: headers(gw),
      body: JSON.stringify({ saved_card: { card_id: input.method_ref, customer_id: input.customer_ref } })
    });
    if (t.status === 401 || t.status === 403) return { status: 'failed', ref: null, detail: refused(NAME).message };
    if (!t.ok || !TAP_IDS.token.test(String(t.json?.id || ''))) return { ref: null, ...declined(String(message(t) || 'the saved card can’t be used')) };
    const currency = input.currency.toUpperCase();
    const r = await send(NAME, `${API}/charges`, {
      method: 'POST', headers: headers(gw),
      body: JSON.stringify({
        amount: tapAmount(input.amount, currency), currency,
        customer_initiated: false, save_card: false, threeDSecure: false,
        payment_agreement: { id: input.agreement_ref },
        customer: { id: input.customer_ref }, source: { id: t.json.id },
        description: input.description.slice(0, 255),
        // reference.idempotent: same fee + same card is one charge at Tap even if a run is retried
        reference: { transaction: input.fee_id.slice(0, 50), order: input.fee_id.slice(0, 50), idempotent: `getly-fee-${input.fee_id}-${input.method_ref}`.slice(0, 64) },
        metadata: { getly_fee: input.fee_id },
        redirect: { url: `${input.origin || 'https://api.get-ly.com'}/pay/done` }
      })
    });
    if (r.status === 401 || r.status === 403) return { status: 'failed', ref: null, detail: refused(NAME).message };
    return tapOutcome(r);
  }
};

// The saved card from an Authorize (or Charge) with save_card, once the customer finished on Tap's page
export async function tapSavedCard(a: any, expectedCustomer: string, lookup?: (customer: string, card: string) => Promise<any>): Promise<SavedCard | null> {
  if (String(a?.customer?.id || '') !== expectedCustomer) throw new RouteError('That card setup doesn’t match this booking', 400);
  const status = String(a?.status || '').toUpperCase();
  if (!['AUTHORIZED', 'CAPTURED', 'VOIDED'].includes(status)) return null;
  const contract = a?.payment_agreement?.contract;
  const card = String(a?.card?.id || (contract?.type === 'UNSCHEDULED' || String(contract?.id || '').startsWith('card_') ? contract?.id : '') || '');
  const agreement = String(a?.payment_agreement?.id || '');
  if (!TAP_IDS.method.test(card) || !TAP_IDS.agreement.test(agreement)) return null;
  let exp_month = month(a?.card?.exp_month);
  let exp_year = twoDigitYear(a?.card?.exp_year);
  if ((!exp_month || !exp_year) && lookup) {
    const full = await lookup(expectedCustomer, card).catch(() => null);
    exp_month = month(full?.exp_month) || exp_month;
    exp_year = twoDigitYear(full?.exp_year) || exp_year;
  }
  return {
    method: card, agreement,
    brand: a?.card?.brand ? String(a.card.brand).toLowerCase().slice(0, 30) : null,
    last4: last4(a?.card?.last_four), exp_month, exp_year
  };
}

export function tapOutcome(r: Reply): FeeCharge {
  const c = r.json || {};
  const id = TAP_IDS.charge.test(String(c.id || '')) ? String(c.id) : null;
  const status = String(c.status || '').toUpperCase();
  const code = String(c.response?.code || '');
  const text = String(c.response?.message || message(r) || '');
  if (r.ok && status === 'CAPTURED' && id) return { status: 'charged', ref: id, detail: null };
  // 100 Initiated with a transaction URL: the bank wants the customer; 512/516/1109: authentication problems
  if (status === 'INITIATED' || code === '100' || ['512', '516', '1109'].includes(code)) return { status: 'needs_customer', ref: id, detail: NEEDS_AUTH };
  if (['DECLINED', 'RESTRICTED', 'FAILED', 'TIMEDOUT', 'CANCELLED', 'ABANDONED', 'VOID'].includes(status) || /^5\d\d$/.test(code)) {
    return { ref: id, ...declined(text) };
  }
  return { status: 'failed', ref: id, detail: text ? `Tap said: ${text.slice(0, 200)}` : `Tap error ${r.status}` };
}
