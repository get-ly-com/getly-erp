// Run: node --test garnishments-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./garnishments-calc');

const throws400 = (fn, pattern) => assert.throws(fn, (error) => error.status === 400 && pattern.test(error.message));

test('payee requires non-empty text up to 200 characters', () => {
  throws400(() => calc.payee(''), /who the order is paid to/i);
  throws400(() => calc.payee('   '), /who the order is paid to/i);
  throws400(() => calc.payee('x'.repeat(201)), /who the order is paid to/i);
  assert.equal(calc.payee('  State of California  '), 'State of California');
});

test('kind defaults to court_order and only accepts the known set', () => {
  assert.equal(calc.kind(undefined), 'court_order');
  assert.equal(calc.kind(''), 'court_order');
  throws400(() => calc.kind('garnishee'), /type of order/i);
  for (const k of calc.KINDS) assert.equal(calc.kind(k), k);
});

test('method defaults to fixed and only accepts fixed or percent', () => {
  assert.equal(calc.method(undefined), 'fixed');
  throws400(() => calc.method('flat'), /fixed or percent/i);
  assert.equal(calc.method('percent'), 'percent');
});

test('priority is a whole number from 1 to 99, defaulting to 1', () => {
  assert.equal(calc.priority(undefined), 1);
  assert.equal(calc.priority('5'), 5);
  throws400(() => calc.priority(0), /priority/i);
  throws400(() => calc.priority(100), /priority/i);
  throws400(() => calc.priority(1.5), /priority/i);
});

test('totalOwed is optional, must be positive when given', () => {
  assert.equal(calc.totalOwed(undefined), null);
  assert.equal(calc.totalOwed(''), null);
  assert.equal(calc.totalOwed('500'), 500);
  throws400(() => calc.totalOwed(0), /total amount owed/i);
  throws400(() => calc.totalOwed(-5), /total amount owed/i);
});

test('protectedNet defaults to 0 and rejects negative values', () => {
  assert.equal(calc.protectedNet(undefined), 0);
  assert.equal(calc.protectedNet('217.50'), 217.5);
  throws400(() => calc.protectedNet(-1), /protected net/i);
});

test('status only accepts the known set', () => {
  throws400(() => calc.status('finished'), /unknown status/i);
  for (const s of calc.STATUSES) assert.equal(calc.status(s), s);
});

test('garnishmentFields requires amount for fixed and percent for percent method', () => {
  throws400(() => calc.garnishmentFields({ payee: 'IRS', method: 'fixed' }), /fixed amount/i);
  throws400(() => calc.garnishmentFields({ payee: 'IRS', method: 'percent' }), /percent of take-home/i);
  const fixed = calc.garnishmentFields({ payee: 'IRS', method: 'fixed', amount: 100 });
  assert.equal(fixed.amount, 100);
  assert.equal(fixed.percent, 0);
});

test('garnishmentFields rejects an end date before the start date', () => {
  throws400(() => calc.garnishmentFields({
    payee: 'IRS', method: 'fixed', amount: 50, start_date: '2026-06-01', end_date: '2026-01-01'
  }), /end date/i);
});

// --- computeDeductions: a JS mirror of the live hr.wg8080_compute() database function ---

test('computeDeductions: a single fixed order deducts its amount from take-home pay', () => {
  const result = calc.computeDeductions(1000, [{ id: 'a', method: 'fixed', amount: 150, percent: 0 }]);
  assert.equal(result.length, 1);
  assert.equal(result[0].amount, 150);
});

test('computeDeductions: a single percent order deducts that percent of take-home pay', () => {
  const result = calc.computeDeductions(1000, [{ id: 'a', method: 'percent', amount: 0, percent: 25 }]);
  assert.equal(result[0].amount, 250);
});

test('computeDeductions: priority order — the lower-priority order sees take-home reduced by the one before it', () => {
  // Two percent orders on the same person: order "first" (priority 1) takes 50% of 1000 = 500,
  // leaving 500; order "second" (priority 2) then takes 50% of what is LEFT (500), not of the
  // original 1000. Orders are passed already sorted by priority, same as the SQL's ORDER BY.
  const orders = [
    { id: 'first', method: 'percent', amount: 0, percent: 50 },
    { id: 'second', method: 'percent', amount: 0, percent: 50 }
  ];
  const result = calc.computeDeductions(1000, orders);
  assert.equal(result[0].id, 'first');
  assert.equal(result[0].amount, 500);
  assert.equal(result[1].id, 'second');
  assert.equal(result[1].amount, 250);
});

test('computeDeductions: multiple simultaneous garnishments never exceed take-home pay between them', () => {
  const orders = [
    { id: 'a', method: 'fixed', amount: 400, percent: 0 },
    { id: 'b', method: 'fixed', amount: 400, percent: 0 },
    { id: 'c', method: 'fixed', amount: 400, percent: 0 }
  ];
  const result = calc.computeDeductions(1000, orders);
  const total = result.reduce((sum, r) => sum + r.amount, 0);
  assert.ok(total <= 1000, `total deducted ${total} must not exceed take-home pay`);
  // a and b get their full 400 (800 total), leaving 200 for c, which is cut to 200
  assert.equal(result[0].amount, 400);
  assert.equal(result[1].amount, 400);
  assert.equal(result[2].amount, 200);
});

test('computeDeductions: protected net caps a deduction so the person keeps the protected amount', () => {
  const result = calc.computeDeductions(600, [{ id: 'a', method: 'fixed', amount: 500, protectedNet: 400 }]);
  // Take-home is 600, protected 400, so at most 200 can be taken
  assert.equal(result[0].amount, 200);
  assert.match(result[0].why, /protected/i);
});

test('computeDeductions: protected net applies across orders for the same person, not per order', () => {
  const orders = [
    { id: 'a', method: 'fixed', amount: 300, protectedNet: 500 },
    { id: 'b', method: 'fixed', amount: 300, protectedNet: 500 }
  ];
  // take-home 700, protected 500: only 200 total can ever be taken, all of it by order "a"
  const result = calc.computeDeductions(700, orders);
  assert.equal(result[0].amount, 200);
  assert.equal(result[1].amount, 0);
});

test('computeDeductions: total owed caps a deduction at what is still owed', () => {
  const result = calc.computeDeductions(1000, [{ id: 'a', method: 'fixed', amount: 300, totalOwed: 250, held: 0 }]);
  assert.equal(result[0].amount, 250);
  assert.match(result[0].why, /still owed/i);
});

test('computeDeductions: partial satisfaction — a running total already held reduces what is left to take', () => {
  // 1000 owed in total, 800 already held in earlier pay runs, this period wants to take 300 but
  // only 200 is left owed
  const result = calc.computeDeductions(1000, [{ id: 'a', method: 'fixed', amount: 300, totalOwed: 1000, held: 800 }]);
  assert.equal(result[0].amount, 200);
  assert.equal(result[0].held, 1000);
  assert.equal(result[0].fully_satisfied, true);
});

test('computeDeductions: an order already fully held back takes nothing more', () => {
  const result = calc.computeDeductions(1000, [{ id: 'a', method: 'fixed', amount: 300, totalOwed: 500, held: 500 }]);
  assert.equal(result[0].amount, 0);
  assert.equal(result[0].fully_satisfied, true);
});

test('computeDeductions: an order not yet fully held is not marked satisfied', () => {
  const result = calc.computeDeductions(1000, [{ id: 'a', method: 'fixed', amount: 100, totalOwed: 500, held: 100 }]);
  assert.equal(result[0].amount, 100);
  assert.equal(result[0].fully_satisfied, false);
});

test('computeDeductions: a deduction never goes negative even with a zero or negative take-home', () => {
  const result = calc.computeDeductions(0, [{ id: 'a', method: 'fixed', amount: 100, protectedNet: 0 }]);
  assert.equal(result[0].amount, 0);
});

test('computeDeductions: percent and fixed orders combine correctly in priority order with a protected net', () => {
  // priority 1: fixed 100; priority 2: percent 50% of what is left; protected net 300 overall
  const orders = [
    { id: 'a', method: 'fixed', amount: 100, protectedNet: 300 },
    { id: 'b', method: 'percent', percent: 50, protectedNet: 300 }
  ];
  const result = calc.computeDeductions(1000, orders);
  assert.equal(result[0].amount, 100); // left: 900, room: 600, fine
  // left after a: 900; percent order wants 50% of 900 = 450, but room is max(900-300,0)=600, so 450 stands
  assert.equal(result[1].amount, 450);
});
