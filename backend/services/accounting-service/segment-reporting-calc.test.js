// Run with: node --test segment-reporting-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const { validateSegmentName, validateCostCenterIds, aggregateOtherSegments } = require('./segment-reporting-calc');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const id = (n) => `00000000-0000-0000-0000-00000000000${n}`;

// ---- validateSegmentName ----

test('validateSegmentName trims and accepts a normal name', () => {
  assert.equal(validateSegmentName('  Retail  '), 'Retail');
});

test('validateSegmentName rejects empty, blank or over-length names', () => {
  // RED: before the length guard existed this threw a generic/incorrect error
  assert.throws(() => validateSegmentName(''), /segment name/i);
  assert.throws(() => validateSegmentName('   '), /segment name/i);
  assert.throws(() => validateSegmentName('x'.repeat(81)), /segment name/i);
  assert.throws(() => validateSegmentName(undefined), /segment name/i);
});

// ---- validateCostCenterIds ----

test('validateCostCenterIds dedupes and keeps order', () => {
  assert.deepEqual(validateCostCenterIds([id(1), id(2), id(1)], UUID), [id(1), id(2)]);
});

test('validateCostCenterIds treats missing input as an empty list', () => {
  assert.deepEqual(validateCostCenterIds(undefined, UUID), []);
  assert.deepEqual(validateCostCenterIds(null, UUID), []);
});

test('validateCostCenterIds rejects a non-list and a non-uuid entry', () => {
  assert.throws(() => validateCostCenterIds('not-a-list', UUID), /list/);
  assert.throws(() => validateCostCenterIds(['nope'], UUID), /Invalid cost centre/);
});

// ---- aggregateOtherSegments ----

const baseReport = () => ({
  currency: 'USD',
  from: '2026-01-01',
  to: '2026-12-31',
  combined: { revenue: 900, profit: 260, assets: 450 },
  total: { revenue: 1000, expenses: 735 }, // 1000 - 735 = 265 = 260 (segments) + 5 (unallocated)
  unallocated: { revenue: 10, expenses: 5, profit: 5, assets: 20 },
  segments: [
    { id: id(1), name: 'Retail', revenue: 600, expenses: 400, profit: 200, assets: 300, reportable: true },
    { id: id(2), name: 'Wholesale', revenue: 300, expenses: 250, profit: 50, assets: 150, reportable: true },
    { id: id(3), name: 'Catalog', revenue: 60, expenses: 55, profit: 5, assets: 20, reportable: false },
    { id: id(4), name: 'Kiosk', revenue: 30, expenses: 25, profit: 5, assets: 10, reportable: false },
  ],
});

test('aggregateOtherSegments keeps reportable segments and folds the rest into one line', () => {
  const result = aggregateOtherSegments(baseReport());
  assert.equal(result.segments.length, 2);
  assert.deepEqual(result.segments.map((s) => s.name), ['Retail', 'Wholesale']); // revenue descending
  assert.ok(result.other_segments);
  assert.equal(result.other_segments.name, 'All other segments');
  assert.equal(result.other_segments.count, 2);
  assert.deepEqual(result.other_segments.segment_ids, [id(3), id(4)]);
  assert.equal(result.other_segments.revenue, 90);
  assert.equal(result.other_segments.profit, 10);
});

test('aggregateOtherSegments reports foots_to_total true when reportable + other + unallocated matches the combined total', () => {
  // combined.revenue 1000 = reportable 900 + other 90 + unallocated 10
  const result = aggregateOtherSegments(baseReport());
  assert.equal(result.foots_to_total, true);
});

test('aggregateOtherSegments flags a report that does not foot', () => {
  const broken = baseReport();
  broken.total.revenue = 50; // deliberately wrong
  const result = aggregateOtherSegments(broken);
  assert.equal(result.foots_to_total, false);
});

test('aggregateOtherSegments returns other_segments null when every segment clears a 10% test', () => {
  const report = baseReport();
  report.segments = report.segments.filter((s) => s.reportable);
  const result = aggregateOtherSegments(report);
  assert.equal(result.other_segments, null);
  assert.equal(result.segments.length, 2);
});

test('aggregateOtherSegments rejects a missing report', () => {
  assert.throws(() => aggregateOtherSegments(null), /No report/);
});

test('aggregateOtherSegments tolerates a report with no segments at all', () => {
  const result = aggregateOtherSegments({ combined: {}, unallocated: {} });
  assert.deepEqual(result.segments, []);
  assert.equal(result.other_segments, null);
});
