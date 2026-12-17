// Tests for returns-calc.js. Run: node --test returns-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  daysBetween,
  chooseDisposition,
  restockingFeePct,
  proposeRefund,
  returnAnalytics,
  normaliseDispositionRule,
  normaliseFeeRule,
  receivedQty,
  DISPOSITIONS
} = require('./returns-calc');

const line = (overrides = {}) => ({
  id: 'l1',
  item_id: 'i1',
  reason: 'changed_mind',
  condition: 'new',
  quantity: 2,
  received: 1,
  unit_price: 50,
  amount_paid: 100,
  already_refunded: 0,
  missing_parts_deduction: 0,
  sold_on: '2026-12-01',
  ...overrides
});

const settings = { return_window_days: 30 };

// ---------------------------------------------------------------- dates

test('daysBetween counts whole days and never goes negative', () => {
  assert.equal(daysBetween('2026-12-01', '2026-12-11'), 10);
  assert.equal(daysBetween('2026-12-11', '2026-12-01'), 0);
  assert.throws(() => daysBetween('2026-13-01', '2026-12-01'), TypeError);
});

// ---------------------------------------------------------------- disposition

test('dispositions are exactly the values the live inventory.rma_dispose accepts', () => {
  assert.deepEqual([...DISPOSITIONS].sort(), ['refurbish', 'restock', 'return_to_vendor', 'scrap']);
});

test('default disposition by condition', () => {
  assert.equal(chooseDisposition({ condition: 'new', days: 5 }, []).disposition, 'restock');
  assert.equal(chooseDisposition({ condition: 'opened', days: 5 }, []).disposition, 'restock');
  assert.equal(chooseDisposition({ condition: 'damaged', days: 5 }, []).disposition, 'refurbish');
  assert.equal(chooseDisposition({ condition: 'defective', days: 5 }, []).disposition, 'return_to_vendor');
  assert.equal(chooseDisposition({ condition: 'missing_parts', days: 5 }, []).disposition, 'refurbish');
  assert.equal(chooseDisposition({ condition: 'new', days: 5 }, []).rule_id, null);
});

test('tenant rule beats default; category rule beats generic; narrower day band wins', () => {
  const rules = [
    { id: 'generic', condition: 'damaged', category_id: null, min_days: 0, max_days: null, disposition: 'scrap', priority: 100 },
    { id: 'cat', condition: 'damaged', category_id: 'c1', min_days: 0, max_days: null, disposition: 'return_to_vendor', priority: 100 },
    { id: 'narrow', condition: 'damaged', category_id: null, min_days: 0, max_days: 7, disposition: 'refurbish', priority: 100 }
  ];
  assert.equal(chooseDisposition({ condition: 'damaged', days: 20, category_id: null }, rules).rule_id, 'generic');
  assert.equal(chooseDisposition({ condition: 'damaged', days: 3, category_id: null }, rules).rule_id, 'narrow');
  assert.equal(chooseDisposition({ condition: 'damaged', days: 3, category_id: 'c1' }, rules).rule_id, 'cat');
});

test('day band edges are inclusive and priority breaks ties', () => {
  const rules = [
    { id: 'b', condition: 'new', min_days: 0, max_days: 14, disposition: 'refurbish', priority: 20 },
    { id: 'a', condition: 'new', min_days: 0, max_days: 14, disposition: 'restock', priority: 10 }
  ];
  assert.equal(chooseDisposition({ condition: 'new', days: 14 }, rules).rule_id, 'a');
  assert.equal(chooseDisposition({ condition: 'new', days: 15 }, rules).rule_id, null);
});

test('unknown condition is rejected', () => {
  assert.throws(() => chooseDisposition({ condition: 'shiny', days: 1 }, []), TypeError);
});

test('rule normalisers validate input', () => {
  assert.deepEqual(normaliseDispositionRule({ condition: 'opened', disposition: 'refurbish', max_days: 10 }), {
    condition: 'opened', category_id: null, min_days: 0, max_days: 10, disposition: 'refurbish', priority: 100
  });
  assert.throws(() => normaliseDispositionRule({ condition: 'opened', disposition: 'burn' }), TypeError);
  assert.throws(() => normaliseDispositionRule({ condition: 'opened', disposition: 'restock_open_box' }), TypeError);
  assert.throws(() => normaliseDispositionRule({ condition: 'opened', disposition: 'scrap', min_days: 10, max_days: 5 }), TypeError);
  assert.deepEqual(normaliseFeeRule({ condition: 'opened', fee_pct: 12.5 }), {
    condition: 'opened', category_id: null, min_days: 0, max_days: null, fee_pct: 12.5, priority: 100
  });
  assert.throws(() => normaliseFeeRule({ condition: 'opened', fee_pct: 120 }), TypeError);
  assert.throws(() => normaliseFeeRule({ condition: 'opened', fee_pct: -1 }), TypeError);
});

// ---------------------------------------------------------------- fees

test('default fee percentages and waivers', () => {
  assert.equal(restockingFeePct({ condition: 'new', days: 5, reason: 'changed_mind' }, []).fee_pct, 0);
  assert.equal(restockingFeePct({ condition: 'opened', days: 5, reason: 'changed_mind' }, []).fee_pct, 15);
  assert.equal(restockingFeePct({ condition: 'damaged', days: 5, reason: 'changed_mind' }, []).fee_pct, 25);
  const defective = restockingFeePct({ condition: 'defective', days: 5, reason: 'changed_mind' }, [{ condition: 'defective', fee_pct: 50 }]);
  assert.equal(defective.fee_pct, 0);
  assert.equal(defective.waived, true);
  const wrong = restockingFeePct({ condition: 'opened', days: 5, reason: 'wrong_item' }, []);
  assert.equal(wrong.fee_pct, 0);
  assert.equal(wrong.waived, true);
});

test('tenant fee rule by days since sale', () => {
  const rules = [
    { id: 'early', condition: 'opened', min_days: 0, max_days: 14, fee_pct: 10 },
    { id: 'late', condition: 'opened', min_days: 15, max_days: null, fee_pct: 20 },
    { id: 'any', condition: null, min_days: 0, max_days: null, fee_pct: 5, priority: 200 }
  ];
  assert.equal(restockingFeePct({ condition: 'opened', days: 14, reason: 'changed_mind' }, rules).fee_pct, 10);
  assert.equal(restockingFeePct({ condition: 'opened', days: 15, reason: 'changed_mind' }, rules).fee_pct, 20);
  assert.equal(restockingFeePct({ condition: 'damaged', days: 2, reason: 'changed_mind' }, rules).fee_pct, 5);
});

// ---------------------------------------------------------------- refund

test('refund = price x qty - fee - deduction', () => {
  const result = proposeRefund({
    lines: [line({ condition: 'opened', received: 2, missing_parts_deduction: 4 })],
    settings,
    feeRules: [],
    receivedOn: '2026-12-05'
  });
  const [l] = result.lines;
  assert.equal(l.gross, 100);
  assert.equal(l.fee_pct, 15);
  assert.equal(l.restocking_fee, 15);
  assert.equal(l.missing_parts_deduction, 4);
  assert.equal(l.refund, 81);
  assert.equal(result.total_refund, 81);
});

test('refund never exceeds amount paid (less already refunded)', () => {
  const result = proposeRefund({
    lines: [line({ unit_price: 80, received: 2, amount_paid: 120, already_refunded: 30 })],
    settings,
    feeRules: [],
    receivedOn: '2026-12-05'
  });
  assert.equal(result.lines[0].gross, 160);
  assert.equal(result.lines[0].refund, 90);
  assert.equal(result.lines[0].capped, true);
  assert.ok(result.total_refund <= result.total_paid);
});

test('refund never goes below zero when deduction exceeds value', () => {
  const result = proposeRefund({
    lines: [line({ condition: 'missing_parts', missing_parts_deduction: 500 })],
    settings,
    feeRules: [],
    receivedOn: '2026-12-05'
  });
  assert.equal(result.lines[0].refund, 0);
});

test('defective waives the fee even when a rule says otherwise', () => {
  const result = proposeRefund({
    lines: [line({ condition: 'defective' })],
    settings,
    feeRules: [{ condition: 'defective', fee_pct: 30 }],
    receivedOn: '2026-12-05'
  });
  assert.equal(result.lines[0].restocking_fee, 0);
  assert.equal(result.lines[0].fee_waived, true);
  assert.equal(result.lines[0].refund, 50);
});

test('beyond the return window the line refund is zero and flagged', () => {
  const result = proposeRefund({
    lines: [line({ sold_on: '2026-10-01' })],
    settings,
    feeRules: [],
    receivedOn: '2026-12-05'
  });
  assert.equal(result.lines[0].outside_window, true);
  assert.equal(result.lines[0].refund, 0);
  assert.equal(result.total_refund, 0);
  assert.ok(result.warnings.length > 0);
});

test('last day of the window still refunds', () => {
  const result = proposeRefund({
    lines: [line({ sold_on: '2026-11-05' })],
    settings,
    feeRules: [],
    receivedOn: '2026-12-05'
  });
  assert.equal(result.lines[0].days_since_sale, 30);
  assert.equal(result.lines[0].outside_window, false);
  assert.equal(result.lines[0].refund, 50);
});

test('uninspected lines cannot be proposed', () => {
  assert.throws(() => proposeRefund({
    lines: [line({ condition: null })], settings, feeRules: [], receivedOn: '2026-12-05'
  }), TypeError);
});

test('only what was received is refunded; lines with nothing received are left out', () => {
  assert.equal(receivedQty({ received: 3 }), 3);
  assert.throws(() => receivedQty({ received: -1 }), TypeError);
  assert.throws(() => receivedQty({ received: 1.5 }), TypeError);
  const result = proposeRefund({
    lines: [line({ id: 'got', received: 1 }), line({ id: 'none', received: 0, condition: null })],
    settings, feeRules: [], receivedOn: '2026-12-05'
  });
  assert.deepEqual(result.lines.map((l) => l.line_id), ['got']);
  assert.equal(result.lines[0].qty_received, 1);
  assert.throws(() => proposeRefund({
    lines: [line({ received: 0 })], settings, feeRules: [], receivedOn: '2026-12-05'
  }), /Nothing was received/);
});

test('amount paid defaults to the price of what came back', () => {
  const result = proposeRefund({
    lines: [line({ unit_price: 12.5, received: 2, amount_paid: null })], settings, feeRules: [], receivedOn: '2026-12-05'
  });
  assert.equal(result.lines[0].paid_remaining, 25);
  assert.equal(result.lines[0].refund, 25);
});

test('rounds to cents without float drift', () => {
  const result = proposeRefund({
    lines: [
      line({ id: 'a', unit_price: 0.1, quantity: 3, received: 3, amount_paid: 0.3 }),
      line({ id: 'b', condition: 'opened', unit_price: 19.99, quantity: 3, received: 3, amount_paid: 59.97 })
    ],
    settings,
    feeRules: [],
    receivedOn: '2026-12-05'
  });
  assert.equal(result.lines[0].gross, 0.3);
  assert.equal(result.lines[0].refund, 0.3);
  assert.equal(result.lines[1].gross, 59.97);
  assert.equal(result.lines[1].restocking_fee, 9);
  assert.equal(result.lines[1].refund, 50.97);
  assert.equal(result.total_refund, 51.27);
});

// ---------------------------------------------------------------- analytics

test('analytics groups by reason, item, supplier and month, and ranks return rate', () => {
  const returned = [
    { reason: 'defective', item_id: 'i1', supplier_id: 's1', date: '2026-11-03', qty: 2, value: 40 },
    { reason: 'defective', item_id: 'i2', supplier_id: 's1', date: '2026-12-01', qty: 1, value: 10.1 },
    { reason: 'changed_mind', item_id: 'i1', supplier_id: 's1', date: '2026-12-02', qty: 1, value: 20.2 },
    { reason: 'wrong_item', item_id: 'i3', supplier_id: null, date: '2026-12-02', qty: 1, value: 5 }
  ];
  const sold = [{ item_id: 'i1', qty: 30 }, { item_id: 'i2', qty: 2 }];
  const out = returnAnalytics({ returned, sold, top: 10 });

  assert.deepEqual(out.by_reason[0], { key: 'defective', lines: 2, qty: 3, value: 50.1 });
  assert.equal(out.by_item.find((r) => r.key === 'i1').qty, 3);
  assert.equal(out.by_supplier.find((r) => r.key === 's1').value, 70.3);
  assert.equal(out.by_supplier.find((r) => r.key === null).qty, 1);
  assert.deepEqual(out.by_period.map((r) => r.key), ['2026-11', '2026-12']);
  assert.equal(out.totals.qty, 5);
  assert.equal(out.totals.value, 75.3);

  // i2: 1/2 = 0.5; i1: 3/30 = 0.1; i3: no sales -> rate null, listed last
  assert.deepEqual(out.top_return_rate.map((r) => r.item_id), ['i2', 'i1', 'i3']);
  assert.equal(out.top_return_rate[0].return_rate, 0.5);
  assert.equal(out.top_return_rate[2].return_rate, null);
  assert.equal(out.top_return_rate[2].no_sales, true);
});

test('analytics with nothing returned is empty, not an error', () => {
  const out = returnAnalytics({ returned: [], sold: [], top: 5 });
  assert.deepEqual(out.by_reason, []);
  assert.deepEqual(out.top_return_rate, []);
  assert.equal(out.totals.value, 0);
});
