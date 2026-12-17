const test = require('node:test');
const assert = require('node:assert/strict');
const {
  scoreBankChangeProximity,
  scoreNearThreshold,
  scoreNewVendorLargeFirst,
  scoreSplitInvoices,
  scoreSequentialOrRoundNumbers,
  scanBills,
  addressesMatch,
  cleanBill,
} = require('./ap-fraud-calc');

const bill = (overrides = {}) => ({
  id: 'b1', vendorId: 'v1', vendorName: 'Acme', invoiceNumber: '1001', amount: 1000, date: '2026-06-10', ...overrides,
});

// ---------- cleanBill ----------

test('cleanBill drops rows missing id, vendor, amount or date', () => {
  assert.equal(cleanBill({ id: 'b1', vendorId: 'v1', amount: 100, date: '2026-01-01' }).id, 'b1');
  assert.equal(cleanBill({ vendorId: 'v1', amount: 100, date: '2026-01-01' }), null);
  assert.equal(cleanBill({ id: 'b1', amount: 100, date: '2026-01-01' }), null);
  assert.equal(cleanBill({ id: 'b1', vendorId: 'v1', amount: 0, date: '2026-01-01' }), null);
  assert.equal(cleanBill({ id: 'b1', vendorId: 'v1', amount: 100, date: 'not-a-date' }), null);
});

// ---------- rule (a): bank change before payment ----------

test('scoreBankChangeProximity flags a bank change shortly before a large bill', () => {
  const changes = [{ vendorId: 'v1', date: '2026-06-05' }];
  const result = scoreBankChangeProximity(bill({ amount: 50000 }), changes, { windowDays: 30, largeAmount: 10000 });
  assert.equal(result.rule, 'bank_change_before_payment');
  assert.ok(result.score >= 70);
});

test('scoreBankChangeProximity ignores a change for a different vendor', () => {
  const changes = [{ vendorId: 'v2', date: '2026-06-05' }];
  assert.equal(scoreBankChangeProximity(bill({ amount: 50000 }), changes, { largeAmount: 10000 }), null);
});

test('scoreBankChangeProximity ignores a change outside the window', () => {
  const changes = [{ vendorId: 'v1', date: '2026-01-01' }];
  assert.equal(scoreBankChangeProximity(bill({ amount: 50000 }), changes, { windowDays: 30, largeAmount: 10000 }), null);
});

test('scoreBankChangeProximity ignores a change after the bill date', () => {
  const changes = [{ vendorId: 'v1', date: '2026-07-01' }];
  assert.equal(scoreBankChangeProximity(bill({ amount: 50000 }), changes, { windowDays: 30, largeAmount: 10000 }), null);
});

test('scoreBankChangeProximity skips bills below the large-amount cutoff', () => {
  const changes = [{ vendorId: 'v1', date: '2026-06-05' }];
  assert.equal(scoreBankChangeProximity(bill({ amount: 500 }), changes, { largeAmount: 10000 }), null);
});

test('scoreBankChangeProximity scores a same-day change higher than a near-window one', () => {
  const sameDay = scoreBankChangeProximity(bill({ amount: 50000, date: '2026-06-10' }), [{ vendorId: 'v1', date: '2026-06-10' }], { windowDays: 30, largeAmount: 10000 });
  const nearEdge = scoreBankChangeProximity(bill({ amount: 50000, date: '2026-06-10' }), [{ vendorId: 'v1', date: '2026-05-12' }], { windowDays: 30, largeAmount: 10000 });
  assert.ok(sameDay.score > nearEdge.score);
});

// ---------- rule (b): near approval threshold ----------

test('scoreNearThreshold flags an amount just under a vendor-specific threshold', () => {
  const thresholds = [{ vendorId: 'v1', minAmount: 1000 }];
  const result = scoreNearThreshold(bill({ amount: 950 }), thresholds, { marginPct: 10 });
  assert.equal(result.rule, 'near_approval_threshold');
});

test('scoreNearThreshold flags an amount just under a global threshold', () => {
  const thresholds = [{ vendorId: null, minAmount: 1000 }];
  const result = scoreNearThreshold(bill({ amount: 999 }), thresholds, { marginPct: 10 });
  assert.ok(result.score > 0);
});

test('scoreNearThreshold does not flag an amount well below the threshold', () => {
  const thresholds = [{ vendorId: 'v1', minAmount: 1000 }];
  assert.equal(scoreNearThreshold(bill({ amount: 200 }), thresholds, { marginPct: 10 }), null);
});

test('scoreNearThreshold does not flag an amount at or above the threshold', () => {
  const thresholds = [{ vendorId: 'v1', minAmount: 1000 }];
  assert.equal(scoreNearThreshold(bill({ amount: 1000 }), thresholds, { marginPct: 10 }), null);
});

test('scoreNearThreshold scores closer-to-threshold amounts higher', () => {
  const thresholds = [{ vendorId: 'v1', minAmount: 1000 }];
  const close = scoreNearThreshold(bill({ amount: 999 }), thresholds, { marginPct: 10 });
  const far = scoreNearThreshold(bill({ amount: 910 }), thresholds, { marginPct: 10 });
  assert.ok(close.score > far.score);
});

// ---------- rule (c): new vendor's first invoice unusually large ----------

test('scoreNewVendorLargeFirst flags a first bill far above the baseline', () => {
  const stats = new Map([['v1', { firstBillDate: '2026-06-10', billCount: 1 }]]);
  const result = scoreNewVendorLargeFirst(bill({ amount: 10000 }), stats, 1000, { multiplier: 3 });
  assert.equal(result.rule, 'new_vendor_large_first');
});

test('scoreNewVendorLargeFirst ignores a vendor with more than one bill', () => {
  const stats = new Map([['v1', { firstBillDate: '2026-06-10', billCount: 2 }]]);
  assert.equal(scoreNewVendorLargeFirst(bill({ amount: 10000 }), stats, 1000, { multiplier: 3 }), null);
});

test('scoreNewVendorLargeFirst ignores a first bill close to the baseline', () => {
  const stats = new Map([['v1', { firstBillDate: '2026-06-10', billCount: 1 }]]);
  assert.equal(scoreNewVendorLargeFirst(bill({ amount: 1500 }), stats, 1000, { multiplier: 3 }), null);
});

// ---------- rule (d): split invoices ----------

test('scoreSplitInvoices flags several under-threshold bills in a short window that sum past it', () => {
  const thresholds = [{ vendorId: 'v1', minAmount: 1000 }];
  const byVendor = new Map([['v1', [
    bill({ id: 'b1', amount: 400, date: '2026-06-10' }),
    bill({ id: 'b2', amount: 400, date: '2026-06-11' }),
    bill({ id: 'b3', amount: 400, date: '2026-06-12' }),
  ]]]);
  const result = scoreSplitInvoices(bill({ id: 'b1', amount: 400, date: '2026-06-10' }), byVendor, thresholds, { windowDays: 3, minCount: 2 });
  assert.equal(result.rule, 'split_invoices');
});

test('scoreSplitInvoices does not flag bills that do not add up past the threshold', () => {
  const thresholds = [{ vendorId: 'v1', minAmount: 1000 }];
  const byVendor = new Map([['v1', [
    bill({ id: 'b1', amount: 100, date: '2026-06-10' }),
    bill({ id: 'b2', amount: 100, date: '2026-06-11' }),
  ]]]);
  assert.equal(scoreSplitInvoices(bill({ id: 'b1', amount: 100, date: '2026-06-10' }), byVendor, thresholds, { windowDays: 3, minCount: 2 }), null);
});

test('scoreSplitInvoices does not flag a bill already at or above the threshold', () => {
  const thresholds = [{ vendorId: 'v1', minAmount: 1000 }];
  const byVendor = new Map([['v1', [bill({ id: 'b1', amount: 1200, date: '2026-06-10' })]]]);
  assert.equal(scoreSplitInvoices(bill({ id: 'b1', amount: 1200, date: '2026-06-10' }), byVendor, thresholds, { windowDays: 3, minCount: 2 }), null);
});

test('scoreSplitInvoices ignores bills outside the time window', () => {
  const thresholds = [{ vendorId: 'v1', minAmount: 1000 }];
  const byVendor = new Map([['v1', [
    bill({ id: 'b1', amount: 400, date: '2026-06-10' }),
    bill({ id: 'b2', amount: 400, date: '2026-07-20' }),
  ]]]);
  assert.equal(scoreSplitInvoices(bill({ id: 'b1', amount: 400, date: '2026-06-10' }), byVendor, thresholds, { windowDays: 3, minCount: 2 }), null);
});

// ---------- rule (e): sequential or round invoice numbers ----------

test('scoreSequentialOrRoundNumbers flags a run of sequential numbers in a short window', () => {
  const byVendor = new Map([['v1', [
    bill({ id: 'b1', invoiceNumber: '101', date: '2026-06-10' }),
    bill({ id: 'b2', invoiceNumber: '102', date: '2026-06-11' }),
    bill({ id: 'b3', invoiceNumber: '103', date: '2026-06-12' }),
  ]]]);
  const result = scoreSequentialOrRoundNumbers(bill({ id: 'b1', invoiceNumber: '101', date: '2026-06-10' }), byVendor, { windowDays: 14, minCount: 3 });
  assert.equal(result.rule, 'sequential_or_round_numbers');
});

test('scoreSequentialOrRoundNumbers flags several round invoice numbers', () => {
  const byVendor = new Map([['v1', [
    bill({ id: 'b1', invoiceNumber: '1000', date: '2026-06-10' }),
    bill({ id: 'b2', invoiceNumber: '2000', date: '2026-06-11' }),
    bill({ id: 'b3', invoiceNumber: '5000', date: '2026-06-12' }),
  ]]]);
  const result = scoreSequentialOrRoundNumbers(bill({ id: 'b1', invoiceNumber: '1000', date: '2026-06-10' }), byVendor, { windowDays: 14, minCount: 3 });
  assert.equal(result.rule, 'sequential_or_round_numbers');
});

test('scoreSequentialOrRoundNumbers does not flag ordinary varied invoice numbers', () => {
  const byVendor = new Map([['v1', [
    bill({ id: 'b1', invoiceNumber: 'INV-2026-884', date: '2026-06-10' }),
    bill({ id: 'b2', invoiceNumber: 'INV-2026-991', date: '2026-06-11' }),
    bill({ id: 'b3', invoiceNumber: 'INV-2026-123', date: '2026-06-12' }),
  ]]]);
  assert.equal(scoreSequentialOrRoundNumbers(bill({ id: 'b1', invoiceNumber: 'INV-2026-884', date: '2026-06-10' }), byVendor, { windowDays: 14, minCount: 3 }), null);
});

test('scoreSequentialOrRoundNumbers does not flag too few bills in the window', () => {
  const byVendor = new Map([['v1', [
    bill({ id: 'b1', invoiceNumber: '101', date: '2026-06-10' }),
    bill({ id: 'b2', invoiceNumber: '102', date: '2026-06-11' }),
  ]]]);
  assert.equal(scoreSequentialOrRoundNumbers(bill({ id: 'b1', invoiceNumber: '101', date: '2026-06-10' }), byVendor, { windowDays: 14, minCount: 3 }), null);
});

// ---------- addressesMatch ----------

test('addressesMatch matches addresses that differ only by punctuation and case', () => {
  assert.equal(addressesMatch('12 Elm Street, Apt 4', '12 ELM STREET APT 4'), true);
});

test('addressesMatch does not match different addresses', () => {
  assert.equal(addressesMatch('12 Elm Street', '45 Oak Avenue'), false);
});

test('addressesMatch does not match empty or very short strings', () => {
  assert.equal(addressesMatch('', ''), false);
  assert.equal(addressesMatch(null, undefined), false);
  assert.equal(addressesMatch('ab', 'ab'), false);
});

// ---------- scanBills (integration of the rules) ----------

test('scanBills flags a bill with a nearby bank change and reports the highest-scoring rule first', () => {
  const bills = [bill({ id: 'b1', amount: 50000, date: '2026-06-10' })];
  const result = scanBills(bills, {
    bankChanges: [{ vendorId: 'v1', date: '2026-06-05' }],
    thresholds: [],
    options: { bankChange: { windowDays: 30, largeAmount: 10000 } },
  });
  assert.equal(result.checked, 1);
  assert.equal(result.flagged.length, 1);
  assert.equal(result.flagged[0].rules[0], 'bank_change_before_payment');
});

test('scanBills leaves clean bills unflagged', () => {
  const bills = [bill({ id: 'b1', amount: 500, date: '2026-06-10' })];
  const result = scanBills(bills, { bankChanges: [], thresholds: [] });
  assert.equal(result.flagged.length, 0);
});

test('scanBills records skipped rows with a reason instead of throwing', () => {
  const result = scanBills([{ id: 'bad' }], { bankChanges: [], thresholds: [] });
  assert.equal(result.checked, 0);
  assert.equal(result.skipped.length, 1);
  assert.equal(result.skipped[0].id, 'bad');
});

test('scanBills sorts flagged bills by score, highest risk first', () => {
  const thresholds = [{ vendorId: null, minAmount: 1000 }];
  const bills = [
    bill({ id: 'low', vendorId: 'v2', amount: 910, date: '2026-01-10' }),
    bill({ id: 'high', vendorId: 'v3', amount: 999, date: '2026-01-10' }),
  ];
  const result = scanBills(bills, { bankChanges: [], thresholds, options: { nearThreshold: { marginPct: 10 } } });
  assert.deepEqual(result.flagged.map((f) => f.id), ['high', 'low']);
});
