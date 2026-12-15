const test = require('node:test');
const assert = require('node:assert/strict');
const { planSlotting } = require('./slotting-calc');

test('puts the fastest mover in the closest slot', () => {
  const plan = planSlotting(
    [
      { sku: 'SLOW', velocity: 2, size: 10 },
      { sku: 'FAST', velocity: 50, size: 10 }
    ],
    [
      { id: 'far', capacity: 100, distance: 40 },
      { id: 'near', capacity: 100, distance: 5 }
    ]
  );

  assert.deepEqual(plan.assignments, [
    { sku: 'FAST', slot_id: 'near', velocity: 50, distance: 5 },
    { sku: 'SLOW', slot_id: 'far', velocity: 2, distance: 40 }
  ]);
  assert.deepEqual(plan.unplaced, []);
});

test('skips slots too small for the SKU and uses the closest one that fits', () => {
  const plan = planSlotting(
    [{ sku: 'BIG', velocity: 10, size: 60 }],
    [
      { id: 'near-small', capacity: 30, distance: 2 },
      { id: 'far-large', capacity: 80, distance: 20 }
    ]
  );

  assert.deepEqual(plan.assignments, [
    { sku: 'BIG', slot_id: 'far-large', velocity: 10, distance: 20 }
  ]);
});

test('reports a SKU that is larger than every slot as too_large', () => {
  const plan = planSlotting(
    [{ sku: 'PALLET', velocity: 9, size: 500 }],
    [{ id: 'bin-1', capacity: 100, distance: 1 }]
  );

  assert.deepEqual(plan.assignments, []);
  assert.deepEqual(plan.unplaced, [{ sku: 'PALLET', reason: 'too_large' }]);
});

test('reports a SKU as no_free_slot when every fitting slot is taken', () => {
  const plan = planSlotting(
    [
      { sku: 'A', velocity: 9, size: 10 },
      { sku: 'B', velocity: 1, size: 10 }
    ],
    [{ id: 'only', capacity: 10, distance: 3 }]
  );

  assert.deepEqual(plan.assignments, [{ sku: 'A', slot_id: 'only', velocity: 9, distance: 3 }]);
  assert.deepEqual(plan.unplaced, [{ sku: 'B', reason: 'no_free_slot' }]);
});

test('breaks velocity ties by SKU code and distance ties by slot id', () => {
  const plan = planSlotting(
    [
      { sku: 'Z', velocity: 5, size: 1 },
      { sku: 'A', velocity: 5, size: 1 }
    ],
    [
      { id: 'b', capacity: 10, distance: 4 },
      { id: 'a', capacity: 10, distance: 4 }
    ]
  );

  assert.deepEqual(plan.assignments.map((a) => [a.sku, a.slot_id]), [['A', 'a'], ['Z', 'b']]);
});

test('does not mutate the inputs', () => {
  const skus = [{ sku: 'A', velocity: 1, size: 1 }];
  const slots = [{ id: 's', capacity: 5, distance: 1 }];
  const snapshot = JSON.stringify({ skus, slots });

  planSlotting(skus, slots);

  assert.equal(JSON.stringify({ skus, slots }), snapshot);
});

test('rejects a negative velocity, non-positive size or negative distance', () => {
  assert.throws(() => planSlotting([{ sku: 'A', velocity: -1, size: 1 }], []), TypeError);
  assert.throws(() => planSlotting([{ sku: 'A', velocity: 1, size: 0 }], []), TypeError);
  assert.throws(() => planSlotting([], [{ id: 's', capacity: 1, distance: -3 }]), TypeError);
});
