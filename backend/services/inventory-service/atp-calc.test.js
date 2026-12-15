const test = require('node:test');
const assert = require('node:assert/strict');
const { promiseQuantity, planSplitShipments } = require('./atp-calc');

const TODAY = '2026-12-15';

test('promises the full quantity on today when stock on hand covers it', () => {
  // Arrange
  const input = { today: TODAY, onHand: 10, receipts: [], commitments: [], quantity: 6 };

  // Act
  const result = promiseQuantity(input);

  // Assert
  assert.deepEqual(result, { status: 'promised', requested_qty: 6, promised_qty: 6, promised_date: TODAY, shortfall: 0 });
});

test('promises the full quantity on the date a receipt makes it available', () => {
  const result = promiseQuantity({
    today: TODAY, onHand: 0, quantity: 10,
    receipts: [{ date: '2026-12-20', quantity: 10 }],
    commitments: []
  });

  assert.equal(result.status, 'promised');
  assert.equal(result.promised_date, '2026-12-20');
  assert.equal(result.promised_qty, 10);
});

test('respects committed orders that are due before the new promise date', () => {
  // 8 on hand, 5 already committed for 16 Dec, 10 more arrive 22 Dec.
  const result = promiseQuantity({
    today: TODAY, onHand: 8, quantity: 10,
    receipts: [{ date: '2026-12-22', quantity: 10 }],
    commitments: [{ due_date: '2026-12-16', quantity: 5 }]
  });

  // Today only 8 are free, and 5 of those are gone on 16 Dec, so 10 is first safe on 22 Dec.
  assert.equal(result.status, 'promised');
  assert.equal(result.promised_date, '2026-12-22');
});

test('does not promise on a date that would starve a later committed order', () => {
  // 10 on hand today, a 10-unit order due 30 Dec. Promising 6 today would leave only 4 for it.
  const result = promiseQuantity({
    today: TODAY, onHand: 10, quantity: 6,
    receipts: [],
    commitments: [{ due_date: '2026-12-30', quantity: 10 }]
  });

  assert.equal(result.status, 'none');
  assert.equal(result.promised_qty, 0);
  assert.equal(result.promised_date, null);
});

test('promises a partial quantity with its date when the full quantity never becomes free', () => {
  const result = promiseQuantity({
    today: TODAY, onHand: 5, quantity: 20,
    receipts: [{ date: '2026-12-18', quantity: 10 }],
    commitments: []
  });

  assert.deepEqual(result, {
    status: 'partial', requested_qty: 20, promised_qty: 15, promised_date: '2026-12-18', shortfall: 5
  });
});

test('reports none when nothing is free at any date', () => {
  const result = promiseQuantity({ today: TODAY, onHand: 0, quantity: 3, receipts: [], commitments: [] });

  assert.equal(result.status, 'none');
  assert.equal(result.promised_qty, 0);
  assert.equal(result.shortfall, 3);
});

test('treats overdue receipts and commitments as happening today', () => {
  const result = promiseQuantity({
    today: TODAY, onHand: 4, quantity: 4,
    receipts: [{ date: '2026-12-01', quantity: 2 }],
    commitments: [{ due_date: '2026-12-02', quantity: 2 }]
  });

  assert.equal(result.status, 'promised');
  assert.equal(result.promised_date, TODAY);
});

test('rejects bad input with a user-facing status 400 error', () => {
  assert.throws(() => promiseQuantity({ today: TODAY, onHand: -1, quantity: 1 }), { status: 400 });
  assert.throws(() => promiseQuantity({ today: TODAY, onHand: 1, quantity: 0 }), { status: 400 });
  assert.throws(() => promiseQuantity({ today: '15/12/2026', onHand: 1, quantity: 1 }), { status: 400 });
  assert.throws(() => promiseQuantity({ today: TODAY, onHand: 1, quantity: 1, receipts: [{ date: TODAY, quantity: NaN }] }), { status: 400 });
});

test('split plan ships each part when its stock arrives and never exceeds the line quantity', () => {
  const plan = planSplitShipments({
    today: TODAY,
    onHand: { itemA: 4 },
    receipts: [{ item_id: 'itemA', date: '2026-12-20', quantity: 6 }],
    commitments: [],
    lines: [{ line_id: 'L1', item_id: 'itemA', quantity: 10 }]
  });

  assert.deepEqual(plan.parts, [
    { line_id: 'L1', item_id: 'itemA', quantity: 4, ship_date: TODAY },
    { line_id: 'L1', item_id: 'itemA', quantity: 6, ship_date: '2026-12-20' }
  ]);
  assert.deepEqual(plan.unfilled, []);
  const shipped = plan.parts.reduce((sum, part) => sum + part.quantity, 0);
  assert.equal(shipped, 10);
});

test('split plan reports the unfilled remainder with no date when supply runs out', () => {
  const plan = planSplitShipments({
    today: TODAY,
    onHand: { itemA: 3 },
    receipts: [],
    commitments: [],
    lines: [{ line_id: 'L1', item_id: 'itemA', quantity: 5 }]
  });

  assert.deepEqual(plan.parts, [{ line_id: 'L1', item_id: 'itemA', quantity: 3, ship_date: TODAY }]);
  assert.deepEqual(plan.unfilled, [{ line_id: 'L1', item_id: 'itemA', quantity: 2 }]);
});

test('split plan serves committed orders first, earliest due date first', () => {
  const plan = planSplitShipments({
    today: TODAY,
    onHand: { itemA: 5 },
    receipts: [{ item_id: 'itemA', date: '2026-12-25', quantity: 5 }],
    commitments: [{ item_id: 'itemA', due_date: '2026-12-16', quantity: 5 }],
    lines: [{ line_id: 'L1', item_id: 'itemA', quantity: 5 }]
  });

  // The 16 Dec commitment takes today's stock, so the new line waits for the 25 Dec receipt.
  assert.deepEqual(plan.parts, [{ line_id: 'L1', item_id: 'itemA', quantity: 5, ship_date: '2026-12-25' }]);
});

test('split plan keeps items separate and merges parts on the same date', () => {
  const plan = planSplitShipments({
    today: TODAY,
    onHand: { itemA: 2, itemB: 1 },
    receipts: [{ item_id: 'itemA', date: TODAY, quantity: 3 }],
    commitments: [],
    lines: [
      { line_id: 'L1', item_id: 'itemA', quantity: 4 },
      { line_id: 'L2', item_id: 'itemB', quantity: 1 }
    ]
  });

  assert.deepEqual(plan.parts, [
    { line_id: 'L1', item_id: 'itemA', quantity: 4, ship_date: TODAY },
    { line_id: 'L2', item_id: 'itemB', quantity: 1, ship_date: TODAY }
  ]);
  assert.deepEqual(plan.unfilled, []);
});
