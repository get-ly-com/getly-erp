// Tests for the profitability join (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const { computeProfitability, normalizeKey } = require('./profitability-calc');

test('joins revenue and allocated cost by a case-insensitive, trimmed key', () => {
  const { rows } = computeProfitability(
    [{ key: ' Acme Ltd ', label: 'Acme Ltd', amount: 1000 }],
    [{ key: 'acme ltd', label: 'Acme Ltd', amount: 400 }],
  );
  assert.equal(rows.length, 1);
  assert.deepEqual(rows[0], { key: 'acme ltd', label: 'Acme Ltd', revenue: 1000, cost: 400, profit: 600, marginPct: 60 });
});

test('keeps a customer with revenue but no allocated cost (cost defaults to zero)', () => {
  const { rows } = computeProfitability([{ key: 'bravo', label: 'Bravo', amount: 500 }], []);
  assert.deepEqual(rows[0], { key: 'bravo', label: 'Bravo', revenue: 500, cost: 0, profit: 500, marginPct: 100 });
});

test('keeps a cost object with allocated cost but no revenue (margin is null, not divide-by-zero)', () => {
  const { rows } = computeProfitability([], [{ key: 'charlie', label: 'Charlie', amount: 150 }]);
  assert.deepEqual(rows[0], { key: 'charlie', label: 'Charlie', revenue: 0, cost: 150, profit: -150, marginPct: null });
});

test('sums multiple entries for the same key before computing margin', () => {
  const { rows } = computeProfitability(
    [{ key: 'delta', amount: 300 }, { key: 'Delta', amount: 200 }],
    [{ key: 'delta', amount: 100 }, { key: 'delta', amount: 50 }],
  );
  assert.equal(rows.length, 1);
  assert.equal(rows[0].revenue, 500);
  assert.equal(rows[0].cost, 150);
  assert.equal(rows[0].profit, 350);
});

test('ranks rows by profit, highest first', () => {
  const { rows } = computeProfitability(
    [{ key: 'low', amount: 100 }, { key: 'high', amount: 900 }],
    [{ key: 'low', amount: 90 }, { key: 'high', amount: 100 }],
  );
  assert.deepEqual(rows.map((row) => row.key), ['high', 'low']);
});

test('totals add up revenue, cost, profit and an overall margin percentage', () => {
  const { totals } = computeProfitability(
    [{ key: 'a', amount: 1000 }, { key: 'b', amount: 500 }],
    [{ key: 'a', amount: 400 }, { key: 'b', amount: 100 }],
  );
  assert.deepEqual(totals, { revenue: 1500, cost: 500, profit: 1000, marginPct: 66.67 });
});

test('ignores entries with an empty key', () => {
  const { rows } = computeProfitability([{ key: '  ', amount: 50 }], [{ key: '', amount: 10 }]);
  assert.deepEqual(rows, []);
});

test('normalizeKey trims and lower-cases', () => {
  assert.equal(normalizeKey('  Acme Ltd  '), 'acme ltd');
  assert.equal(normalizeKey(null), '');
});
