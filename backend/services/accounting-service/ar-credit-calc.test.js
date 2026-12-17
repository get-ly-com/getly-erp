// Tests for the accounts receivable credit score and collections queue (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const { scoreCustomer, buildCollectionsQueue, bandFor, daysFactor } = require('./ar-credit-calc');

const AS_OF = '2026-12-15';

const paidInvoice = (id, due, paid, amount = 1000) => ({
  id, invoiceNumber: id, invoiceDate: '2025-06-01', dueDate: due, paidAt: paid, status: 'paid', amount, balance: 0, disputed: false,
});

test('new customer with no history gets a neutral score, band C and no suggested limit', () => {
  const result = scoreCustomer({ asOf: AS_OF, creditLimit: null, invoices: [], disputeCount: 0 });

  assert.equal(result.score, 69);
  assert.equal(result.band, 'C');
  assert.equal(result.suggestedLimit, 0);
  assert.equal(result.metrics.paidCount, 0);
  assert.ok(result.reasons.some((reason) => reason.includes('No payment history yet')));
  assert.ok(result.reasons.some((reason) => reason.includes('cash')));
});

test('long-standing customer who always pays on time scores 100 and band A', () => {
  const invoices = [
    paidInvoice('INV-1', '2026-01-01', '2025-12-30', 1200),
    paidInvoice('INV-2', '2026-03-01', '2026-03-01', 1200),
    paidInvoice('INV-3', '2026-06-01', '2026-05-30', 1200),
  ].map((invoice, index) => ({ ...invoice, invoiceDate: ['2025-12-20', '2026-02-01', '2026-05-01'][index] }));

  const result = scoreCustomer({ asOf: AS_OF, creditLimit: 5000, invoices, disputeCount: 0, firstSeen: '2024-01-01' });

  assert.equal(result.score, 100);
  assert.equal(result.band, 'A');
  assert.equal(result.metrics.avgDaysLate, 0);
  assert.equal(result.metrics.lateShare, 0);
  // 3,600 billed in the last 12 months = 300 a month, times 3 for band A
  assert.equal(result.suggestedLimit, 900);
  assert.ok(result.reasons.includes('Pays on time'));
});

test('late payer with overdue balance over the limit and disputes lands in a low band', () => {
  const invoices = [
    { ...paidInvoice('INV-1', '2026-09-25', '2026-11-24'), invoiceDate: '2026-09-20' },
    { ...paidInvoice('INV-2', '2026-09-30', '2026-11-29'), invoiceDate: '2026-09-20' },
    { id: 'INV-3', invoiceNumber: 'INV-3', invoiceDate: '2026-09-20', dueDate: '2026-10-01', paidAt: null, status: 'sent', amount: 3000, balance: 3000, disputed: false },
  ];

  const result = scoreCustomer({ asOf: AS_OF, creditLimit: 2000, invoices, disputeCount: 2 });

  // 100 - 30 (60 days late on average, capped) - 20 (all late) - 25 (overdue 150% of limit, capped) - 10 (new) - 10 (disputes)
  assert.equal(result.score, 5);
  assert.equal(result.band, 'E');
  assert.equal(result.suggestedLimit, 0);
  assert.equal(result.metrics.overdueBalance, 3000);
  assert.ok(result.reasons.some((reason) => reason.includes('Over credit limit')));
  assert.ok(result.reasons.some((reason) => reason.includes('2 disputes')));
});

test('no credit limit: overdue is judged against the open balance', () => {
  const invoices = [
    { ...paidInvoice('INV-1', '2026-02-01', '2026-02-01'), invoiceDate: '2025-01-01' },
    { id: 'A', invoiceNumber: 'A', invoiceDate: '2026-10-01', dueDate: '2026-11-01', paidAt: null, status: 'sent', amount: 500, balance: 500, disputed: false },
    { id: 'B', invoiceNumber: 'B', invoiceDate: '2026-12-01', dueDate: '2026-12-31', paidAt: null, status: 'sent', amount: 500, balance: 500, disputed: false },
  ];

  const result = scoreCustomer({ asOf: AS_OF, creditLimit: null, invoices, disputeCount: 0 });

  // half the open balance is overdue: 0.5 x 20 = 10 off
  assert.equal(result.score, 90);
  assert.equal(result.metrics.overdueBalance, 500);
  assert.ok(result.reasons.some((reason) => reason.includes('No credit limit set')));
});

test('zero balances and zero limit do not divide by zero', () => {
  const invoices = [{ ...paidInvoice('INV-1', '2026-02-01', '2026-02-01', 0), invoiceDate: '2025-01-01' }];

  const result = scoreCustomer({ asOf: AS_OF, creditLimit: 0, invoices, disputeCount: 0 });

  assert.ok(Number.isFinite(result.score));
  assert.equal(result.score, 100);
  assert.equal(result.metrics.overdueBalance, 0);
  assert.equal(result.metrics.openBalance, 0);
});

test('void invoices and payments older than a year are ignored', () => {
  const invoices = [
    { ...paidInvoice('OLD', '2024-01-01', '2024-06-01'), invoiceDate: '2023-12-01' },
    { id: 'V', invoiceNumber: 'V', invoiceDate: '2026-01-01', dueDate: '2026-01-31', paidAt: null, status: 'void', amount: 900, balance: 900, disputed: false },
  ];

  const result = scoreCustomer({ asOf: AS_OF, creditLimit: null, invoices, disputeCount: 0 });

  assert.equal(result.metrics.paidCount, 0);
  assert.equal(result.metrics.overdueBalance, 0);
});

test('bands follow the published cut-offs', () => {
  assert.equal(bandFor(85), 'A');
  assert.equal(bandFor(84.9), 'B');
  assert.equal(bandFor(70), 'B');
  assert.equal(bandFor(55), 'C');
  assert.equal(bandFor(40), 'D');
  assert.equal(bandFor(39.9), 'E');
});

test('days overdue factor rises by bucket', () => {
  assert.equal(daysFactor(0), 0);
  assert.equal(daysFactor(1), 0.1);
  assert.equal(daysFactor(31), 0.25);
  assert.equal(daysFactor(61), 0.5);
  assert.equal(daysFactor(91), 0.75);
  assert.equal(daysFactor(181), 1);
});

test('collections queue ranks overdue invoices by value at risk and suggests an action', () => {
  const customers = [
    { customerId: 'c-good', name: 'Good Co', score: 90, band: 'A', creditLimit: 10000, openBalance: 2000 },
    { customerId: 'c-bad', name: 'Bad Co', score: 30, band: 'E', creditLimit: 1000, openBalance: 2700 },
  ];
  const invoices = [
    { id: 'i1', invoiceNumber: 'G-1', customerId: 'c-good', dueDate: '2026-12-01', balance: 2000, disputed: false },
    { id: 'i2', invoiceNumber: 'B-1', customerId: 'c-bad', dueDate: '2026-08-01', balance: 1500, disputed: false },
    { id: 'i3', invoiceNumber: 'B-2', customerId: 'c-bad', dueDate: '2027-01-15', balance: 800, disputed: false },
    { id: 'i4', invoiceNumber: 'B-3', customerId: 'c-bad', dueDate: '2026-10-01', balance: 400, disputed: true },
  ];

  const queue = buildCollectionsQueue({ asOf: AS_OF, customers, invoices });

  assert.deepEqual(queue.items.map((item) => item.invoiceId), ['i2', 'i1']);
  const [bad, good] = queue.items;
  // 1500 x 0.75 (136 days) x 0.7 risk
  assert.equal(bad.valueAtRisk, 787.5);
  assert.equal(bad.action, 'escalate');
  // 2000 x 0.1 (14 days) x 0.1 risk floor
  assert.equal(good.valueAtRisk, 20);
  assert.equal(good.action, 'reminder');
  assert.equal(queue.disputed.length, 1);
  assert.equal(queue.totals.overdue, 3500);
  assert.equal(queue.totals.valueAtRisk, 807.5);
});

test('collections queue breaks ties by balance, then days overdue, then invoice number', () => {
  const customers = [{ customerId: 'c', name: 'C', score: 50, band: 'D', creditLimit: null, openBalance: 0 }];
  const base = { customerId: 'c', disputed: false };
  const invoices = [
    { ...base, id: 'z', invoiceNumber: 'Z-1', dueDate: '2026-12-10', balance: 100 },
    { ...base, id: 'a', invoiceNumber: 'A-1', dueDate: '2026-12-10', balance: 100 },
    { ...base, id: 'b', invoiceNumber: 'B-1', dueDate: '2026-12-05', balance: 100 },
  ];

  const queue = buildCollectionsQueue({ asOf: AS_OF, customers, invoices });

  assert.deepEqual(queue.items.map((item) => item.invoiceId), ['b', 'a', 'z']);
  assert.equal(queue.items[0].valueAtRisk, queue.items[1].valueAtRisk);
});

test('next action escalates with age, risk and credit limit', () => {
  const customers = [
    { customerId: 'over', name: 'Over', score: 75, band: 'B', creditLimit: 100, openBalance: 500 },
    { customerId: 'risky', name: 'Risky', score: 45, band: 'D', creditLimit: null, openBalance: 0 },
  ];
  const invoices = [
    { id: 'o', invoiceNumber: 'O', customerId: 'over', dueDate: '2026-11-10', balance: 500, disputed: false },
    { id: 'r', invoiceNumber: 'R', customerId: 'risky', dueDate: '2026-12-10', balance: 50, disputed: false },
    { id: 's', invoiceNumber: 'S', customerId: 'risky', dueDate: '2026-11-01', balance: 50, disputed: false },
  ];

  const byId = Object.fromEntries(buildCollectionsQueue({ asOf: AS_OF, customers, invoices }).items.map((item) => [item.invoiceId, item]));

  assert.equal(byId.o.action, 'stop_supply'); // 35 days late and over the limit
  assert.equal(byId.r.action, 'call'); // band D, only 5 days late
  assert.equal(byId.s.action, 'stop_supply'); // band D and over 30 days
  assert.ok(byId.o.reasons.length > 0);
});

test('empty input gives an empty queue', () => {
  const queue = buildCollectionsQueue({ asOf: AS_OF, customers: [], invoices: [] });
  assert.deepEqual(queue.items, []);
  assert.deepEqual(queue.totals, { invoices: 0, overdue: 0, valueAtRisk: 0 });
});

test('invoice for an unknown customer is treated as high risk, not dropped', () => {
  const queue = buildCollectionsQueue({
    asOf: AS_OF,
    customers: [],
    invoices: [{ id: 'x', invoiceNumber: 'X', customerId: 'ghost', dueDate: '2026-12-01', balance: 100, disputed: false }],
  });
  assert.equal(queue.items.length, 1);
  assert.equal(queue.items[0].band, null);
});
