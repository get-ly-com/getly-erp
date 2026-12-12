import { test } from 'node:test';
import assert from 'node:assert/strict';
import { describeChecks, dueLabel, reasonText } from '@/lib/orderChecks';

// evaluated_data exactly as 4610 wrote it for a 6,000 USD order with no customer and no lines (dry run 2026-12-12)
const big = {
  items: [], stock: { cost: null, short: [], has_shortage: false, unmatched_lines: 0 },
  amount: 6000, country: 'US', currency: 'USD',
  velocity: { skipped: 'no customer', violations: [], has_violations: false },
  base_amount: 6000, customer_id: null, duplicate_24h: false
};

test('describes a real engine record in plain words', () => {
  const lines = describeChecks(big, 'escalate_large_5000_plus');
  const byKey = Object.fromEntries(lines.map((l) => [l.key, l]));
  assert.match(byKey.amount.text, /\$6,000\.00/);
  assert.equal(byKey.rule.text, '“escalate large 5000 plus” matched this order.');
  assert.match(byKey.velocity.text, /isn’t linked to a customer/);
  assert.equal(byKey.duplicate.tone, 'note');
  assert.equal(byKey.stock.text, 'Not checked: the order has no item lines.');
  assert.equal(byKey.country.text, 'US');
});

test('flags problems: no FX rate, velocity hit, duplicate, short stock', () => {
  const lines = describeChecks({
    amount: 900, currency: 'EUR', base_amount: null, customer_id: 'c1', duplicate_24h: true,
    velocity: { has_violations: true, violations: [{ rule: 'More than 10 orders a day', action: 'flag' }] },
    items: [{ sku: 'A' }], stock: { short: [{ sku: 'A', wanted: 5, on_hand: 2 }], unmatched_lines: 0 }
  });
  const bad = lines.filter((l) => l.tone === 'bad').map((l) => l.key);
  assert.deepEqual(bad, ['amount', 'velocity', 'duplicate', 'stock']);
  assert.match(lines[0].text, /no exchange rate for EUR/);
  assert.match(lines.find((l) => l.key === 'velocity')!.text, /More than 10 orders a day/);
  assert.match(lines.find((l) => l.key === 'stock')!.text, /A \(wanted 5, 2 on hand\)/);
});

test('missing record gives no lines instead of crashing', () => {
  assert.deepEqual(describeChecks(null), []);
});

test('due label counts down and marks overdue', () => {
  const now = Date.parse('2026-12-12T15:00:00Z');
  assert.deepEqual(dueLabel('2026-12-12T15:45:00Z', now), { text: 'Due in 45 min', late: false });
  assert.deepEqual(dueLabel('2026-12-12T13:00:00Z', now), { text: 'Overdue by 2 h', late: true });
  assert.deepEqual(dueLabel(null, now), { text: 'No due time', late: false });
});

test('reason text turns rule ids into words', () => {
  assert.equal(reasonText('Rule matched: escalate_mid_range'), 'Rule matched: escalate mid range');
  assert.equal(reasonText(null), 'No reason was recorded.');
});
