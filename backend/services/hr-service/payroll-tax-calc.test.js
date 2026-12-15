// Run: node --test payroll-tax-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./payroll-tax-calc');

const throws400 = (fn, pattern) => assert.throws(fn, (error) => error.status === 400 && pattern.test(error.message));

test('jurisdiction requires non-empty text up to 120 characters', () => {
  throws400(() => calc.jurisdiction(''), /tax authority/i);
  throws400(() => calc.jurisdiction('   '), /tax authority/i);
  throws400(() => calc.jurisdiction(undefined), /tax authority/i);
  throws400(() => calc.jurisdiction('x'.repeat(121)), /tax authority/i);
  assert.equal(calc.jurisdiction('  HMRC  '), 'HMRC');
  assert.equal(calc.jurisdiction('x'.repeat(120)), 'x'.repeat(120));
});

test('period requires non-empty text up to 40 characters', () => {
  throws400(() => calc.period(''), /period/i);
  throws400(() => calc.period('x'.repeat(41)), /period/i);
  assert.equal(calc.period(' Q4 2026 '), 'Q4 2026');
});

test('taxType only accepts the known set', () => {
  throws400(() => calc.taxType('vat'), /tax type/i);
  throws400(() => calc.taxType(undefined), /tax type/i);
  for (const type of calc.TAX_TYPES) assert.equal(calc.taxType(type), type);
});

test('amount is optional unless required, rejects negative and non-finite values', () => {
  assert.equal(calc.amount(undefined, 'amount due'), null);
  assert.equal(calc.amount('', 'amount due'), null);
  assert.equal(calc.amount(null, 'amount due'), null);
  assert.equal(calc.amount('150.50', 'amount due'), 150.5);
  throws400(() => calc.amount(-1, 'amount due'), /amount due/i);
  throws400(() => calc.amount('not a number', 'amount due'), /amount due/i);
  throws400(() => calc.amount(Infinity, 'amount due'), /amount due/i);
  throws400(() => calc.amount(1e12, 'amount due'), /amount due/i);
});

test('amount required: throws when missing, allows zero', () => {
  throws400(() => calc.amount(undefined, 'amount paid', { required: true }), /amount paid/i);
  throws400(() => calc.amount('', 'amount paid', { required: true }), /amount paid/i);
  assert.equal(calc.amount(0, 'amount paid', { required: true }), 0);
  assert.equal(calc.amount(250, 'amount paid', { required: true }), 250);
});

test('date requires YYYY-MM-DD and a real calendar date', () => {
  throws400(() => calc.date('', 'Enter the due date'), /due date/i);
  throws400(() => calc.date('12-31-2026', 'Enter the due date'), /due date/i);
  throws400(() => calc.date('2026-13-40', 'Enter the due date'), /due date/i);
  assert.equal(calc.date('2026-12-31', 'Enter the due date'), '2026-12-31');
});

test('optionalText trims, truncates and turns blanks into null', () => {
  assert.equal(calc.optionalText(undefined, 10), null);
  assert.equal(calc.optionalText('', 10), null);
  assert.equal(calc.optionalText('   ', 10), null);
  assert.equal(calc.optionalText('  hi  ', 10), 'hi');
  assert.equal(calc.optionalText('x'.repeat(20), 10), 'x'.repeat(10));
});

test('evidenceUrl requires https:// when given, otherwise is null', () => {
  assert.equal(calc.evidenceUrl(undefined), null);
  assert.equal(calc.evidenceUrl('https://authority.gov/receipt/1'), 'https://authority.gov/receipt/1');
  throws400(() => calc.evidenceUrl('http://authority.gov/receipt/1'), /https:\/\//i);
  throws400(() => calc.evidenceUrl('not a url'), /https:\/\//i);
});

const filing = (overrides) => ({
  id: 'f1', jurisdiction: 'HMRC', tax_type: 'income', period: 'Nov 2026',
  due_date: '2026-12-10', status: 'draft', days_until_due: 10, is_overdue: false,
  ...overrides
});

test('urgencyOf: paid/accepted is done, past due or stored overdue is overdue, else by days left', () => {
  assert.equal(calc.urgencyOf(filing({ status: 'paid' })), 'done');
  assert.equal(calc.urgencyOf(filing({ status: 'accepted' })), 'done');
  assert.equal(calc.urgencyOf(filing({ status: 'overdue' })), 'overdue');
  assert.equal(calc.urgencyOf(filing({ is_overdue: true })), 'overdue');
  assert.equal(calc.urgencyOf(filing({ days_until_due: 3 })), 'due_soon');
  assert.equal(calc.urgencyOf(filing({ days_until_due: 14 })), 'due_soon');
  assert.equal(calc.urgencyOf(filing({ days_until_due: 15 })), 'scheduled');
});

test('sortFilings orders overdue, then due soon, then scheduled, then done; ties break by due date', () => {
  const filings = [
    filing({ id: 'a', status: 'paid', due_date: '2026-01-01' }),
    filing({ id: 'b', is_overdue: true, due_date: '2026-12-05' }),
    filing({ id: 'c', days_until_due: 20, due_date: '2026-12-30' }),
    filing({ id: 'd', days_until_due: 5, due_date: '2026-12-15' }),
    filing({ id: 'e', is_overdue: true, due_date: '2026-11-01' })
  ];
  const sorted = calc.sortFilings(filings);
  assert.deepEqual(sorted.map((f) => f.id), ['e', 'b', 'd', 'c', 'a']);
  assert.equal(sorted[0].urgency, 'overdue');
  assert.equal(sorted.at(-1).urgency, 'done');
  // Does not mutate the input array
  assert.equal(filings[0].id, 'a');
  assert.equal(filings[0].urgency, undefined);
});
