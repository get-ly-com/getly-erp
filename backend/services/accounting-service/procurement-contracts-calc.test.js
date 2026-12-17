const test = require('node:test');
const assert = require('node:assert/strict');
const {
  parseAsOf,
  renewalStatus,
  partitionRenewals,
  validatePurchaseContract,
} = require('./procurement-contracts-calc');

const TODAY = '2026-06-15';

function contract(overrides) {
  return {
    id: 'c1',
    title: 'Steel supply agreement',
    end_date: '2026-07-01',
    notice_days: 30,
    auto_renews: false,
    status: 'active',
    ...overrides,
  };
}

// ---- parseAsOf ----

test('parseAsOf falls back to today when nothing is given', () => {
  assert.equal(parseAsOf(undefined, TODAY), TODAY);
  assert.equal(parseAsOf('', TODAY), TODAY);
});

test('parseAsOf rejects a malformed date', () => {
  assert.throws(() => parseAsOf('15/06/2026', TODAY), /as_of must be YYYY-MM-DD/);
});

// ---- renewalStatus ----

test('a contract already marked ended stays ended with no days_left', () => {
  const result = renewalStatus(contract({ status: 'ended' }), TODAY);
  assert.deepEqual(result, { flag: 'ended', days_left: null });
});

test('a contract well outside its notice window is active', () => {
  const result = renewalStatus(contract({ end_date: '2026-12-01' }), TODAY);
  assert.equal(result.flag, 'active');
  assert.equal(result.days_left, 169);
});

test('a contract exactly notice_days from its end date is ending_soon (boundary)', () => {
  // end_date - TODAY = 16 days, notice_days = 16 -> boundary is inclusive
  const result = renewalStatus(contract({ end_date: '2026-07-01', notice_days: 16 }), TODAY);
  assert.equal(result.flag, 'ending_soon');
  assert.equal(result.days_left, 16);
});

test('a contract one day outside its notice window is still active, not ending_soon', () => {
  const result = renewalStatus(contract({ end_date: '2026-07-02', notice_days: 16 }), TODAY);
  assert.equal(result.flag, 'active');
  assert.equal(result.days_left, 17);
});

test('a non-auto-renewing contract past its end date is ended', () => {
  const result = renewalStatus(contract({ end_date: '2026-06-01', auto_renews: false }), TODAY);
  assert.equal(result.flag, 'ended');
  assert.equal(result.days_left, -14);
});

test('an auto-renewing contract past its end date has a missed notice window, not ended', () => {
  const result = renewalStatus(contract({ end_date: '2026-06-01', auto_renews: true }), TODAY);
  assert.equal(result.flag, 'notice_missed');
  assert.equal(result.days_left, -14);
});

test('an auto-renewing contract exactly on its end date is still ending_soon, not notice_missed', () => {
  const result = renewalStatus(contract({ end_date: TODAY, auto_renews: true, notice_days: 30 }), TODAY);
  assert.equal(result.flag, 'ending_soon');
  assert.equal(result.days_left, 0);
});

test('missing notice_days falls back to the 30-day default', () => {
  const result = renewalStatus(contract({ end_date: '2026-07-15', notice_days: undefined }), TODAY);
  assert.equal(result.flag, 'ending_soon');
  assert.equal(result.days_left, 30);
});

// ---- partitionRenewals ----

test('partitionRenewals buckets contracts by urgency and sorts each bucket soonest-first', () => {
  const rows = [
    contract({ id: 'active-far', end_date: '2026-12-01' }),
    contract({ id: 'soon-near', end_date: '2026-06-20', notice_days: 30 }),
    contract({ id: 'soon-far', end_date: '2026-06-28', notice_days: 30 }),
    contract({ id: 'missed', end_date: '2026-06-01', auto_renews: true }),
    contract({ id: 'already-ended', status: 'ended' }),
  ];
  const buckets = partitionRenewals(rows, TODAY);
  assert.deepEqual(buckets.ending_soon.map((r) => r.id), ['soon-near', 'soon-far']);
  assert.deepEqual(buckets.notice_missed.map((r) => r.id), ['missed']);
  assert.deepEqual(buckets.ended.map((r) => r.id), ['already-ended']);
  assert.deepEqual(buckets.active.map((r) => r.id), ['active-far']);
});

test('partitionRenewals annotates every row with its flag and days_left', () => {
  const buckets = partitionRenewals([contract({ end_date: '2026-06-20', notice_days: 30 })], TODAY);
  const [row] = buckets.ending_soon;
  assert.equal(row.flag, 'ending_soon');
  assert.equal(row.days_left, 5);
  assert.equal(row.title, 'Steel supply agreement');
});

test('partitionRenewals handles an empty list', () => {
  const buckets = partitionRenewals([], TODAY);
  assert.deepEqual(buckets, { notice_missed: [], ending_soon: [], ended: [], active: [] });
});

// ---- validatePurchaseContract ----

test('validatePurchaseContract accepts a minimal valid payload and fills in defaults', () => {
  const result = validatePurchaseContract({ title: 'Cement supply', start_date: '2026-01-01', end_date: '2026-12-31' });
  assert.equal(result.title, 'Cement supply');
  assert.equal(result.notice_days, 30);
  assert.equal(result.auto_renews, false);
  assert.equal(result.value_cap, null);
  assert.equal(result.reference, null);
  assert.equal(result.terms, null);
});

test('validatePurchaseContract rejects a missing title', () => {
  assert.throws(() => validatePurchaseContract({ title: '  ', start_date: '2026-01-01', end_date: '2026-12-31' }), /title is required/);
});

test('validatePurchaseContract rejects a title over 200 characters', () => {
  const title = 'x'.repeat(201);
  assert.throws(() => validatePurchaseContract({ title, start_date: '2026-01-01', end_date: '2026-12-31' }), /200 characters or fewer/);
});

test('validatePurchaseContract rejects end_date before start_date', () => {
  assert.throws(
    () => validatePurchaseContract({ title: 'Cement supply', start_date: '2026-12-31', end_date: '2026-01-01' }),
    /end_date must be on or after start_date/,
  );
});

test('validatePurchaseContract rejects a malformed date', () => {
  assert.throws(
    () => validatePurchaseContract({ title: 'Cement supply', start_date: '2026/01/01', end_date: '2026-12-31' }),
    /start_date must be YYYY-MM-DD/,
  );
});

test('validatePurchaseContract rejects notice_days outside 0-365', () => {
  assert.throws(
    () => validatePurchaseContract({ title: 'Cement supply', start_date: '2026-01-01', end_date: '2026-12-31', notice_days: 400 }),
    /notice_days must be a whole number from 0 to 365/,
  );
});

test('validatePurchaseContract accepts notice_days of 0', () => {
  const result = validatePurchaseContract({
    title: 'Cement supply', start_date: '2026-01-01', end_date: '2026-12-31', notice_days: 0,
  });
  assert.equal(result.notice_days, 0);
});

test('validatePurchaseContract rejects a zero or negative value_cap', () => {
  assert.throws(
    () => validatePurchaseContract({ title: 'Cement supply', start_date: '2026-01-01', end_date: '2026-12-31', value_cap: 0 }),
    /value_cap must be a positive number/,
  );
});

test('validatePurchaseContract rejects terms over 4000 characters', () => {
  const terms = 'x'.repeat(4001);
  assert.throws(
    () => validatePurchaseContract({ title: 'Cement supply', start_date: '2026-01-01', end_date: '2026-12-31', terms }),
    /terms must be 4000 characters or fewer/,
  );
});

test('validatePurchaseContract keeps auto_renews true and a given value_cap', () => {
  const result = validatePurchaseContract({
    title: 'Cement supply', start_date: '2026-01-01', end_date: '2026-12-31', auto_renews: true, value_cap: '50000',
  });
  assert.equal(result.auto_renews, true);
  assert.equal(result.value_cap, 50000);
});
