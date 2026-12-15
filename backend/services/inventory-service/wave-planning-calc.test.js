// Tests for wave planning (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const { computeWaves } = require('./wave-planning-calc');

const CUT_10 = '2026-12-15T10:00:00Z';
const CUT_14 = '2026-12-15T14:00:00Z';

const order = (overrides) => ({
  id: 'O',
  cutOff: CUT_14,
  zone: 'Z1',
  priority: 1,
  lines: 1,
  units: 1,
  ...overrides,
});

test('groups orders into waves by earliest cut-off first, then zone', () => {
  const orders = [
    order({ id: 'A', priority: 1, lines: 3, units: 30, zone: 'Z1' }),
    order({ id: 'B', priority: 2, lines: 3, units: 30, zone: 'Z1' }),
    order({ id: 'C', priority: 1, lines: 2, units: 10, zone: 'Z2' }),
    order({ id: 'D', cutOff: CUT_10, priority: 1, lines: 2, units: 5, zone: 'Z1' }),
  ];

  const { waves, leftOut } = computeWaves(orders, { maxLines: 6, maxUnits: 100 });

  assert.deepEqual(leftOut, []);
  assert.deepEqual(
    waves.map((wave) => ({ waveNumber: wave.waveNumber, cutOff: wave.cutOff, zone: wave.zone, orderIds: wave.orders.map((row) => row.orderId) })),
    [
      { waveNumber: 1, cutOff: '2026-12-15T10:00:00.000Z', zone: 'Z1', orderIds: ['D'] },
      { waveNumber: 2, cutOff: '2026-12-15T14:00:00.000Z', zone: 'Z1', orderIds: ['A', 'B'] },
      { waveNumber: 3, cutOff: '2026-12-15T14:00:00.000Z', zone: 'Z2', orderIds: ['C'] },
    ],
  );
  assert.equal(waves[1].lines, 6);
  assert.equal(waves[1].units, 60);
});

test('packs whole orders in priority order and starts a new wave when the next order will not fit', () => {
  const orders = [
    order({ id: 'A', priority: 1, lines: 4, units: 10 }),
    order({ id: 'B', priority: 2, lines: 3, units: 10 }),
  ];

  const { waves, leftOut } = computeWaves(orders, { maxLines: 6, maxUnits: 100 });

  assert.deepEqual(leftOut, []);
  assert.deepEqual(waves.map((wave) => wave.orders), [
    [{ orderId: 'A', lines: 4, units: 10, partial: false }],
    [{ orderId: 'B', lines: 3, units: 10, partial: false }],
  ]);
});

test('respects the max units limit per wave', () => {
  const orders = [
    order({ id: 'A', lines: 1, units: 60 }),
    order({ id: 'B', lines: 1, units: 50 }),
  ];

  const { waves } = computeWaves(orders, { maxLines: 10, maxUnits: 100 });

  assert.deepEqual(waves.map((wave) => wave.orders.map((row) => row.orderId)), [['A'], ['B']]);
});

test('splits an order across waves only when it is flagged allowSplit', () => {
  const orders = [
    order({ id: 'A', priority: 1, lines: 4, units: 10 }),
    order({ id: 'C', priority: 2, lines: 4, units: 20, allowSplit: true }),
  ];

  const { waves, leftOut } = computeWaves(orders, { maxLines: 6, maxUnits: 100 });

  assert.deepEqual(leftOut, []);
  assert.deepEqual(waves.map((wave) => wave.orders), [
    [
      { orderId: 'A', lines: 4, units: 10, partial: false },
      { orderId: 'C', lines: 2, units: 10, partial: true },
    ],
    [{ orderId: 'C', lines: 2, units: 10, partial: true }],
  ]);
});

test('never leaves a split fragment with lines but no units', () => {
  const orders = [order({ id: 'C', lines: 4, units: 10, allowSplit: true })];

  const { waves } = computeWaves(orders, { maxLines: 2, maxUnits: 100 });

  assert.deepEqual(waves.map((wave) => wave.orders.map((row) => [row.lines, row.units])), [
    [[2, 5]],
    [[2, 5]],
  ]);
});

test('splits an order into three partial fragments when it spans three waves', () => {
  const orders = [order({ id: 'C', lines: 6, units: 6, allowSplit: true })];

  const { waves } = computeWaves(orders, { maxLines: 2, maxUnits: 100 });

  assert.equal(waves.length, 3);
  assert.deepEqual(waves.flatMap((wave) => wave.orders.map((row) => row.partial)), [true, true, true]);
  assert.equal(waves.reduce((sum, wave) => sum + wave.units, 0), 6);
});

test('does not pull a smaller later order ahead of a bigger one that did not fit', () => {
  const orders = [
    order({ id: 'A', priority: 1, lines: 4, units: 10 }),
    order({ id: 'B', priority: 2, lines: 3, units: 10 }),
    order({ id: 'C', priority: 3, lines: 1, units: 1 }),
  ];

  const { waves } = computeWaves(orders, { maxLines: 6, maxUnits: 100 });

  assert.deepEqual(waves.map((wave) => wave.orders.map((row) => row.orderId)), [['A'], ['B', 'C']]);
});

test('packs by priority even when the input is not sorted', () => {
  const orders = [
    order({ id: 'LOW', priority: 5, lines: 1, units: 1 }),
    order({ id: 'HIGH', priority: 1, lines: 1, units: 1 }),
  ];

  const { waves } = computeWaves(orders, { maxLines: 1, maxUnits: 100 });

  assert.deepEqual(waves.map((wave) => wave.orders.map((row) => row.orderId)), [['HIGH'], ['LOW']]);
});

test('treats the number 1 and the text "1" as the same order id', () => {
  const orders = [order({ id: 1 }), order({ id: '1' })];

  const { waves, leftOut } = computeWaves(orders, { maxLines: 6, maxUnits: 100 });

  assert.deepEqual(leftOut, [{ orderId: '1', reason: 'duplicate_order' }]);
  assert.deepEqual(waves.map((wave) => wave.orders.map((row) => row.orderId)), [[1]]);
});

test('leaves out a non-flagged order that is bigger than one wave', () => {
  const orders = [order({ id: 'A', lines: 7, units: 10 })];

  const { waves, leftOut } = computeWaves(orders, { maxLines: 6, maxUnits: 100 });

  assert.deepEqual(waves, []);
  assert.deepEqual(leftOut, [{ orderId: 'A', reason: 'exceeds_wave_capacity' }]);
});

test('leaves out invalid and duplicate orders with a reason', () => {
  const orders = [
    order({ id: 'NO_CUT', cutOff: null }),
    order({ id: 'NO_ZONE', zone: '  ' }),
    order({ id: 'NEG_LINES', lines: -1 }),
    order({ id: 'EMPTY', lines: 0, units: 0 }),
    order({ id: 'NO_PRIORITY', priority: undefined }),
    order({ id: 'K', lines: 1 }),
    order({ id: 'K', lines: 2 }),
  ];

  const { waves, leftOut } = computeWaves(orders, { maxLines: 6, maxUnits: 100 });

  const reasons = Object.fromEntries(leftOut.map((row) => [row.orderId, row.reason]));
  assert.deepEqual(reasons, {
    NO_CUT: 'missing_cutoff',
    NO_ZONE: 'missing_zone',
    NEG_LINES: 'invalid_lines',
    EMPTY: 'empty_order',
    NO_PRIORITY: 'invalid_priority',
    K: 'duplicate_order',
  });
  assert.deepEqual(waves.flatMap((wave) => wave.orders.map((row) => row.orderId)), ['K']);
});

test('returns an empty plan when there are no orders', () => {
  assert.deepEqual(computeWaves([], { maxLines: 5, maxUnits: 5 }), { waves: [], leftOut: [] });
});

test('rejects capacity options that are not whole numbers of one or more', () => {
  assert.throws(() => computeWaves([], { maxLines: 0, maxUnits: 10 }), TypeError);
  assert.throws(() => computeWaves([], { maxLines: 5 }), TypeError);
  assert.throws(() => computeWaves([], { maxLines: 5, maxUnits: 2.5 }), TypeError);
});
