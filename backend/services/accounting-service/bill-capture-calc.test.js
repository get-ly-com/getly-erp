// Tests for the bill-capture confirm helpers (pure functions): mapping capture fields onto a bill row,
// and the preconditions that refuse to confirm an already-handled or duplicate-flagged capture.
const test = require('node:test');
const assert = require('node:assert/strict');
const { mapCaptureLine, buildBillRowFromCapture, checkConfirmPreconditions } = require('./bill-capture-calc');

const TENANT = '11111111-1111-1111-1111-111111111111';
const VENDOR = '22222222-2222-2222-2222-222222222222';
const ACCOUNT = '33333333-3333-3333-3333-333333333333';
const ITEM = '44444444-4444-4444-4444-444444444444';

const capture = (overrides = {}) => ({
  id: 'cap-1',
  status: 'extracted',
  vendor_id: VENDOR,
  file_name: 'invoice.pdf',
  duplicate: null,
  fields: {
    bill_number: 'INV-42',
    bill_date: '2026-12-01',
    due_date: '2026-12-31',
    currency: 'usd',
    lines: [{ account_id: ACCOUNT, amount: 100, description: 'Stuff' }],
  },
  ...overrides,
});

// ---------- mapCaptureLine ----------

test('mapCaptureLine accepts a normal expense line', () => {
  const line = mapCaptureLine({ account_id: ACCOUNT, amount: '50.5', description: 'Rent' }, 0);
  assert.equal(line.account_id, ACCOUNT);
  assert.equal(line.amount, 50.5);
  assert.equal(line.description, 'Rent');
});

test('mapCaptureLine accepts a stock line with an item and whole quantity', () => {
  const line = mapCaptureLine({ item_id: ITEM, quantity: 3, amount: 30 }, 0);
  assert.equal(line.item_id, ITEM);
  assert.equal(line.quantity, 3);
});

test('mapCaptureLine rejects a line with no account and no item', () => {
  assert.throws(() => mapCaptureLine({ amount: 10 }, 2), /Line 3 needs an account/);
});

test('mapCaptureLine rejects a zero or missing amount', () => {
  assert.throws(() => mapCaptureLine({ account_id: ACCOUNT, amount: 0 }, 0), /Line 1 needs an account/);
});

test('mapCaptureLine rejects a stock line with a fractional quantity', () => {
  assert.throws(() => mapCaptureLine({ item_id: ITEM, quantity: 1.5, amount: 10 }, 0), /whole quantity/);
});

// ---------- buildBillRowFromCapture ----------

test('buildBillRowFromCapture maps fields and lines onto a bills row', () => {
  const row = buildBillRowFromCapture(TENANT, capture());
  assert.equal(row.tenant_id, TENANT);
  assert.equal(row.vendor_id, VENDOR);
  assert.equal(row.vendor_ref, 'INV-42');
  assert.equal(row.bill_date, '2026-12-01');
  assert.equal(row.due_date, '2026-12-31');
  assert.equal(row.currency, 'USD');
  assert.equal(row.exchange_rate, 1);
  assert.equal(row.line_items.length, 1);
  assert.match(row.notes, /invoice\.pdf/);
});

test('buildBillRowFromCapture lets the caller override the vendor the matcher picked', () => {
  const otherVendor = '55555555-5555-5555-5555-555555555555';
  const row = buildBillRowFromCapture(TENANT, capture({ vendor_id: null }), { vendor_id: otherVendor });
  assert.equal(row.vendor_id, otherVendor);
});

test('buildBillRowFromCapture refuses a capture with no vendor matched', () => {
  assert.throws(() => buildBillRowFromCapture(TENANT, capture({ vendor_id: null })), /vendor/);
});

test('buildBillRowFromCapture refuses a capture with no lines', () => {
  assert.throws(
    () => buildBillRowFromCapture(TENANT, capture({ fields: { ...capture().fields, lines: [] } })),
    /no lines/,
  );
});

test('buildBillRowFromCapture drops an unparsable bill_date rather than sending a bad value', () => {
  const row = buildBillRowFromCapture(TENANT, capture({ fields: { ...capture().fields, bill_date: 'soon' } }));
  assert.equal(row.bill_date, undefined);
});

// ---------- checkConfirmPreconditions ----------

test('checkConfirmPreconditions allows a plain extracted capture through', () => {
  assert.doesNotThrow(() => checkConfirmPreconditions(capture()));
});

test('checkConfirmPreconditions refuses a capture that was already confirmed', () => {
  assert.throws(() => checkConfirmPreconditions(capture({ status: 'created' })), /already been confirmed/);
});

test('checkConfirmPreconditions refuses a rejected capture', () => {
  assert.throws(() => checkConfirmPreconditions(capture({ status: 'rejected' })), /rejected/);
});

test('checkConfirmPreconditions refuses a duplicate-flagged capture unless overridden', () => {
  const dup = capture({ duplicate: { reason: 'Same number already exists' } });
  assert.throws(() => checkConfirmPreconditions(dup), /Same number already exists/);
  try {
    checkConfirmPreconditions(dup);
    assert.fail('expected checkConfirmPreconditions to throw');
  } catch (err) {
    assert.equal(err.status, 409);
  }
});

test('checkConfirmPreconditions lets a duplicate through when override is set', () => {
  const dup = capture({ duplicate: { reason: 'Same number already exists' } });
  assert.doesNotThrow(() => checkConfirmPreconditions(dup, { override: true }));
});

test('checkConfirmPreconditions raises 404 for a missing capture', () => {
  try {
    checkConfirmPreconditions(null);
    assert.fail('expected checkConfirmPreconditions to throw');
  } catch (err) {
    assert.equal(err.status, 404);
  }
});
