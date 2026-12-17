const test = require('node:test');
const assert = require('node:assert/strict');
const { planCrossDock } = require('./cross-dock-calc');

test('sends receipt straight to dispatch when outbound need covers it', () => {
  // Arrange
  const inbound = [{ id: 'in-1', sku: 'A', qty: 10 }];
  const outbound = [{ id: 'out-1', sku: 'A', qty: 10 }];

  // Act
  const plan = planCrossDock(inbound, outbound);

  // Assert
  assert.deepEqual(plan.dispatch, [{ inbound_id: 'in-1', outbound_id: 'out-1', sku: 'A', qty: 10 }]);
  assert.deepEqual(plan.putaway, []);
  assert.deepEqual(plan.unmet, []);
});

test('reports leftover receipt quantity for putaway', () => {
  const plan = planCrossDock(
    [{ id: 'in-1', sku: 'A', qty: 15 }],
    [{ id: 'out-1', sku: 'A', qty: 6 }]
  );

  assert.deepEqual(plan.dispatch, [{ inbound_id: 'in-1', outbound_id: 'out-1', sku: 'A', qty: 6 }]);
  assert.deepEqual(plan.putaway, [{ inbound_id: 'in-1', sku: 'A', qty: 9 }]);
  assert.deepEqual(plan.unmet, []);
});

test('never matches a receipt to an outbound line for another SKU', () => {
  const plan = planCrossDock(
    [{ id: 'in-1', sku: 'A', qty: 5 }],
    [{ id: 'out-1', sku: 'B', qty: 5 }]
  );

  assert.deepEqual(plan.dispatch, []);
  assert.deepEqual(plan.putaway, [{ inbound_id: 'in-1', sku: 'A', qty: 5 }]);
  assert.deepEqual(plan.unmet, [{ outbound_id: 'out-1', sku: 'B', qty: 5 }]);
});

test('fills the earliest due outbound line first', () => {
  const plan = planCrossDock(
    [{ id: 'in-1', sku: 'A', qty: 4 }],
    [
      { id: 'out-late', sku: 'A', qty: 4, due: '2026-12-20' },
      { id: 'out-early', sku: 'A', qty: 4, due: '2026-12-16' }
    ]
  );

  assert.deepEqual(plan.dispatch, [{ inbound_id: 'in-1', outbound_id: 'out-early', sku: 'A', qty: 4 }]);
  assert.deepEqual(plan.unmet, [{ outbound_id: 'out-late', sku: 'A', qty: 4 }]);
});

test('splits one receipt across several outbound lines in due order', () => {
  const plan = planCrossDock(
    [{ id: 'in-1', sku: 'A', qty: 7 }],
    [
      { id: 'out-2', sku: 'A', qty: 5, due: '2026-12-18' },
      { id: 'out-1', sku: 'A', qty: 5, due: '2026-12-17' }
    ]
  );

  assert.deepEqual(plan.dispatch, [
    { inbound_id: 'in-1', outbound_id: 'out-1', sku: 'A', qty: 5 },
    { inbound_id: 'in-1', outbound_id: 'out-2', sku: 'A', qty: 2 }
  ]);
  assert.deepEqual(plan.unmet, [{ outbound_id: 'out-2', sku: 'A', qty: 3 }]);
  assert.deepEqual(plan.putaway, []);
});

test('does not mutate the input arrays or objects', () => {
  const inbound = [{ id: 'in-1', sku: 'A', qty: 3 }];
  const outbound = [{ id: 'out-1', sku: 'A', qty: 5 }];
  const snapshot = JSON.stringify({ inbound, outbound });

  planCrossDock(inbound, outbound);

  assert.equal(JSON.stringify({ inbound, outbound }), snapshot);
});

test('rejects a non-positive or non-numeric quantity', () => {
  assert.throws(() => planCrossDock([{ id: 'in-1', sku: 'A', qty: 0 }], []), TypeError);
  assert.throws(() => planCrossDock([], [{ id: 'out-1', sku: 'A', qty: -2 }]), TypeError);
  assert.throws(() => planCrossDock([{ id: 'in-1', sku: 'A', qty: 'ten' }], []), TypeError);
});

test('rejects a line without an id or SKU', () => {
  assert.throws(() => planCrossDock([{ id: '', sku: 'A', qty: 1 }], []), TypeError);
  assert.throws(() => planCrossDock([{ id: 'in-1', sku: '', qty: 1 }], []), TypeError);
});
