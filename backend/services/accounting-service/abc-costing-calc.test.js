// Tests for the activity-based costing allocation (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const { computeAbc } = require('./abc-costing-calc');

test('allocates each activity pool to cost objects by driver units', () => {
  const result = computeAbc([
    {
      id: 'setup',
      name: 'Machine setups',
      poolAmount: 1000,
      drivers: [
        { costObject: 'Product A', units: 30 },
        { costObject: 'Product B', units: 10 },
      ],
    },
  ]);

  const setup = result.activities[0];
  assert.equal(setup.rate, 25);
  assert.equal(setup.totalUnits, 40);
  assert.deepEqual(setup.allocations, [
    { costObject: 'Product A', units: 30, amount: 750 },
    { costObject: 'Product B', units: 10, amount: 250 },
  ]);
  assert.equal(setup.unallocated, 0);
  assert.deepEqual(result.errors, []);
});

test('sums allocations across activities per cost object', () => {
  const result = computeAbc([
    { id: 'a', name: 'Inspections', poolAmount: 200, drivers: [{ costObject: 'Product A', units: 2 }, { costObject: 'Product B', units: 2 }] },
    { id: 'b', name: 'Packing', poolAmount: 300, drivers: [{ costObject: 'Product A', units: 1 }, { costObject: 'Product B', units: 2 }] },
  ]);

  assert.deepEqual(result.objects, [
    { costObject: 'Product A', total: 200 },
    { costObject: 'Product B', total: 100 + 200 },
  ]);
});

test('keeps allocated plus unallocated equal to the pool when rounding is needed', () => {
  const result = computeAbc([
    { id: 'r', name: 'Receiving', poolAmount: 100, drivers: [
      { costObject: 'X', units: 1 },
      { costObject: 'Y', units: 1 },
      { costObject: 'Z', units: 1 },
    ] },
  ]);

  const total = result.activities[0].allocations.reduce((sum, row) => sum + row.amount, 0);
  assert.equal(Math.round(total * 100) / 100, 100);
  assert.equal(result.activities[0].unallocated, 0);
});

test('reports the pool as unallocated when an activity has no driver volume', () => {
  const result = computeAbc([
    { id: 'n', name: 'Quality checks', poolAmount: 500, drivers: [] },
  ]);

  assert.equal(result.activities[0].rate, 0);
  assert.equal(result.activities[0].unallocated, 500);
  assert.equal(result.errors.length, 1);
  assert.match(result.errors[0], /no driver volume/);
});

test('rejects negative or non-finite pools and units', () => {
  const result = computeAbc([
    { id: 'bad', name: 'Bad', poolAmount: -5, drivers: [{ costObject: 'A', units: 1 }] },
    { id: 'nan', name: 'NaN units', poolAmount: 10, drivers: [{ costObject: 'A', units: Number.NaN }] },
  ]);

  assert.equal(result.errors.length, 2);
  assert.match(result.errors[0], /pool must be a number of zero or more/);
  assert.match(result.errors[1], /units must be a number of zero or more/);
});

test('returns empty results for no activities', () => {
  assert.deepEqual(computeAbc([]), { activities: [], objects: [], errors: [] });
});
