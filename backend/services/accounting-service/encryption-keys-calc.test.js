const test = require('node:test');
const assert = require('node:assert/strict');
const { rankOverdueKeys } = require('./encryption-keys-calc');

test('rankOverdueKeys ranks the most overdue key first', () => {
  const rows = [
    { id: '1', name: 'payments-key', next_due: '2026-12-01' },
    { id: '2', name: 'pii-key', next_due: '2026-11-01' },
  ];
  const ranked = rankOverdueKeys(rows, '2026-12-17');
  assert.deepEqual(ranked.map((r) => r.name), ['pii-key', 'payments-key']);
  assert.equal(ranked[0].days_overdue, 46);
  assert.equal(ranked[1].days_overdue, 16);
});

test('rankOverdueKeys breaks ties by name', () => {
  const rows = [
    { id: '1', name: 'zeta-key', next_due: '2026-12-01' },
    { id: '2', name: 'alpha-key', next_due: '2026-12-01' },
  ];
  const ranked = rankOverdueKeys(rows, '2026-12-17');
  assert.deepEqual(ranked.map((r) => r.name), ['alpha-key', 'zeta-key']);
});

test('rankOverdueKeys drops rows with a malformed next_due instead of throwing', () => {
  const rows = [
    { id: '1', name: 'good-key', next_due: '2026-12-01' },
    { id: '2', name: 'bad-key', next_due: 'not-a-date' },
    { id: '3', name: 'missing-key', next_due: null },
  ];
  const ranked = rankOverdueKeys(rows, '2026-12-17');
  assert.deepEqual(ranked.map((r) => r.name), ['good-key']);
});

test('rankOverdueKeys defaults to an empty array when given no rows', () => {
  assert.deepEqual(rankOverdueKeys(undefined, '2026-12-17'), []);
});

test('rankOverdueKeys rejects a malformed asOf', () => {
  assert.throws(() => rankOverdueKeys([], 'today'), /asOf must be YYYY-MM-DD/);
});
