const test = require('node:test');
const assert = require('node:assert/strict');
const { METHODS, validMarkupRange, impliedMarkupPct, checkMarkup, runCheckBatch } = require('./transfer-pricing-calc');

// ---------- METHODS ----------

test('METHODS lists the four arm\'s-length methods this module supports', () => {
  assert.deepEqual(METHODS, ['cup', 'cost_plus', 'resale_minus', 'markup_pct']);
});

// ---------- validMarkupRange ----------

test('validMarkupRange accepts a normal positive range', () => {
  assert.equal(validMarkupRange(5, 15), true);
});

test('validMarkupRange accepts a negative minimum (a resale-minus discount)', () => {
  assert.equal(validMarkupRange(-10, 5), true);
});

test('validMarkupRange rejects a range where max is not greater than min', () => {
  assert.equal(validMarkupRange(10, 10), false);
  assert.equal(validMarkupRange(15, 5), false);
});

test('validMarkupRange rejects non-finite bounds', () => {
  assert.equal(validMarkupRange(NaN, 5), false);
  assert.equal(validMarkupRange(5, Infinity), false);
  assert.equal(validMarkupRange(undefined, 5), false);
});

// ---------- impliedMarkupPct ----------

test('impliedMarkupPct computes the percentage the invoice sits above cost', () => {
  assert.equal(impliedMarkupPct(1100, 1000), 10);
  assert.equal(impliedMarkupPct(950, 1000), -5);
  assert.equal(impliedMarkupPct(1000, 1000), 0);
});

test('impliedMarkupPct rounds to two decimal places', () => {
  assert.equal(impliedMarkupPct(1033.33, 1000), 3.33);
});

test('impliedMarkupPct returns null for a zero or negative cost basis', () => {
  assert.equal(impliedMarkupPct(1000, 0), null);
  assert.equal(impliedMarkupPct(1000, -500), null);
});

test('impliedMarkupPct returns null for a non-numeric input', () => {
  assert.equal(impliedMarkupPct('abc', 1000), null);
  assert.equal(impliedMarkupPct(1000, undefined), null);
});

// ---------- checkMarkup ----------

test('checkMarkup marks a markup inside the approved range as in range, not flagged', () => {
  const policy = { approvedMarkupMin: 5, approvedMarkupMax: 15 };
  const result = checkMarkup(10, policy);
  assert.equal(result.inRange, true);
  assert.equal(result.flagged, false);
  assert.equal(result.markupPct, 10);
});

test('checkMarkup flags a markup above the approved range', () => {
  const policy = { approvedMarkupMin: 5, approvedMarkupMax: 15 };
  const result = checkMarkup(20, policy);
  assert.equal(result.inRange, false);
  assert.equal(result.flagged, true);
});

test('checkMarkup flags a markup below the approved range', () => {
  const policy = { approvedMarkupMin: 5, approvedMarkupMax: 15 };
  const result = checkMarkup(0, policy);
  assert.equal(result.inRange, false);
  assert.equal(result.flagged, true);
});

test('checkMarkup treats the range bounds themselves as in range', () => {
  const policy = { approvedMarkupMin: 5, approvedMarkupMax: 15 };
  assert.equal(checkMarkup(5, policy).inRange, true);
  assert.equal(checkMarkup(15, policy).inRange, true);
});

test('checkMarkup flags a null markup (no usable cost basis) rather than silently passing it', () => {
  const policy = { approvedMarkupMin: 5, approvedMarkupMax: 15 };
  const result = checkMarkup(null, policy);
  assert.equal(result.flagged, true);
  assert.equal(result.markupPct, null);
});

// ---------- runCheckBatch ----------

const policy = (overrides = {}) => ({
  id: 'p1', fromTenant: 't1', toTenant: 't2', approvedMarkupMin: 5, approvedMarkupMax: 15, ...overrides,
});

const entry = (overrides = {}) => ({
  intercompanyInvoiceId: 'ic1', fromTenant: 't1', toTenant: 't2', invoiceAmount: 1100, costBasis: 1000, ...overrides,
});

test('runCheckBatch matches an entry to the policy for its exact tenant pair', () => {
  const summary = runCheckBatch([entry()], [policy()]);
  assert.equal(summary.checked, 1);
  assert.equal(summary.flagged, 0);
  assert.equal(summary.results[0].policyId, 'p1');
  assert.equal(summary.results[0].markupPct, 10);
  assert.equal(summary.results[0].inRange, true);
});

test('runCheckBatch flags an entry priced outside its pair\'s range', () => {
  const summary = runCheckBatch([entry({ invoiceAmount: 1300 })], [policy()]);
  assert.equal(summary.flagged, 1);
  assert.equal(summary.results[0].flagged, true);
});

test('runCheckBatch reports an entry with no matching policy as unpoliced, not silently skipped', () => {
  const summary = runCheckBatch([entry({ fromTenant: 't3', toTenant: 't4' })], [policy()]);
  assert.equal(summary.checked, 0);
  assert.equal(summary.unpoliced, 1);
  assert.equal(summary.unpolicedEntries[0].intercompanyInvoiceId, 'ic1');
});

test('runCheckBatch never matches the reverse direction of a pair to the wrong policy', () => {
  const reversePolicy = policy({ id: 'p2', fromTenant: 't2', toTenant: 't1', approvedMarkupMin: 0, approvedMarkupMax: 1 });
  const summary = runCheckBatch([entry()], [reversePolicy]);
  assert.equal(summary.checked, 0);
  assert.equal(summary.unpoliced, 1);
});

test('runCheckBatch handles a mixed batch across several pairs independently', () => {
  const entries = [
    entry({ intercompanyInvoiceId: 'ic1', invoiceAmount: 1100, costBasis: 1000 }),
    entry({ intercompanyInvoiceId: 'ic2', invoiceAmount: 1400, costBasis: 1000 }),
    entry({ intercompanyInvoiceId: 'ic3', fromTenant: 't5', toTenant: 't6' }),
  ];
  const summary = runCheckBatch(entries, [policy()]);
  assert.equal(summary.checked, 2);
  assert.equal(summary.flagged, 1);
  assert.equal(summary.unpoliced, 1);
});

test('runCheckBatch returns zeroed totals for an empty batch', () => {
  const summary = runCheckBatch([], []);
  assert.equal(summary.checked, 0);
  assert.equal(summary.flagged, 0);
  assert.equal(summary.unpoliced, 0);
  assert.deepEqual(summary.results, []);
});
