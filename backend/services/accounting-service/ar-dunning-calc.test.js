// Tests for the collections dunning ladder rules (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const { bucketLabel, stepForDays, logActionFor, renderTemplate, bucketQueue, STEP_ACTIONS } = require('./ar-dunning-calc');

const step = (daysOverdue, action, overrides = {}) => ({
  id: `step-${daysOverdue}`, daysOverdue, stepOrder: daysOverdue, action, title: action, active: true, ...overrides,
});

test('STEP_ACTIONS lists the four ladder actions', () => {
  assert.deepEqual(STEP_ACTIONS, ['reminder', 'call', 'hold', 'agency']);
});

test('bucketLabel groups days overdue into standard AR aging bands', () => {
  assert.equal(bucketLabel(0), 'current');
  assert.equal(bucketLabel(-5), 'current');
  assert.equal(bucketLabel(1), '1-30');
  assert.equal(bucketLabel(30), '1-30');
  assert.equal(bucketLabel(31), '31-60');
  assert.equal(bucketLabel(60), '31-60');
  assert.equal(bucketLabel(61), '61-90');
  assert.equal(bucketLabel(90), '61-90');
  assert.equal(bucketLabel(91), '90+');
  assert.equal(bucketLabel(400), '90+');
});

test('stepForDays returns null when no step has been reached yet', () => {
  const steps = [step(14, 'reminder'), step(30, 'call')];
  assert.equal(stepForDays(steps, 0), null);
  assert.equal(stepForDays(steps, 13), null);
});

test('stepForDays picks the furthest-along step that has been reached', () => {
  const steps = [step(14, 'reminder'), step(30, 'call'), step(60, 'hold'), step(90, 'agency')];
  assert.equal(stepForDays(steps, 14).action, 'reminder');
  assert.equal(stepForDays(steps, 29).action, 'reminder');
  assert.equal(stepForDays(steps, 30).action, 'call');
  assert.equal(stepForDays(steps, 61).action, 'hold');
  assert.equal(stepForDays(steps, 200).action, 'agency');
});

test('stepForDays ignores inactive steps', () => {
  const steps = [step(14, 'reminder'), step(30, 'call', { active: false })];
  assert.equal(stepForDays(steps, 40).action, 'reminder');
});

test('logActionFor maps ladder actions onto collection_action_log actions', () => {
  assert.equal(logActionFor({ action: 'reminder' }), 'reminder');
  assert.equal(logActionFor({ action: 'call' }), 'call');
  assert.equal(logActionFor({ action: 'hold' }), 'stop_supply');
  assert.equal(logActionFor({ action: 'agency' }), 'escalate');
});

test('renderTemplate fills known placeholders and leaves unknown tokens untouched', () => {
  const vars = { customerName: 'Acme Co', invoiceNumber: 'INV-9', dueDate: '2026-11-01', daysOverdue: 45.6, balance: 1234.5 };
  const text = renderTemplate('Dear {{customerName}}, invoice {{invoiceNumber}} is {{daysOverdue}} days overdue ({{balance}}). {{mystery}}', vars);
  assert.equal(text, 'Dear Acme Co, invoice INV-9 is 46 days overdue (1234.50). {{mystery}}');
});

test('renderTemplate with no template returns an empty string', () => {
  assert.equal(renderTemplate(null), '');
  assert.equal(renderTemplate(undefined), '');
});

test('bucketQueue groups queue items by aging band and totals each band', () => {
  const items = [
    { invoiceId: '1', daysOverdue: 5, balance: 100, valueAtRisk: 10 },
    { invoiceId: '2', daysOverdue: 35, balance: 200, valueAtRisk: 50 },
    { invoiceId: '3', daysOverdue: 95, balance: 300, valueAtRisk: 300 },
    { invoiceId: '4', daysOverdue: 95, balance: 50, valueAtRisk: 50 },
  ];
  const result = bucketQueue(items);
  const byLabel = Object.fromEntries(result.buckets.map((bucket) => [bucket.label, bucket]));
  assert.equal(byLabel['1-30'].count, 1);
  assert.equal(byLabel['31-60'].count, 1);
  assert.equal(byLabel['90+'].count, 2);
  assert.equal(byLabel['90+'].balance, 350);
  assert.equal(byLabel['90+'].items[0].invoiceId, '3');
  assert.equal(result.totals.count, 4);
  assert.equal(result.totals.valueAtRisk, 410);
});

test('bucketQueue with no items returns empty buckets and zero totals', () => {
  const result = bucketQueue([]);
  assert.equal(result.buckets.length, 5);
  assert.ok(result.buckets.every((bucket) => bucket.count === 0));
  assert.equal(result.totals.balance, 0);
});
