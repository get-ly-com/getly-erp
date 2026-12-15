// Tests for accounts payable checks: duplicate supplier invoices and the early-payment discount plan (pure functions).
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  normaliseInvoiceNumber,
  similarity,
  findDuplicates,
  parseTerms,
  annualisedRate,
  planEarlyPayments,
  pairKey,
  withFlags,
} = require('./ap-checks-calc');

const invoice = (overrides = {}) => ({
  id: 'a',
  supplierId: 'sup-1',
  invoiceNumber: 'INV-001',
  amount: 500,
  date: '2026-12-01',
  ...overrides,
});

// ---------- invoice numbers ----------

test('normaliseInvoiceNumber drops case, spaces and punctuation', () => {
  assert.equal(normaliseInvoiceNumber('INV-001'), 'inv001');
  assert.equal(normaliseInvoiceNumber(' inv 001 '), 'inv001');
  assert.equal(normaliseInvoiceNumber('Inv/001.'), 'inv001');
  assert.equal(normaliseInvoiceNumber(null), '');
  assert.equal(normaliseInvoiceNumber(12), '12');
});

test('similarity is 1 for equal strings, 0 when one is empty, and between for near strings', () => {
  assert.equal(similarity('inv001', 'inv001'), 1);
  assert.equal(similarity('', 'inv001'), 0);
  const near = similarity('inv1001', 'inv1002');
  assert.ok(near > 0.8 && near < 1);
});

// ---------- duplicates ----------

test('no invoices gives no pairs', () => {
  assert.deepEqual(findDuplicates([]).pairs, []);
  assert.deepEqual(findDuplicates(undefined).pairs, []);
});

test('exact duplicate: same supplier, same number, same amount scores 100', () => {
  const { pairs } = findDuplicates([invoice({ id: 'a' }), invoice({ id: 'b' })]);
  assert.equal(pairs.length, 1);
  assert.equal(pairs[0].score, 100);
  assert.deepEqual([pairs[0].a.id, pairs[0].b.id], ['a', 'b']);
  assert.ok(pairs[0].reasons.some((r) => /same invoice number/i.test(r)));
});

test('normalised number match: "INV-001" vs "inv001" is flagged', () => {
  const { pairs } = findDuplicates([invoice({ id: 'a' }), invoice({ id: 'b', invoiceNumber: 'inv001', amount: 499 })]);
  assert.equal(pairs.length, 1);
  assert.ok(pairs[0].score >= 85);
  assert.equal(pairs[0].rule, 'same_number');
});

test('leading zeros are ignored: "INV-1" vs "INV-0001"', () => {
  const { pairs } = findDuplicates([invoice({ id: 'a', invoiceNumber: 'INV-1', amount: 10 }), invoice({ id: 'b', invoiceNumber: 'INV-0001', amount: 20 })]);
  assert.equal(pairs.length, 1);
  assert.equal(pairs[0].rule, 'same_number_ignoring_zeros');
});

test('near duplicate: similar number and same amount', () => {
  const { pairs } = findDuplicates([
    invoice({ id: 'a', invoiceNumber: 'INV-10045', date: '2026-01-01' }),
    invoice({ id: 'b', invoiceNumber: 'INV-10046', date: '2026-06-01' }),
  ]);
  assert.equal(pairs.length, 1);
  assert.equal(pairs[0].rule, 'similar_number_same_amount');
});

test('near duplicate: same amount within the window', () => {
  const { pairs } = findDuplicates([
    invoice({ id: 'a', invoiceNumber: 'A-1', date: '2026-12-01' }),
    invoice({ id: 'b', invoiceNumber: 'ZZ-77', date: '2026-12-05' }),
  ], { windowDays: 7 });
  assert.equal(pairs.length, 1);
  assert.equal(pairs[0].rule, 'same_amount_within_window');
  assert.ok(pairs[0].reasons.some((r) => /4 days/.test(r)));
});

test('same amount outside the window with different numbers is not flagged', () => {
  const { pairs } = findDuplicates([
    invoice({ id: 'a', invoiceNumber: 'A-1', date: '2026-12-01' }),
    invoice({ id: 'b', invoiceNumber: 'ZZ-77', date: '2026-12-20' }),
  ], { windowDays: 7 });
  assert.deepEqual(pairs, []);
});

test('different suppliers are never flagged, even with the same number and amount', () => {
  const { pairs } = findDuplicates([invoice({ id: 'a' }), invoice({ id: 'b', supplierId: 'sup-2' })]);
  assert.deepEqual(pairs, []);
});

test('void invoices and the same id twice are skipped', () => {
  const { pairs } = findDuplicates([invoice({ id: 'a' }), invoice({ id: 'b', status: 'void' }), invoice({ id: 'a' })]);
  assert.deepEqual(pairs, []);
});

test('invalid rows are reported, not compared', () => {
  const result = findDuplicates([invoice({ id: 'a' }), invoice({ id: '', supplierId: '' }), invoice({ id: 'c', amount: 'x' })]);
  assert.deepEqual(result.pairs, []);
  assert.equal(result.skipped.length, 2);
});

test('pairs are sorted by score, highest first', () => {
  const { pairs } = findDuplicates([
    invoice({ id: 'a', invoiceNumber: 'A-1', date: '2026-12-01' }),
    invoice({ id: 'b', invoiceNumber: 'ZZ-77', date: '2026-12-02' }),
    invoice({ id: 'c', invoiceNumber: 'Q-5', amount: 70 }),
    invoice({ id: 'd', invoiceNumber: 'q5', amount: 70 }),
  ]);
  assert.equal(pairs.length, 2);
  assert.ok(pairs[0].score >= pairs[1].score);
  assert.equal(pairs[0].rule, 'exact');
});

test('pairKey is the same whichever way round', () => {
  assert.equal(pairKey('b', 'a'), pairKey('a', 'b'));
});

test('findDuplicates rejects a bad window', () => {
  assert.throws(() => findDuplicates([], { windowDays: -1 }), /window/i);
});

// ---------- terms ----------

test('parseTerms reads common term formats', () => {
  assert.deepEqual(parseTerms('2/10 net 30'), { discountPct: 2, discountDays: 10, netDays: 30 });
  assert.deepEqual(parseTerms('2/10, n/30'), { discountPct: 2, discountDays: 10, netDays: 30 });
  assert.deepEqual(parseTerms('1.5/15 N45'), { discountPct: 1.5, discountDays: 15, netDays: 45 });
  assert.deepEqual(parseTerms({ discountPct: 3, discountDays: 7, netDays: 60 }), { discountPct: 3, discountDays: 7, netDays: 60 });
});

test('parseTerms returns null for invalid terms', () => {
  assert.equal(parseTerms('net 30'), null);
  assert.equal(parseTerms('2/30 net 10'), null);
  assert.equal(parseTerms('0/10 net 30'), null);
  assert.equal(parseTerms('100/10 net 30'), null);
  assert.equal(parseTerms(''), null);
  assert.equal(parseTerms(undefined), null);
});

test('annualisedRate for 2/10 net 30 is about 37.2%', () => {
  const rate = annualisedRate({ discountPct: 2, discountDays: 10, netDays: 30 });
  assert.ok(Math.abs(rate - 37.24) < 0.01);
});

// ---------- discount plan ----------

const bill = (overrides = {}) => ({
  id: 'b1',
  amount: 1000,
  billDate: '2026-12-10',
  terms: '2/10 net 30',
  ...overrides,
});

test('no bills gives an empty plan', () => {
  const plan = planEarlyPayments([], { cash: 1000, asOf: '2026-12-15' });
  assert.deepEqual(plan.decisions, []);
  assert.equal(plan.totals.savings, 0);
  assert.equal(plan.totals.cashLeft, 1000);
});

test('zero cash pays nothing early but still lists each bill', () => {
  const plan = planEarlyPayments([bill()], { cash: 0, asOf: '2026-12-15' });
  assert.equal(plan.decisions.length, 1);
  assert.equal(plan.decisions[0].decision, 'skip_not_enough_cash');
  assert.equal(plan.totals.savings, 0);
});

test('a bill inside its window with cash is paid early, net of the discount', () => {
  const plan = planEarlyPayments([bill()], { cash: 5000, asOf: '2026-12-15' });
  const d = plan.decisions[0];
  assert.equal(d.decision, 'pay_early');
  assert.equal(d.payAmount, 980);
  assert.equal(d.savings, 20);
  assert.equal(d.payBy, '2026-12-20');
  assert.equal(plan.totals.cashUsed, 980);
  assert.equal(plan.totals.cashLeft, 4020);
});

test('invalid terms, no terms and closed windows are skipped with a reason', () => {
  const plan = planEarlyPayments([
    bill({ id: 'bad', terms: 'whatever' }),
    bill({ id: 'none', terms: null }),
    bill({ id: 'late', billDate: '2026-11-01' }),
  ], { cash: 10000, asOf: '2026-12-15' });
  const byId = Object.fromEntries(plan.decisions.map((d) => [d.id, d.decision]));
  assert.equal(byId.bad, 'skip_invalid_terms');
  assert.equal(byId.none, 'skip_no_discount');
  assert.equal(byId.late, 'skip_window_closed');
});

test('limited cash goes to the highest annualised return first', () => {
  const plan = planEarlyPayments([
    bill({ id: 'low', amount: 1000, terms: '1/10 net 60' }),  // ~7.4% a year
    bill({ id: 'high', amount: 1000, terms: '2/10 net 30' }), // ~37.2% a year
  ], { cash: 1000, asOf: '2026-12-15' });
  const byId = Object.fromEntries(plan.decisions.map((d) => [d.id, d.decision]));
  assert.equal(byId.high, 'pay_early');
  assert.equal(byId.low, 'skip_not_enough_cash');
});

test('a smaller bill still fits after a larger one does not', () => {
  const plan = planEarlyPayments([
    bill({ id: 'big', amount: 5000, terms: '3/10 net 30' }),
    bill({ id: 'small', amount: 500, terms: '2/10 net 30' }),
  ], { cash: 1000, asOf: '2026-12-15' });
  const byId = Object.fromEntries(plan.decisions.map((d) => [d.id, d.decision]));
  assert.equal(byId.big, 'skip_not_enough_cash');
  assert.equal(byId.small, 'pay_early');
});

test('bills below the hurdle rate are not paid early', () => {
  const plan = planEarlyPayments([bill({ terms: '1/10 net 60' })], { cash: 5000, asOf: '2026-12-15', minAnnualRate: 10 });
  assert.equal(plan.decisions[0].decision, 'skip_below_hurdle');
});

test('planEarlyPayments rejects negative cash and bad dates', () => {
  assert.throws(() => planEarlyPayments([], { cash: -1, asOf: '2026-12-15' }), /cash/i);
  assert.throws(() => planEarlyPayments([], { cash: 1, asOf: '15/12/2026' }), /date/i);
});

test('bills with a bad amount or date are skipped as invalid', () => {
  const plan = planEarlyPayments([bill({ id: 'x', amount: 0 }), bill({ id: 'y', billDate: 'soon' })], { cash: 5000, asOf: '2026-12-15' });
  assert.ok(plan.decisions.every((d) => d.decision === 'skip_invalid_bill'));
});

// ---------- early-payment flags ----------

test('withFlags marks only the decisions whose id is in the flagged set', () => {
  const decisions = [{ id: 'a' }, { id: 'b' }, { id: 'c' }];
  const result = withFlags(decisions, ['b']);
  assert.deepEqual(result.map((d) => d.flagged), [false, true, false]);
});

test('withFlags compares ids as strings, so a uuid and a number still match', () => {
  const decisions = [{ id: '123' }, { id: '456' }];
  const result = withFlags(decisions, [123]);
  assert.deepEqual(result.map((d) => d.flagged), [true, false]);
});

test('withFlags never flags a decision with no bill id', () => {
  const result = withFlags([{ id: null }], [null, undefined]);
  assert.equal(result[0].flagged, false);
});

test('withFlags treats a missing or non-array list as no flags, and a missing decisions list as empty', () => {
  assert.deepEqual(withFlags([{ id: 'a' }], undefined).map((d) => d.flagged), [false]);
  assert.deepEqual(withFlags([{ id: 'a' }], 'not-an-array').map((d) => d.flagged), [false]);
  assert.deepEqual(withFlags(undefined, ['a']), []);
});
