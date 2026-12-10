import assert from 'node:assert/strict';
import { test } from 'node:test';
import { comparisonRange, comparisonDate, presetRange, mergeRows } from '../lib/reportPeriods.ts';

test('previous period of whole months is the same number of whole months before', () => {
  assert.deepEqual(comparisonRange('2026-03-01', '2026-03-31', 'previous'), { from: '2026-02-01', to: '2026-02-28' });
  assert.deepEqual(comparisonRange('2026-01-01', '2026-03-31', 'previous'), { from: '2025-10-01', to: '2025-12-31' });
});

test('previous period of an odd range is the same number of days just before it', () => {
  assert.deepEqual(comparisonRange('2026-03-10', '2026-03-19', 'previous'), { from: '2026-02-28', to: '2026-03-09' });
});

test('last year keeps month ends, including leap February', () => {
  assert.deepEqual(comparisonRange('2025-02-01', '2025-02-28', 'last_year'), { from: '2024-02-01', to: '2024-02-29' });
  assert.deepEqual(comparisonRange('2024-02-29', '2024-03-15', 'last_year'), { from: '2023-02-28', to: '2023-03-15' });
});

test('a single date compares with the previous month end or the same date last year', () => {
  assert.equal(comparisonDate('2026-12-10', 'previous'), '2026-11-30');
  assert.equal(comparisonDate('2026-12-10', 'last_year'), '2025-12-10');
});

test('presets are worked out from today', () => {
  assert.deepEqual(presetRange('this_month', '2026-12-10'), { from: '2026-12-01', to: '2026-12-10' });
  assert.deepEqual(presetRange('last_month', '2026-01-15'), { from: '2025-12-01', to: '2025-12-31' });
  assert.deepEqual(presetRange('this_quarter', '2026-05-20'), { from: '2026-04-01', to: '2026-05-20' });
  assert.deepEqual(presetRange('last_quarter', '2026-02-02'), { from: '2025-10-01', to: '2025-12-31' });
  assert.deepEqual(presetRange('last_year', '2026-02-02'), { from: '2025-01-01', to: '2025-12-31' });
});

test('merged rows keep accounts that appear in only one period', () => {
  const rows = mergeRows(
    [{ account_id: 'a', code: '4000', name: 'Sales', amount: 100 }],
    [{ account_id: 'a', code: '4000', name: 'Sales', amount: 80 }, { account_id: 'b', code: '4100', name: 'Fees', amount: 5 }]
  );
  assert.deepEqual(rows.map((r) => [r.code, r.amount, r.previous]), [['4000', 100, 80], ['4100', 0, 5]]);
});
