// node --import ./tests/_alias.mjs tests/saved-cards-gateways.test.mts  (Node 22.6+ strips the types)
// Saved cards for no-show fees on more gateways (migration 1040): each adapter's requests and its mapping of
// the gateways' documented sample responses, against a stubbed fetch. No real keys, no network.
import assert from 'node:assert/strict';
import { cardSaverFor, CARD_SAVER_PROVIDERS, stripeSaver } from '../lib/savedCards.ts';
import { adyenKey, adyenOutcome, adyenSavedCard } from '../lib/cardSavers/adyen.ts';
import { tapAmount, tapHold, tapOutcome, tapPhone, tapSavedCard } from '../lib/cardSavers/tap.ts';
import { mollieOutcome, mollieValue, mollieWait } from '../lib/cardSavers/mollie.ts';

const tests: [string, () => unknown][] = [];
const test = (name: string, fn: () => unknown) => tests.push([name, fn]);

type Call = { url: string; method: string; headers: Record<string, string>; body: any };
let calls: Call[] = [];
let replies: { status: number; json: any }[] = [];
const realFetch = globalThis.fetch;
function stub(...r: { status: number; json: any }[]) {
  calls = [];
  replies = r;
  (globalThis as any).fetch = async (url: string, init: any = {}) => {
    const body = typeof init.body === 'string' ? (init.body.startsWith('{') ? JSON.parse(init.body) : Object.fromEntries(new URLSearchParams(init.body))) : null;
    calls.push({ url, method: init.method || 'GET', headers: init.headers || {}, body });
    const next = replies.shift() || { status: 500, json: { message: 'no stubbed reply' } };
    const text = JSON.stringify(next.json);
    return { ok: next.status >= 200 && next.status < 300, status: next.status, text: async () => text, json: async () => next.json } as any;
  };
}
mollieWait.ms = 0;

const SETUP = 'gs_0123456789abcdef0123456789abcdef';
const startInput = {
  customer_ref: null, contact_id: '6b1c2f9e-1111-4222-8333-944455556666', name: 'Sara Al Ahmad', email: 'sara@example.com', phone: '+966 50 123 4567',
  consent: 'I allow QA Studio to save my card…', setup_id: SETUP,
  return_url: `https://api.get-ly.com/book/card-saved?token=${'a'.repeat(64)}&session=${SETUP}`,
  cancel_url: 'https://api.get-ly.com/book/cancel/x', booking: 'b1b1b1b1-0000-4000-8000-000000000001', currency: 'sar', company: 'QA Studio'
};
const charge = { amount: 25, currency: 'eur', customer_ref: '', method_ref: '', agreement_ref: null as string | null, description: 'No-show fee: Massage 60', fee_id: 'f0f0f0f0-0000-4000-8000-0000000000aa', attempt: 1, origin: 'https://api.get-ly.com' };

// --- registry ----------------------------------------------------------------------------------
test('registry: Stripe, Adyen, Tap and Mollie save cards; others do not', () => {
  assert.deepEqual(CARD_SAVER_PROVIDERS.sort(), ['adyen', 'mollie', 'stripe', 'tap']);
  for (const p of ['checkout', 'moyasar', 'square', 'paypal', 'razorpay', 'paystack', 'custom', '', null, 'constructor', '__proto__']) assert.equal(cardSaverFor(p as any), null, String(p));
});

// --- Stripe unchanged -------------------------------------------------------------------------------
test('stripe: start sends the same Checkout setup request with {CHECKOUT_SESSION_ID}', async () => {
  stub({ status: 200, json: { id: 'cus_Test12345' } }, { status: 200, json: { id: 'cs_test_a1b2c3d4e5', url: 'https://checkout.stripe.com/c/pay/cs_test_a1b2c3d4e5' } });
  const out = await stripeSaver.start({ provider: 'stripe', mode: 'test', config: {}, secret: 'sk_test_abc' }, startInput);
  assert.deepEqual(out, { session: 'cs_test_a1b2c3d4e5', provider_ref: null, url: 'https://checkout.stripe.com/c/pay/cs_test_a1b2c3d4e5', customer: 'cus_Test12345' });
  assert.equal(calls[1].url, 'https://api.stripe.com/v1/checkout/sessions');
  assert.equal(calls[1].body.mode, 'setup');
  assert.equal(calls[1].body.success_url, `https://api.get-ly.com/book/card-saved?token=${'a'.repeat(64)}&session={CHECKOUT_SESSION_ID}`);
  assert.equal(calls[1].body['custom_text[submit][message]'], startInput.consent);
});
test('stripe: off-session charge and 3-D Secure fall back exactly as before', async () => {
  stub({ status: 200, json: { id: 'pi_3Test123456', status: 'succeeded' } });
  const ok = await stripeSaver.charge({ provider: 'stripe', mode: 'test', config: {}, secret: 'sk_test_abc' }, { ...charge, customer_ref: 'cus_Test12345', method_ref: 'pm_Test12345' });
  assert.deepEqual(ok, { status: 'charged', ref: 'pi_3Test123456', detail: null });
  assert.equal(calls[0].headers['Idempotency-Key'], `getly-fee-${charge.fee_id}-pm_Test12345`);
  assert.equal(calls[0].body.off_session, 'true');
  assert.equal(calls[0].body.amount, '2500');
  stub({ status: 402, json: { error: { code: 'authentication_required', message: 'Authentication required', payment_intent: { id: 'pi_3Auth123456', status: 'requires_payment_method' } } } });
  const auth = await stripeSaver.charge({ provider: 'stripe', mode: 'test', config: {}, secret: 'sk_test_abc' }, { ...charge, customer_ref: 'cus_Test12345', method_ref: 'pm_Test12345' });
  assert.equal(auth.status, 'needs_customer');
  assert.match(auth.detail!, /confirm this payment/);
});

// --- Adyen --------------------------------------------------------------------------------------------
const adyen = { provider: 'adyen', mode: 'test' as const, config: { merchant_account: 'QAStudioECOM' }, secret: 'AQE1hmfxKo3NaxZDw0m/n3Q5qf3Ve55dHZxYTFdTxWq+l3JOk=' };
test('adyen: start makes a zero-value Pay by Link that stores the card, one shopperReference per setup', async () => {
  stub({ status: 201, json: { id: 'PL61C53A8B97E6915A', url: 'https://test.adyen.link/PL61C53A8B97E6915A', expiresAt: '2026-11-22T13:00:00Z', status: 'active' } });
  const out = await cardSaverFor('adyen')!.start(adyen, startInput);
  assert.deepEqual(out, { session: SETUP, provider_ref: 'PL61C53A8B97E6915A', url: 'https://test.adyen.link/PL61C53A8B97E6915A', customer: 'getly-0123456789abcdef0123456789abcdef' });
  const c = calls[0];
  assert.equal(c.url, 'https://checkout-test.adyen.com/v71/paymentLinks');
  assert.equal(c.headers['X-API-Key'], adyen.secret);
  assert.deepEqual(c.body.amount, { value: 0, currency: 'SAR' });
  assert.equal(c.body.storePaymentMethodMode, 'enabled');
  assert.equal(c.body.recurringProcessingModel, 'UnscheduledCardOnFile');
  assert.equal(c.body.shopperReference, 'getly-0123456789abcdef0123456789abcdef');
  assert.equal(c.body.returnUrl, startInput.return_url);
  assert.equal(c.body.merchantAccount, 'QAStudioECOM');
});
test('adyen: live needs the URL prefix', async () => {
  await assert.rejects(cardSaverFor('adyen')!.start({ ...adyen, mode: 'live' }, startInput), /live URL prefix/);
});
test('adyen: finish reads the card stored under the setup (two-digit year)', async () => {
  stub({ status: 200, json: { id: 'PL61C53A8B97E6915A', status: 'completed', shopperReference: 'getly-0123456789abcdef0123456789abcdef' } },
    { status: 200, json: { storedPaymentMethods: [{ id: 'M5N7TQ4TG5PFWR50', brand: 'visa', lastFour: '1111', expiryMonth: '03', expiryYear: '30', holderName: 'Sara', supportedRecurringProcessingModels: ['CardOnFile', 'Subscription', 'UnscheduledCardOnFile'] }] } });
  const card = await cardSaverFor('adyen')!.finish(adyen, { session: SETUP, provider_ref: 'PL61C53A8B97E6915A', customer_ref: 'getly-0123456789abcdef0123456789abcdef', query: {} });
  assert.deepEqual(card, { method: 'M5N7TQ4TG5PFWR50', agreement: null, brand: 'visa', last4: '1111', exp_month: 3, exp_year: 2030 });
  assert.match(calls[1].url, /storedPaymentMethods\?merchantAccount=QAStudioECOM&shopperReference=getly-0123/);
  assert.equal(adyenSavedCard({ storedPaymentMethods: [] }), null);
});
test('adyen: an unfinished link saves nothing', async () => {
  stub({ status: 200, json: { id: 'PL61C53A8B97E6915A', status: 'active', shopperReference: 'getly-0123456789abcdef0123456789abcdef' } });
  assert.equal(await cardSaverFor('adyen')!.finish(adyen, { session: SETUP, provider_ref: 'PL61C53A8B97E6915A', customer_ref: 'getly-0123456789abcdef0123456789abcdef', query: {} }), null);
});
test('adyen: charge is ContAuth UnscheduledCardOnFile with a short idempotency key', async () => {
  stub({ status: 200, json: { pspReference: '993617895204576J', resultCode: 'Authorised', amount: { currency: 'EUR', value: 2500 } } });
  const out = await cardSaverFor('adyen')!.charge(adyen, { ...charge, customer_ref: 'getly-0123456789abcdef0123456789abcdef', method_ref: 'M5N7TQ4TG5PFWR50' });
  assert.deepEqual(out, { status: 'charged', ref: '993617895204576J', detail: null });
  const b = calls[0].body;
  assert.equal(calls[0].url, 'https://checkout-test.adyen.com/v71/payments');
  assert.deepEqual(b.paymentMethod, { type: 'scheme', storedPaymentMethodId: 'M5N7TQ4TG5PFWR50' });
  assert.equal(b.shopperInteraction, 'ContAuth');
  assert.equal(b.recurringProcessingModel, 'UnscheduledCardOnFile');
  assert.deepEqual(b.amount, { value: 2500, currency: 'EUR' });
  assert.ok(calls[0].headers['Idempotency-Key'].length <= 64);
  assert.equal(calls[0].headers['Idempotency-Key'], adyenKey(charge.fee_id, 'M5N7TQ4TG5PFWR50'));
});
test('adyen: documented refused / authentication / pending results', () => {
  const refused = adyenOutcome({ ok: true, status: 200, json: { pspReference: '851563882585825A', refusalReason: 'Expired Card', resultCode: 'Refused', refusalReasonCode: '6' } });
  assert.equal(refused.status, 'needs_customer');
  assert.match(refused.detail!, /declined: Expired Card/);
  assert.equal(adyenOutcome({ ok: true, status: 200, json: { pspReference: '851563882585825B', resultCode: 'IdentifyShopper' } }).status, 'needs_customer');
  assert.equal(adyenOutcome({ ok: true, status: 200, json: { pspReference: '851563882585825C', resultCode: 'Pending' } }).status, 'failed');
  assert.equal(adyenOutcome({ ok: false, status: 422, json: { status: 422, errorCode: '14_0417', message: 'Could not find stored payment method', errorType: 'validation' } }).detail, 'Adyen said: Could not find stored payment method');
});

// --- Tap ----------------------------------------------------------------------------------------------
const tap = { provider: 'tap', mode: 'test' as const, config: {}, secret: 'sk_test_XKokBfNWv6FIYuTMg5sLPjhJ' };
test('tap: start authorizes the smallest hold with save_card and auto VOID on the hosted card page', async () => {
  stub({ status: 200, json: { id: 'auth_TS04A0520231128Qx2b1811426', status: 'INITIATED', amount: 1, currency: 'SAR', customer: { id: 'cus_TS01A4620230032p4KP1406279' }, transaction: { url: 'https://sandbox.payments.tap.company/test_gosell/v2/payment/tap_process.aspx?chg=abc' } } });
  const out = await cardSaverFor('tap')!.start(tap, startInput);
  assert.deepEqual(out, { session: SETUP, provider_ref: 'auth_TS04A0520231128Qx2b1811426', url: 'https://sandbox.payments.tap.company/test_gosell/v2/payment/tap_process.aspx?chg=abc', customer: 'cus_TS01A4620230032p4KP1406279' });
  const b = calls[0].body;
  assert.equal(calls[0].url, 'https://api.tap.company/v2/authorize');
  assert.equal(calls[0].headers.Authorization, `Bearer ${tap.secret}`);
  assert.equal(b.save_card, true);
  assert.equal(b.threeDSecure, true);
  assert.deepEqual(b.auto, { type: 'VOID', time: 1 });
  assert.equal(b.amount, 1);
  assert.equal(b.currency, 'SAR');
  assert.deepEqual(b.source, { id: 'src_card' });
  assert.deepEqual(b.customer.phone, { country_code: '966', number: '501234567' });
  assert.equal(b.redirect.url, startInput.return_url);
});
test('tap: hold, amount and phone helpers', () => {
  assert.equal(tapHold('KWD'), 0.1);
  assert.equal(tapHold('aed'), 1);
  assert.equal(tapAmount(12.3456, 'KWD'), 12.346);
  assert.equal(tapAmount(12.345, 'SAR'), 12.35);
  assert.deepEqual(tapPhone('+965 5123 4567'), { country_code: '965', number: '51234567' });
  assert.deepEqual(tapPhone('00971501234567'), { country_code: '971', number: '501234567' });
  assert.equal(tapPhone('0501234567'), undefined);
});
test('tap: finish takes card, customer and payment agreement from the authorize (documented sample)', async () => {
  const sample = {
    id: 'auth_TS04A0520231128Qx2b1811426', status: 'AUTHORIZED', response: { code: '001', message: 'Authorized' },
    card: { object: 'card', id: 'card_YOh6102321312TNL13qE5C584', first_six: '424242', brand: 'VISA', last_four: '4242' },
    customer: { id: 'cus_TS01A4620230032p4KP1406279' },
    payment_agreement: { id: 'payment_agreement_TS07A4620230032t4K21406294', contract: { id: 'card_YOh6102321312TNL13qE5C584', type: 'UNSCHEDULED' } }
  };
  stub({ status: 200, json: sample }, { status: 200, json: { id: 'card_YOh6102321312TNL13qE5C584', brand: 'VISA', last_four: '4242', exp_month: 1, exp_year: 39 } });
  const card = await cardSaverFor('tap')!.finish(tap, { session: SETUP, provider_ref: 'auth_TS04A0520231128Qx2b1811426', customer_ref: 'cus_TS01A4620230032p4KP1406279', query: { tap_id: 'auth_TS04A0520231128Qx2b1811426' } });
  assert.deepEqual(card, { method: 'card_YOh6102321312TNL13qE5C584', agreement: 'payment_agreement_TS07A4620230032t4K21406294', brand: 'visa', last4: '4242', exp_month: 1, exp_year: 2039 });
  assert.equal(calls[1].url, 'https://api.tap.company/v2/card/cus_TS01A4620230032p4KP1406279/card_YOh6102321312TNL13qE5C584');
  // card id only inside the agreement's contract still works
  const noCardId = await tapSavedCard({ ...sample, card: { brand: 'VISA', last_four: '4242' } }, 'cus_TS01A4620230032p4KP1406279');
  assert.equal(noCardId?.method, 'card_YOh6102321312TNL13qE5C584');
  await assert.rejects(tapSavedCard(sample, 'cus_SomeoneElse123456'), /doesn’t match/);
  assert.equal(await tapSavedCard({ ...sample, status: 'DECLINED' }, 'cus_TS01A4620230032p4KP1406279'), null);
});
test('tap: charge makes a token from the saved card, then a merchant-initiated charge', async () => {
  stub({ status: 200, json: { id: 'tok_Xpwg5023232fYKl14Ig8h583', card: { on_file: true } } },
    { status: 200, json: { id: 'chg_TS02A2720230055g4JO1406864', status: 'CAPTURED', response: { code: '000', message: 'Captured' } } });
  const out = await cardSaverFor('tap')!.charge(tap, { ...charge, currency: 'kwd', amount: 5, customer_ref: 'cus_TS01A4620230032p4KP1406279', method_ref: 'card_YOh6102321312TNL13qE5C584', agreement_ref: 'payment_agreement_TS07A4620230032t4K21406294' });
  assert.deepEqual(out, { status: 'charged', ref: 'chg_TS02A2720230055g4JO1406864', detail: null });
  assert.deepEqual(calls[0].body, { saved_card: { card_id: 'card_YOh6102321312TNL13qE5C584', customer_id: 'cus_TS01A4620230032p4KP1406279' } });
  const b = calls[1].body;
  assert.equal(b.customer_initiated, false);
  assert.equal(b.threeDSecure, false);
  assert.deepEqual(b.payment_agreement, { id: 'payment_agreement_TS07A4620230032t4K21406294' });
  assert.deepEqual(b.source, { id: 'tok_Xpwg5023232fYKl14Ig8h583' });
  assert.equal(b.amount, 5);
  assert.equal(b.currency, 'KWD');
  assert.equal(b.redirect.url, 'https://api.get-ly.com/pay/done');
});
test('tap: no agreement means a pay link, never a charge', async () => {
  stub();
  const out = await cardSaverFor('tap')!.charge(tap, { ...charge, customer_ref: 'cus_TS01A4620230032p4KP1406279', method_ref: 'card_YOh6102321312TNL13qE5C584', agreement_ref: null });
  assert.equal(out.status, 'needs_customer');
  assert.equal(calls.length, 0);
});
test('tap: documented response codes map to declined / bank confirmation', () => {
  const declinedOut = tapOutcome({ ok: true, status: 200, json: { id: 'chg_TS02A2720230055g4JO1406865', status: 'DECLINED', response: { code: '505', message: 'Insufficient Funds' } } });
  assert.equal(declinedOut.status, 'needs_customer');
  assert.match(declinedOut.detail!, /Insufficient Funds/);
  assert.equal(tapOutcome({ ok: true, status: 200, json: { id: 'chg_TS02A2720230055g4JO1406866', status: 'INITIATED', response: { code: '100' }, transaction: { url: 'https://x' } } }).detail, 'The card’s bank wants the customer to confirm this payment. Send them the pay link.');
  assert.equal(tapOutcome({ ok: false, status: 400, json: { errors: [{ code: '1109', description: 'Non-3D secure transactions are not allowed' }] } }).status, 'failed');
});

// --- Mollie -------------------------------------------------------------------------------------------
const mollie = { provider: 'mollie', mode: 'test' as const, config: {}, secret: 'test_dHar4XY7LxsDOtmnkVtjNVWXLSlXsM' };
test('mollie: start creates a customer and a zero-amount first payment on the hosted checkout', async () => {
  stub({ status: 201, json: { resource: 'customer', id: 'cst_8wmqcHMN4U' } },
    { status: 201, json: { resource: 'payment', id: 'tr_7UhSN1zuXS', status: 'open', sequenceType: 'first', _links: { checkout: { href: 'https://www.mollie.com/checkout/select-method/7UhSN1zuXS' } } } });
  const out = await cardSaverFor('mollie')!.start(mollie, { ...startInput, currency: 'eur' });
  assert.deepEqual(out, { session: SETUP, provider_ref: 'tr_7UhSN1zuXS', url: 'https://www.mollie.com/checkout/select-method/7UhSN1zuXS', customer: 'cst_8wmqcHMN4U' });
  const b = calls[1].body;
  assert.deepEqual(b.amount, { currency: 'EUR', value: '0.00' });
  assert.equal(b.sequenceType, 'first');
  assert.equal(b.method, 'creditcard');
  assert.equal(b.customerId, 'cst_8wmqcHMN4U');
  assert.equal(b.redirectUrl, startInput.return_url);
  assert.equal(calls[1].headers['Idempotency-Key'], `getly-setup-${SETUP}`);
});
test('mollie: an earlier customer on the same gateway is reused', async () => {
  stub({ status: 201, json: { id: 'tr_7UhSN1zuXT', _links: { checkout: { href: 'https://www.mollie.com/checkout/x' } } } });
  await cardSaverFor('mollie')!.start(mollie, { ...startInput, customer_ref: 'cst_8wmqcHMN4U' });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].body.customerId, 'cst_8wmqcHMN4U');
});
test('mollie: finish reads the mandate (documented card details)', async () => {
  stub({ status: 200, json: { id: 'tr_7UhSN1zuXS', status: 'paid', customerId: 'cst_8wmqcHMN4U', mandateId: 'mdt_h3gAaD5zP' } },
    { status: 200, json: { resource: 'mandate', id: 'mdt_h3gAaD5zP', status: 'valid', method: 'creditcard', details: { cardHolder: 'Sara', cardNumber: '6787', cardLabel: 'Mastercard', cardFingerprint: 'abc', cardExpiryDate: '2029-05-31' } } });
  const card = await cardSaverFor('mollie')!.finish(mollie, { session: SETUP, provider_ref: 'tr_7UhSN1zuXS', customer_ref: 'cst_8wmqcHMN4U', query: {} });
  assert.deepEqual(card, { method: 'mdt_h3gAaD5zP', agreement: null, brand: 'mastercard', last4: '6787', exp_month: 5, exp_year: 2029 });
  assert.equal(calls[1].url, 'https://api.mollie.com/v2/customers/cst_8wmqcHMN4U/mandates/mdt_h3gAaD5zP');
});
test('mollie: recurring charge, waiting through pending', async () => {
  stub({ status: 201, json: { id: 'tr_ncaPcAhuUV', status: 'pending', sequenceType: 'recurring' } }, { status: 200, json: { id: 'tr_ncaPcAhuUV', status: 'paid' } });
  const out = await cardSaverFor('mollie')!.charge(mollie, { ...charge, customer_ref: 'cst_8wmqcHMN4U', method_ref: 'mdt_h3gAaD5zP' });
  assert.deepEqual(out, { status: 'charged', ref: 'tr_ncaPcAhuUV', detail: null });
  const b = calls[0].body;
  assert.deepEqual(b.amount, { currency: 'EUR', value: '25.00' });
  assert.equal(b.sequenceType, 'recurring');
  assert.equal(b.mandateId, 'mdt_h3gAaD5zP');
  assert.equal(calls[0].headers['Idempotency-Key'], `getly-fee-${charge.fee_id}-mdt_h3gAaD5zP`);
});
test('mollie: documented failure reasons', () => {
  assert.equal(mollieOutcome({ id: 'tr_1', status: 'failed', details: { failureReason: 'authentication_required' } }).detail, 'The card’s bank wants the customer to confirm this payment. Send them the pay link.');
  const d = mollieOutcome({ id: 'tr_ncaPcAhuUV', status: 'failed', details: { failureReason: 'insufficient_funds', failureMessage: 'The card has insufficient funds.' } });
  assert.equal(d.status, 'needs_customer');
  assert.match(d.detail!, /insufficient funds/);
  assert.equal(mollieOutcome({ id: 'tr_ncaPcAhuUV', status: 'pending' }).status, 'failed');
  assert.equal(mollieValue(10, 'JPY'), '10');
});

let failed = 0;
for (const [name, fn] of tests) {
  try { await fn(); console.log(`ok - ${name}`); } catch (err) { failed++; console.error(`not ok - ${name}\n`, err); }
}
(globalThis as any).fetch = realFetch;
console.log(`${tests.length - failed}/${tests.length} passed`);
if (failed) process.exitCode = 1;
