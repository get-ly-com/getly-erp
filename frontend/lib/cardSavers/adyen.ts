import { createHash } from 'crypto';
import { RouteError } from '@/lib/serverDb';
import {
  NEEDS_AUTH, declined, gatewayError, last4, month, refused, send, twoDigitYear,
  type CardSaver, type ChargeInput, type FeeCharge, type Gateway, type Reply, type SavedCard, type SetupRow, type StartInput, type Started
} from './common';
import { minor } from '@/lib/payAdapters';

// Adyen (Checkout API v71): a zero-value Pay by Link page ("Confirm preauthorization") stores the card with
// recurringProcessingModel UnscheduledCardOnFile. Each setup gets its own shopperReference (getly-<setup>),
// so the stored card listed under it afterwards is exactly the one saved here, and no personal data goes in
// the reference. Fees are /payments with the stored card, shopperInteraction ContAuth.
// Docs: docs.adyen.com/unified-commerce/pay-by-link/create-payment-links/api, /online-payments/tokenization/
// make-token-payments, /api-explorer/Checkout/71/get/storedPaymentMethods, /online-payments/build-your-
// integration/payment-result-codes.

const NAME = 'Adyen';
export const ADYEN_IDS = {
  link: /^PL[A-Z0-9]{8,40}$/, customer: /^getly-[0-9a-f]{32}$/, method: /^[A-Za-z0-9]{8,64}$/, payment: /^[A-Z0-9]{16}$/
};

export const adyenBase = (gw: Gateway) => {
  if (gw.mode !== 'live') return 'https://checkout-test.adyen.com/v71';
  const prefix = String(gw.config?.live_prefix || '');
  if (!/^[a-z0-9-]{4,80}$/i.test(prefix)) throw new RouteError('The Adyen live URL prefix is missing in Shop settings', 502);
  return `https://${prefix}-checkout-live.adyenpayments.com/checkout/v71`;
};
const merchant = (gw: Gateway) => {
  const m = String(gw.config?.merchant_account || '');
  if (!m) throw new RouteError('The Adyen merchant account is missing in Shop settings', 502);
  return m;
};
const headers = (gw: Gateway, idempotency?: string) => {
  if (!gw.secret || gw.secret.length < 20) throw new RouteError('This company’s Adyen API key looks wrong', 502);
  return { 'X-API-Key': gw.secret, 'Content-Type': 'application/json', Accept: 'application/json', ...(idempotency ? { 'Idempotency-Key': idempotency } : {}) };
};
const message = (r: Reply) => r.json?.message || r.json?.errorCode;
// Adyen idempotency keys are at most 64 characters
export const adyenKey = (fee: string, method: string) => `getly-fee-${createHash('sha256').update(`${fee}:${method}`).digest('hex').slice(0, 48)}`;

export const adyenSaver: CardSaver = {
  name: NAME,

  async start(gw: Gateway, input: StartInput): Promise<Started> {
    const shopper = `getly-${input.setup_id.replace(/^gs_/, '')}`;
    if (!ADYEN_IDS.customer.test(shopper)) throw new RouteError('That card setup wasn’t found', 400);
    const currency = input.currency.toUpperCase();
    const r = await send(NAME, `${adyenBase(gw)}/paymentLinks`, {
      method: 'POST', headers: headers(gw, `getly-setup-${input.setup_id}`),
      body: JSON.stringify({
        merchantAccount: merchant(gw), reference: input.setup_id,
        amount: { value: 0, currency },
        description: 'Card saved for no-show and late cancellation fees',
        shopperReference: shopper,
        storePaymentMethodMode: 'enabled',                 // the customer already agreed to the wording on our page
        recurringProcessingModel: 'UnscheduledCardOnFile',
        allowedPaymentMethods: ['scheme'],
        returnUrl: input.return_url,
        expiresAt: new Date(Date.now() + 3600 * 1000).toISOString().replace(/\.\d{3}Z$/, 'Z'),
        metadata: { getly_booking: input.booking }
      })
    });
    if (!r.ok || !ADYEN_IDS.link.test(String(r.json?.id || '')) || !r.json?.url) throw gatewayError(NAME, r, message(r));
    return { session: input.setup_id, provider_ref: String(r.json.id), url: String(r.json.url), customer: shopper };
  },

  async finish(gw: Gateway, setup: SetupRow): Promise<SavedCard | null> {
    if (!setup.provider_ref || !ADYEN_IDS.link.test(setup.provider_ref)) throw new RouteError('That card setup wasn’t found', 404);
    const link = await send(NAME, `${adyenBase(gw)}/paymentLinks/${encodeURIComponent(setup.provider_ref)}`, { headers: headers(gw) });
    if (!link.ok) throw gatewayError(NAME, link, message(link));
    if (link.json?.shopperReference && link.json.shopperReference !== setup.customer_ref) throw new RouteError('That card setup doesn’t match this booking', 400);
    if (!['completed', 'paymentPending'].includes(String(link.json?.status))) return null;
    const q = new URLSearchParams({ merchantAccount: merchant(gw), shopperReference: setup.customer_ref });
    const list = await send(NAME, `${adyenBase(gw)}/storedPaymentMethods?${q}`, { headers: headers(gw) });
    if (!list.ok) throw gatewayError(NAME, list, message(list));
    return adyenSavedCard(list.json);
  },

  async charge(gw: Gateway, input: ChargeInput): Promise<FeeCharge> {
    const currency = input.currency.toUpperCase();
    const r = await send(NAME, `${adyenBase(gw)}/payments`, {
      method: 'POST', headers: headers(gw, adyenKey(input.fee_id, input.method_ref)),
      body: JSON.stringify({
        merchantAccount: merchant(gw), reference: `getly-fee-${input.fee_id}`,
        amount: { value: minor(input.amount, currency), currency },
        paymentMethod: { type: 'scheme', storedPaymentMethodId: input.method_ref },
        shopperReference: input.customer_ref, shopperInteraction: 'ContAuth', recurringProcessingModel: 'UnscheduledCardOnFile',
        shopperStatement: input.description.slice(0, 22).replace(/[^A-Za-z0-9 .,'_-]/g, ''),
        metadata: { getly_fee: input.fee_id }
      })
    });
    if (r.status === 401 || r.status === 403) return { status: 'failed', ref: null, detail: refused(NAME).message };
    return adyenOutcome(r);
  }
};

// The card stored under this setup's shopperReference
export function adyenSavedCard(json: any): SavedCard | null {
  const cards = (json?.storedPaymentMethods || []).filter((m: any) => ADYEN_IDS.method.test(String(m?.id || ''))
    && (!m.supportedRecurringProcessingModels || m.supportedRecurringProcessingModels.includes('UnscheduledCardOnFile')));
  const m = cards[cards.length - 1];
  if (!m) return null;
  return {
    method: String(m.id), agreement: null,
    brand: m.brand ? String(m.brand).toLowerCase().slice(0, 30) : null,
    last4: last4(m.lastFour), exp_month: month(m.expiryMonth), exp_year: twoDigitYear(m.expiryYear)
  };
}

export function adyenOutcome(r: Reply): FeeCharge {
  const j = r.json || {};
  const id = ADYEN_IDS.payment.test(String(j.pspReference || '')) ? String(j.pspReference) : null;
  const code = String(j.resultCode || '');
  if (r.ok && code === 'Authorised' && id) return { status: 'charged', ref: id, detail: null };
  if (['RedirectShopper', 'IdentifyShopper', 'ChallengeShopper', 'PresentToShopper'].includes(code)) return { status: 'needs_customer', ref: id, detail: NEEDS_AUTH };
  if (code === 'Refused' || code === 'Cancelled') return { ref: id, ...declined(String(j.refusalReason || '')) };
  if (code === 'Pending' || code === 'Received') return { status: 'failed', ref: id, detail: `Adyen is still processing this payment${id ? ` (${id})` : ''}. Check it in Adyen before trying again.` };
  const text = String(j.refusalReason || j.message || '');
  return { status: 'failed', ref: id, detail: text ? `Adyen said: ${text.slice(0, 200)}` : `Adyen error ${r.status}` };
}
