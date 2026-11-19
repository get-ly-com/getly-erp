// node tests/spend-travel-partners.test.mts  (Node 22.6+ strips the types)
// Stripe-Signature verification with a known secret, and the Stripe Issuing / Duffel adapters
// against sample payloads shaped like the ones in their API docs.
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { authorizationFacts, cardBody, formEncode, transactionFacts, verifyStripeSignature } from '../lib/issuing.ts';
import { offerRequestBody, offerSummary, orderBody, orderFacts, policyFlags, staySummary } from '../lib/duffel.ts';

const ok = (name: string, fn: () => void) => { fn(); console.log('ok -', name); };

// --- Stripe webhook signature ---------------------------------------------------------------
const secret = 'whsec_test_secret_for_unit_test';
const body = JSON.stringify({ id: 'evt_1', type: 'issuing_authorization.request', data: { object: { id: 'iauth_1' } } });
const t = 1700000000;
const sign = (payload: string, ts: number, key = secret) => createHmac('sha256', key).update(`${ts}.${payload}`).digest('hex');
const header = `t=${t},v1=${sign(body, t)}`;
ok('accepts a correct Stripe-Signature', () => assert.equal(verifyStripeSignature(Buffer.from(body), header, secret, t + 10), true));
ok('accepts when one of several v1 signatures matches', () => assert.equal(verifyStripeSignature(body, `t=${t},v1=${'0'.repeat(64)},v1=${sign(body, t)}`, secret, t), true));
ok('rejects a tampered body', () => assert.equal(verifyStripeSignature(body.replace('iauth_1', 'iauth_2'), header, secret, t), false));
ok('rejects the wrong secret', () => assert.equal(verifyStripeSignature(body, `t=${t},v1=${sign(body, t, 'whsec_other')}`, secret, t), false));
ok('rejects an old timestamp (replay)', () => assert.equal(verifyStripeSignature(body, header, secret, t + 301), false));
ok('rejects a missing header or secret', () => {
  assert.equal(verifyStripeSignature(body, undefined, secret, t), false);
  assert.equal(verifyStripeSignature(body, header, '', t), false);
});
ok('rejects v0-only or malformed headers', () => {
  assert.equal(verifyStripeSignature(body, `t=${t},v0=${sign(body, t)}`, secret, t), false);
  assert.equal(verifyStripeSignature(body, 'garbage', secret, t), false);
});

// --- Stripe Issuing adapters -------------------------------------------------------------------
ok('builds a virtual card body with spending controls', () => {
  const b = cardBody({ cardholder: 'ich_1', currency: 'USD', perTxn: 100, monthly: 1500.5, categories: ['airlines_air_carriers'] });
  assert.equal(b.type, 'virtual');
  assert.equal(b.currency, 'usd');
  assert.deepEqual(b.spending_controls.spending_limits, [{ amount: 10000, interval: 'per_authorization' }, { amount: 150050, interval: 'monthly' }]);
  const enc = decodeURIComponent(formEncode(b));
  assert.ok(enc.includes('spending_controls[spending_limits][1][interval]=monthly'));
  assert.ok(enc.includes('spending_controls[allowed_categories][0]=airlines_air_carriers'));
});
ok('zero-decimal currencies are not multiplied', () => assert.equal(cardBody({ cardholder: 'x', currency: 'JPY', perTxn: 5000 }).spending_controls.spending_limits![0].amount, 5000));
ok('reads an authorization request', () => {
  const f = authorizationFacts({ id: 'iauth_1', object: 'issuing.authorization', amount: 0, currency: 'usd', approved: false, card: { id: 'ic_1' },
    merchant_data: { name: 'ROCKET RIDES', category: 'taxicabs_limousines' }, pending_request: { amount: 2350, currency: 'usd' } });
  assert.deepEqual(f, { authorization_id: 'iauth_1', card: 'ic_1', amount: 23.5, currency: 'USD', merchant: 'ROCKET RIDES', merchant_category: 'taxicabs_limousines' });
});
ok('reads a capture as a positive charge and a refund as negative', () => {
  const cap = transactionFacts({ id: 'ipi_1', object: 'issuing.transaction', amount: -2350, currency: 'usd', card: 'ic_1', type: 'capture', created: 1700000000, merchant_data: { name: 'ROCKET RIDES' } });
  assert.equal(cap.amount, 23.5);
  assert.equal(cap.card, 'ic_1');
  assert.equal(cap.date, '2023-11-14');
  assert.equal(transactionFacts({ id: 'ipi_2', amount: 500, currency: 'usd', card: 'ic_1' }).amount, -5);
});

// --- Duffel adapters -------------------------------------------------------------------------
const offer = {
  id: 'off_0000AJyeTHz7LmBoXMg7Sv', total_amount: '450.20', total_currency: 'GBP', owner: { name: 'Duffel Airways', iata_code: 'ZZ' },
  expires_at: '2026-12-01T10:00:00Z', payment_requirements: { requires_instant_payment: false, payment_required_by: '2026-12-02T10:00:00Z' },
  passengers: [{ id: 'pas_0000AJyeTHz7LmBoXMg7Sw', type: 'adult' }],
  slices: [{ duration: 'PT7H30M', segments: [{ origin: { iata_code: 'LHR' }, destination: { iata_code: 'JFK' }, departing_at: '2026-12-10T09:00:00',
    arriving_at: '2026-12-10T12:30:00', marketing_carrier: { iata_code: 'ZZ' }, marketing_carrier_flight_number: '101', passengers: [{ cabin_class: 'business' }] }] }]
};
const policy = { short_class: 'economy' as const, long_class: 'premium_economy' as const, long_haul_hours: 6, currency: 'GBP' };
ok('builds an offer request for a return trip', () => {
  const b = offerRequestBody({ origin: 'LHR', destination: 'JFK', depart: '2026-12-10', returnDate: '2026-12-14', passengers: 1, cabin: 'economy' });
  assert.equal(b.data.slices.length, 2);
  assert.equal(b.data.slices[1].origin, 'JFK');
  assert.deepEqual(b.data.passengers, [{ type: 'adult' }]);
});
ok('flags a cabin above the policy and a fare over the estimate', () => {
  const f = policyFlags(offer, { flight_hours: null, est_transport: 400, currency: 'GBP' }, policy);
  assert.deepEqual(f.map((x) => x.code), ['cabin', 'fare']);
});
ok('an economy fare within the estimate is in policy', () => {
  const eco = { ...offer, total_amount: '300', slices: [{ ...offer.slices[0], segments: [{ ...offer.slices[0].segments[0], passengers: [{ cabin_class: 'economy' }] }] }] };
  const s = offerSummary(eco, { flight_hours: 7.5, est_transport: 400, currency: 'GBP' }, policy);
  assert.equal(s.in_policy, true);
  assert.equal(s.can_hold, true);
  assert.deepEqual(s.slices[0].flights, ['ZZ101']);
});
ok('a different currency asks for a check rather than comparing', () => {
  assert.equal(policyFlags({ ...offer, total_currency: 'USD' }, { flight_hours: 2, est_transport: 400, currency: 'GBP' }, null)[0].code, 'currency');
});
ok('builds an instant order paid from balance, and a hold without payment', () => {
  const pax = { title: 'ms', given_name: 'Amelia', family_name: 'Earhart', gender: 'f' as const, born_on: '1987-07-24', email: 'a@example.com', phone_number: '+442080160509' };
  const inst = orderBody(offer, pax, 'instant');
  assert.equal(inst.data.passengers[0].id, 'pas_0000AJyeTHz7LmBoXMg7Sw');
  assert.deepEqual((inst.data as any).payments, [{ type: 'balance', currency: 'GBP', amount: '450.20' }]);
  assert.equal('payments' in orderBody(offer, pax, 'hold').data, false);
});
ok('reads an order', () => {
  const o = orderFacts({ id: 'ord_00009hthhsUZ8W4LxQgkjo', booking_reference: 'RZPNX8', total_amount: '450.20', total_currency: 'GBP', owner: { name: 'Duffel Airways' },
    documents: [{ type: 'electronic_ticket', unique_identifier: '1234567890123' }], payment_status: { payment_required_by: null } });
  assert.equal(o.booking_ref, 'RZPNX8');
  assert.equal(o.amount, 450.2);
  assert.equal(o.documents[0].unique_identifier, '1234567890123');
});
ok('a hotel over the nightly cap is flagged', () => {
  const s = staySummary({ id: 'srr_1', cheapest_rate_total_amount: '900', cheapest_rate_currency: 'EUR',
    accommodation: { name: 'Hotel One', rating: 4, location: { address: { line_one: '1 Rue', city_name: 'Paris' } } } }, 250, 3);
  assert.equal(s.nightly, 300);
  assert.equal(s.over_cap, true);
  assert.equal(s.address, '1 Rue, Paris');
});
