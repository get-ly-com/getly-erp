import assert from 'node:assert/strict';
import test from 'node:test';
import {
  isMissingFunction,
  lineAmount,
  netPrice,
  orderTotals,
  parseTags,
  toFormLine,
  toSavedLine,
} from '../lib/purchaseOrder.ts';

const line = (extra = {}) => ({
  description: 'Paper',
  account_id: 'a',
  quantity: '10',
  unit_price: '20',
  tax_rate_id: '',
  ...extra,
});
const rates = [{ id: 'vat', rate: 20 }];

test('a discount lowers the net price and the line amount', () => {
  assert.equal(netPrice(line({ discount_pct: '12.5' })), 17.5);
  assert.equal(lineAmount(line({ discount_pct: '12.5' })), 175);
  assert.equal(netPrice(line({ discount_pct: '' })), 20);
});

test('totals split goods, discount, shipping and tax', () => {
  const lines = [
    line({ discount_pct: 10, tax_rate_id: 'vat' }),
    line({ kind: 'shipping', quantity: '5', unit_price: '15', tax_rate_id: 'vat' }),
  ];
  assert.deepEqual(orderTotals(lines, rates), { goods: 200, discount: 20, shipping: 15, tax: 39, total: 234 });
});

test('an empty order totals zero', () => {
  assert.deepEqual(orderTotals([line({ quantity: '', unit_price: '' })], rates), {
    goods: 0,
    discount: 0,
    shipping: 0,
    tax: 0,
    total: 0,
  });
});

test('half cents round up the way the database rounds them', () => {
  assert.equal(lineAmount(line({ quantity: '1', unit_price: '1.005' })), 1.01);
});

test('a discounted line survives save and edit unchanged', () => {
  const typed = line({ discount_pct: '12.5' });
  const saved = toSavedLine(typed);
  assert.equal(saved.unit_price, '17.5');
  assert.equal(saved.list_price, '20');
  assert.deepEqual(toFormLine(saved), typed);
});

test('a removed discount leaves no trace on the saved line', () => {
  assert.deepEqual(toSavedLine(line({ discount_pct: '0', list_price: '20' })), line());
});

test('tags are trimmed and used once', () => {
  assert.deepEqual(parseTags(' Office, office ,, Urgent'), ['Office', 'Urgent']);
});

test('only a missing database function switches the new fields off', () => {
  assert.equal(
    isMissingFunction(
      new Error('Could not find the function accounting.order_form_options(p_tenant) in the schema cache'),
    ),
    true,
  );
  assert.equal(isMissingFunction(new Error('Not found')), false);
  assert.equal(isMissingFunction(new Error('Could not query the database for the schema cache. Retrying.')), false);
});
