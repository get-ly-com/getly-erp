// node --import ./tests/_alias.mjs tests/courier-carriers.test.mts  (Node 22.6+ strips the types)
// Courier connection framework (migration 897): the built-in test courier, the Shippo adapter against a
// stubbed fetch shaped like Shippo's API reference, the address and parcel helpers, and the API routes.
import assert from 'node:assert/strict';
import { CarrierError, carrierFor, cleanAddress, guessAddress, parcelsFromCartons } from '../lib/carriers/index.ts';
import { TEST_TRACKING, testCourier, testLabelPdf, testLabelZpl, testRates, testTracking } from '../lib/carriers/testCourier.ts';
import { carrierToken, shippoCarrier, shippoParcels, shippoRate, shippoTrack, shippoWebhook } from '../lib/carriers/shippo.ts';

const tests: [string, () => unknown][] = [];
const test = (name: string, fn: () => unknown) => tests.push([name, fn]);

const from = { name: 'QA Warehouse', street1: '1 Test Street', city: 'London', zip: 'E1 6AN', country: 'GB' };
const to = { name: 'Ann Buyer', street1: '2 Road', city: 'Leeds', zip: 'LS1 1AA', country: 'GB' };
const ctx = { secret: null, mode: 'test' as const, origin: 'https://api.get-ly.com', labelFormat: 'PDF' as const };

// --- test courier ---------------------------------------------------------------------------------
test('registry finds both providers and refuses others', () => {
  assert.equal(carrierFor('test_courier').code, 'test_courier');
  assert.equal(carrierFor('shippo').needsSecret, true);
  assert.throws(() => carrierFor('fedex_direct'), CarrierError);
});
test('test courier rates come from the weight, cheapest economy', () => {
  const rates = testRates({ from, to, parcels: [{ weight_kg: 2 }], currency: 'GBP' });
  assert.equal(rates.length, 3);
  assert.deepEqual(rates.map((r) => r.service), ['Economy', 'Standard', 'Next day']);
  assert.equal(rates[1].amount, 5.9); // 3.50 + 1.20 x 2
  assert.equal(rates[1].currency, 'GBP');
  assert.match(rates[0].id, /^trate_economy_\d+_GBP_5$/);
});
test('test courier needs a weight', () => assert.throws(() => testRates({ from, to, parcels: [{ weight_kg: 0 }] }), /Weigh/));
test('test courier label: TEST tracking, our PDF link, price from the rate id', async () => {
  const rate = testRates({ from, to, parcels: [{ weight_kg: 1 }], currency: 'USD' })[2];
  const label = await testCourier.createLabel(ctx, { from, to, parcels: [{ weight_kg: 1 }], rateId: rate.id });
  assert.match(label.tracking_number, TEST_TRACKING);
  assert.equal(label.amount, rate.amount);
  assert.equal(label.service, 'Next day');
  assert.equal(label.label_url, `https://api.get-ly.com/api/inventory/courier-label?n=${label.tracking_number}&s=next_day`);
  const zpl = await testCourier.createLabel({ ...ctx, labelFormat: 'ZPLII' }, { from, to, parcels: [{ weight_kg: 1 }], rateId: rate.id });
  assert.ok(zpl.label_url.endsWith('&f=zpl'));
});
test('test courier refuses a made-up rate', async () => {
  await assert.rejects(testCourier.createLabel(ctx, { from, to, parcels: [], rateId: 'trate_express_1_USD_1' }), /expired/);
});
test('test courier tracking moves on with time', () => {
  const made = '2026-11-20T10:00:00Z';
  const at = (min: number) => testTracking(made, new Date(Date.parse(made) + min * 60000));
  assert.equal(at(1).status, 'pre_transit');
  assert.equal(at(10).status, 'in_transit');
  assert.equal(at(45).status, 'out_for_delivery');
  const done = at(90);
  assert.equal(done.status, 'delivered');
  assert.equal(done.events.length, 4);
  assert.equal(done.events[0].status, 'delivered');
  assert.equal(testTracking('not a date').status, 'unknown');
});
test('test courier cancel checks the tracking number', async () => {
  assert.deepEqual(await testCourier.cancelLabel(ctx, { id: 'x', tracking_number: 'TEST123456789012', carrier: 'Test courier', created_at: '' }), { detail: 'Cancelled with the test courier' });
  await assert.rejects(testCourier.cancelLabel(ctx, { id: 'x', tracking_number: '1Z999', carrier: 'UPS', created_at: '' }), CarrierError);
});
test('test label PDF is well formed (xref offsets point at each object)', () => {
  const pdf = testLabelPdf(['TEST LABEL', 'Tracking (TEST1)']).toString('latin1');
  assert.ok(pdf.startsWith('%PDF-1.4') && pdf.trimEnd().endsWith('%%EOF'));
  const xrefAt = Number(/startxref\n(\d+)/.exec(pdf)![1]);
  assert.ok(pdf.slice(xrefAt).startsWith('xref'));
  const offsets = [...pdf.slice(xrefAt).matchAll(/(\d{10}) 00000 n/g)].map((m) => Number(m[1]));
  assert.equal(offsets.length, 5);
  offsets.forEach((o, i) => assert.ok(pdf.slice(o).startsWith(`${i + 1} 0 obj`), `object ${i + 1}`));
  assert.ok(pdf.includes('(Tracking \\(TEST1\\)) Tj'));
  assert.match(testLabelZpl('TEST123456789012', 'Standard'), /^\^XA.*\^FDTEST123456789012\^FS\^XZ\n$/);
});

// --- helpers ----------------------------------------------------------------------------------------
test('guesses a structured address from free text', () => {
  const a = guessAddress({ name: 'Ann Buyer', text: 'Ann Buyer\n2 Road\nFlat 3\nLeeds LS1 1AA\nUnited Kingdom' });
  assert.deepEqual({ street1: a.street1, street2: a.street2, city: a.city, zip: a.zip, country: a.country }, { street1: '2 Road', street2: 'Flat 3', city: 'Leeds', zip: 'LS1 1AA', country: 'GB' });
  const us = guessAddress({ name: 'Bo', text: '9 Main St, Springfield, 62704, USA' });
  assert.equal(us.zip, '62704'); assert.equal(us.city, 'Springfield'); assert.equal(us.country, 'US');
  assert.equal(guessAddress({ street1: '5 Shop Row', city: 'Lahore', country: 'Pakistan' }).country, 'PK');
});
test('cleanAddress checks the required lines and the country code', () => {
  assert.equal(cleanAddress({ ...to, country: 'gb' }).country, 'GB');
  assert.throws(() => cleanAddress({ ...to, street1: '' }), /street/);
  assert.throws(() => cleanAddress({ ...to, country: 'Narnia' }), /2-letter/);
  assert.throws(() => cleanAddress({ ...to, email: 'nope' }), /email/);
});
test('parcels come from packed cartons', () => {
  assert.deepEqual(parcelsFromCartons([{ weight_kg: '2.5', length_cm: '30', width_cm: 20, height_cm: null }]), [{ weight_kg: 2.5, length_cm: 30, width_cm: 20, height_cm: null }]);
  assert.throws(() => parcelsFromCartons([]), /cartons/);
  assert.throws(() => parcelsFromCartons([{ weight_kg: 0 }]), /Weigh/);
});

// --- Shippo adapter (stubbed fetch) ---------------------------------------------------------------
test('Shippo parcels need a size; carrier names become tracking codes', () => {
  assert.throws(() => shippoParcels([{ weight_kg: 1 }]), /size/);
  assert.deepEqual(shippoParcels([{ weight_kg: 1.5, length_cm: 30, width_cm: 20, height_cm: 10 }]), [{ length: '30', width: '20', height: '10', distance_unit: 'cm', weight: '1.5', mass_unit: 'kg' }]);
  assert.equal(carrierToken('DHL Express'), 'dhl_express');
  assert.equal(carrierToken('USPS'), 'usps');
});
test('Shippo rate and tracking mapping', () => {
  const r = shippoRate({ object_id: 'a'.repeat(32), provider: 'USPS', servicelevel: { name: 'Priority Mail', token: 'usps_priority' }, amount: '8.25', currency: 'usd', estimated_days: 2, shipment: 'b'.repeat(32) });
  assert.deepEqual(r, { id: 'a'.repeat(32), carrier: 'USPS', service: 'Priority Mail', amount: 8.25, currency: 'USD', est_days: 2, carrier_token: 'usps', shipment_id: 'b'.repeat(32) });
  const t = shippoTrack({
    tracking_status: { status: 'TRANSIT', status_details: 'Out for delivery today', substatus: { code: 'out_for_delivery' }, status_date: '2026-11-20T09:00:00Z', location: { city: 'Austin', state: 'TX', country: 'US' } },
    tracking_history: [{ status: 'PRE_TRANSIT', status_date: '2026-11-19T09:00:00Z' }, { status: 'TRANSIT', status_date: '2026-11-19T18:00:00Z' }]
  });
  assert.equal(t.status, 'out_for_delivery');
  assert.equal(t.location, 'Austin, TX, US');
  assert.deepEqual(t.events.map((e) => e.status), ['in_transit', 'pre_transit']);
  assert.equal(shippoTrack({ tracking_status: { status: 'WEIRD' } }).status, 'unknown');
});
test('Shippo webhook: only track_updated with a sane tracking number', () => {
  assert.deepEqual(shippoWebhook({ event: 'track_updated', test: true, data: { carrier: 'usps', tracking_number: 'SHIPPO_TRANSIT' } }), { tracking_number: 'SHIPPO_TRANSIT', carrier: 'usps', test: true });
  assert.equal(shippoWebhook({ event: 'transaction_created', data: {} }), null);
  assert.equal(shippoWebhook({ event: 'track_updated', data: { tracking_number: '<script>' } }), null);
});
test('Shippo refuses live or missing tokens before any network call', async () => {
  const real = globalThis.fetch;
  let called = false;
  globalThis.fetch = (async () => { called = true; return new Response('{}'); }) as typeof fetch;
  try {
    await assert.rejects(shippoCarrier.rates({ ...ctx, secret: 'shippo_live_abc' }, { from, to, parcels: [{ weight_kg: 1, length_cm: 1, width_cm: 1, height_cm: 1 }] }), /test tokens/);
    await assert.rejects(shippoCarrier.rates({ ...ctx, secret: null }, { from, to, parcels: [{ weight_kg: 1, length_cm: 1, width_cm: 1, height_cm: 1 }] }), /test tokens/);
    assert.equal(called, false);
  } finally { globalThis.fetch = real; }
});
test('Shippo rates, label, refund and track against a stubbed API', async () => {
  const real = globalThis.fetch;
  const calls: { method: string; url: string; auth: string; body: any }[] = [];
  const rateId = 'c'.repeat(32);
  globalThis.fetch = (async (url: any, init: any) => {
    const body = init?.body ? JSON.parse(init.body) : null;
    calls.push({ method: init?.method || 'GET', url: String(url), auth: init?.headers?.Authorization, body });
    const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } });
    const path = new URL(String(url)).pathname;
    if (path === '/shipments/') return json({ object_id: 's'.repeat(32), rates: [
      { object_id: 'd'.repeat(32), provider: 'UPS', servicelevel: { name: 'Ground' }, amount: '12.10', currency: 'USD', estimated_days: 3 },
      { object_id: rateId, provider: 'USPS', servicelevel: { name: 'Priority Mail' }, amount: '8.25', currency: 'USD', estimated_days: 2, shipment: 's'.repeat(32) }] });
    if (path === `/rates/${rateId}`) return json({ object_id: rateId, provider: 'USPS', servicelevel: { name: 'Priority Mail' }, amount: '8.25', currency: 'USD', estimated_days: 2, shipment: 's'.repeat(32) });
    if (path === '/transactions/') return json({ object_id: 't'.repeat(32), status: 'SUCCESS', tracking_number: '9400100000000000000000', tracking_url_provider: 'https://tools.usps.com/go/TrackConfirmAction?tLabels=94001', label_url: 'https://shippo-delivery.s3.amazonaws.com/label.pdf' });
    if (path === '/refunds/') return json({ object_id: 'r'.repeat(32), status: 'QUEUED' });
    if (path.startsWith('/tracks/usps/')) return json({ tracking_status: { status: 'DELIVERED', status_details: 'Delivered, front door', status_date: '2026-11-21T10:00:00Z' }, tracking_history: [] });
    return json({ detail: 'Not found' }, 404);
  }) as typeof fetch;
  try {
    const sctx = { ...ctx, secret: 'shippo_test_0123456789abcdef' };
    const parcels = [{ weight_kg: 1.2, length_cm: 30, width_cm: 20, height_cm: 10 }];
    const rates = await shippoCarrier.rates(sctx, { from, to, parcels });
    assert.equal(rates[0].id, rateId, 'cheapest first');
    assert.equal(calls[0].auth, 'ShippoToken shippo_test_0123456789abcdef');
    assert.equal(calls[0].body.async, false);
    assert.equal(calls[0].body.address_to.zip, 'LS1 1AA');
    const label = await shippoCarrier.createLabel(sctx, { from, to, parcels, rateId });
    assert.equal(label.tracking_number, '9400100000000000000000');
    assert.equal(label.carrier, 'USPS');
    assert.equal(label.amount, 8.25);
    assert.equal(label.carrier_token, 'usps');
    assert.equal(calls.find((c) => c.url.endsWith('/transactions/'))!.body.label_file_type, 'PDF');
    const refund = await shippoCarrier.cancelLabel(sctx, { id: 'l', tracking_number: label.tracking_number, carrier: 'USPS', provider_label_id: label.provider_label_id, created_at: '' });
    assert.equal(refund.detail, 'Refund queued with Shippo');
    const tracked = await shippoCarrier.track(sctx, { id: 'l', tracking_number: label.tracking_number, carrier: 'USPS', carrier_token: 'usps', created_at: '' });
    assert.equal(tracked.status, 'delivered');
    await assert.rejects(shippoCarrier.createLabel(sctx, { from, to, parcels, rateId: 'bad id!' }), /Choose a rate/);
  } finally { globalThis.fetch = real; }
});

// --- API routes (fake request and response) ---------------------------------------------------------
type Out = { status: number; body: any; headers: Record<string, string> };
const fakeRes = () => {
  const out: Out = { status: 200, body: null, headers: {} };
  const res: any = {
    setHeader: (k: string, v: string) => { out.headers[k.toLowerCase()] = v; return res; },
    status: (s: number) => { out.status = s; return res; },
    json: (b: unknown) => { out.body = b; return res; },
    send: (b: unknown) => { out.body = b; return res; }
  };
  return { res, out };
};
const fakeReq = (over: Record<string, unknown>) => ({ method: 'POST', headers: {}, query: {}, body: {}, cookies: {}, ...over }) as any;

test('label route serves a TEST PDF and ZPL, refuses anything else', async () => {
  const { default: label } = await import('../pages/api/inventory/courier-label.ts');
  let r = fakeRes(); label(fakeReq({ method: 'GET', query: { n: 'TEST123456789012', s: 'standard' } }), r.res);
  assert.equal(r.out.status, 200); assert.equal(r.out.headers['content-type'], 'application/pdf'); assert.ok(Buffer.isBuffer(r.out.body));
  r = fakeRes(); label(fakeReq({ method: 'GET', query: { n: 'TEST123456789012', s: 'economy', f: 'zpl' } }), r.res);
  assert.match(String(r.out.body), /\^XA/);
  r = fakeRes(); label(fakeReq({ method: 'GET', query: { n: '1Z999AA10123456784', s: 'standard' } }), r.res);
  assert.equal(r.out.status, 404);
});
test('courier route needs a sign-in, poll route needs the server key, webhook needs the hook token', async () => {
  process.env.EINVOICE_SERVER_KEY = 'k'.repeat(40);
  const { default: courier } = await import('../pages/api/inventory/courier.ts');
  const { default: poll } = await import('../pages/api/inventory/courier-poll.ts');
  const { default: hook } = await import('../pages/api/inventory/courier-webhook.ts');
  let r = fakeRes(); await courier(fakeReq({ body: { action: 'rates' } }), r.res);
  assert.equal(r.out.status, 401);
  r = fakeRes(); await courier(fakeReq({ method: 'GET' }), r.res);
  assert.equal(r.out.status, 405);
  r = fakeRes(); await poll(fakeReq({ headers: { 'x-einvoice-key': 'wrong' } }), r.res);
  assert.equal(r.out.status, 403);
  r = fakeRes(); await hook(fakeReq({ query: { h: 'short' }, body: { event: 'track_updated', data: { tracking_number: 'SHIPPO_TRANSIT' } } }), r.res);
  assert.equal(r.out.status, 401);
  r = fakeRes(); await hook(fakeReq({ query: { h: 'a'.repeat(48) }, body: { event: 'transaction_created' } }), r.res);
  assert.deepEqual([r.out.status, r.out.body], [200, { ignored: true }]);
});

let failed = 0;
for (const [name, fn] of tests) {
  try { await fn(); console.log('ok -', name); } catch (err) { failed += 1; console.error('not ok -', name, '\n', err); }
}
if (failed) { console.error(`${failed} failed`); process.exit(1); }
console.log(`${tests.length} passed`);
