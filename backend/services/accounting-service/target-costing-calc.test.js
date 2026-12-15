const test = require('node:test');
const assert = require('node:assert/strict');
const { backIntoTargetCost, costGap, evaluateTargetCost } = require('./target-costing-calc');

test('backs into the target cost from price and margin', () => {
  // Arrange: $100 price, 30% margin wanted
  // Act
  const result = backIntoTargetCost({ targetPrice: 100, targetMarginPct: 30 });
  // Assert: cost can be at most $70 to leave a 30% margin
  assert.deepEqual(result, { targetPrice: 100, targetMarginPct: 30, targetCost: 70 });
});

test('0% margin means the target cost equals the price', () => {
  const result = backIntoTargetCost({ targetPrice: 50, targetMarginPct: 0 });
  assert.equal(result.targetCost, 50);
});

test('100% margin means the target cost is zero', () => {
  const result = backIntoTargetCost({ targetPrice: 50, targetMarginPct: 100 });
  assert.equal(result.targetCost, 0);
});

test('rejects a margin below 0% or above 100%', () => {
  assert.throws(() => backIntoTargetCost({ targetPrice: 50, targetMarginPct: -1 }), { status: 400 });
  assert.throws(() => backIntoTargetCost({ targetPrice: 50, targetMarginPct: 101 }), { status: 400 });
});

test('rejects a price that is zero, negative or not a number', () => {
  assert.throws(() => backIntoTargetCost({ targetPrice: 0, targetMarginPct: 10 }), { status: 400 });
  assert.throws(() => backIntoTargetCost({ targetPrice: -5, targetMarginPct: 10 }), { status: 400 });
  assert.throws(() => backIntoTargetCost({ targetPrice: NaN, targetMarginPct: 10 }), { status: 400 });
  assert.throws(() => backIntoTargetCost({ targetPrice: 'abc', targetMarginPct: 10 }), { status: 400 });
});

test('rounds the target cost to 4 decimal places', () => {
  const result = backIntoTargetCost({ targetPrice: 19.99, targetMarginPct: 33 });
  assert.equal(result.targetCost, round4(19.99 * 0.67));
  function round4(value) { return Math.round(value * 10000) / 10000; }
});

test('reports a positive gap when the actual cost is above the target', () => {
  const result = costGap({ targetCost: 70, actualCost: 82 });
  assert.equal(result.gap, 12);
  assert.equal(result.status, 'over_target');
  assert.equal(result.gapPct, round2((12 / 70) * 100));
  function round2(value) { return Math.round(value * 100) / 100; }
});

test('reports a negative gap when the actual cost already beats the target', () => {
  const result = costGap({ targetCost: 70, actualCost: 55 });
  assert.equal(result.gap, -15);
  assert.equal(result.status, 'under_target');
});

test('reports on_target when the actual cost exactly matches the target', () => {
  const result = costGap({ targetCost: 70, actualCost: 70 });
  assert.equal(result.gap, 0);
  assert.equal(result.status, 'on_target');
});

test('gap percent is null when the target cost is zero, instead of dividing by zero', () => {
  const result = costGap({ targetCost: 0, actualCost: 5 });
  assert.equal(result.gap, 5);
  assert.equal(result.gapPct, null);
  assert.equal(result.status, 'over_target');
});

test('allows a zero actual cost (a brand new item with no cost recorded yet)', () => {
  const result = costGap({ targetCost: 70, actualCost: 0 });
  assert.equal(result.gap, -70);
  assert.equal(result.status, 'under_target');
});

test('rejects a negative actual or target cost', () => {
  assert.throws(() => costGap({ targetCost: -1, actualCost: 5 }), { status: 400 });
  assert.throws(() => costGap({ targetCost: 5, actualCost: -1 }), { status: 400 });
});

test('evaluateTargetCost runs both steps together', () => {
  const result = evaluateTargetCost({ targetPrice: 100, targetMarginPct: 40, actualCost: 65 });
  assert.equal(result.targetCost, 60);
  assert.equal(result.gap, 5);
  assert.equal(result.status, 'over_target');
});

test('evaluateTargetCost at the 100% margin edge: any actual cost above zero is over target', () => {
  const result = evaluateTargetCost({ targetPrice: 40, targetMarginPct: 100, actualCost: 1 });
  assert.equal(result.targetCost, 0);
  assert.equal(result.gap, 1);
  assert.equal(result.status, 'over_target');
  assert.equal(result.gapPct, null);
});

test('evaluateTargetCost at the 0% margin edge: cost under price is under target', () => {
  const result = evaluateTargetCost({ targetPrice: 40, targetMarginPct: 0, actualCost: 40 });
  assert.equal(result.targetCost, 40);
  assert.equal(result.gap, 0);
  assert.equal(result.status, 'on_target');
});
