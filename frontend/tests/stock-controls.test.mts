import assert from 'node:assert/strict';
import { test } from 'node:test';
import { docRef, priceFromCost } from '../lib/stockControls.ts';

// The same cases as supabase/tests/8960_8963_inventory_gaps_test.sql, so the screen and the database agree
test('markup adds to cost and margin is a share of the price', () => {
  assert.equal(priceFromCost(2, 'markup', 50, 'none'), 3);
  assert.equal(priceFromCost(2, 'margin', 50, 'none'), 4);
});

test('halves of a cent round up, as in the database', () => {
  for (const [cost, rate, price] of [[3.25, 30, 4.23], [12.45, 30, 16.19], [1.45, 50, 2.18], [0.0115, 30, 0.01]]) assert.equal(priceFromCost(cost, 'markup', rate, 'none'), price);
});

test('rounding goes up and leaves a price that already fits', () => {
  assert.equal(priceFromCost(2.01, 'markup', 0, '1'), 3);
  assert.equal(priceFromCost(3, 'markup', 0, '1'), 3);
  assert.equal(priceFromCost(2, 'markup', 50, '0.99'), 3.99);
  assert.equal(priceFromCost(2.99, 'markup', 0, '0.99'), 2.99);
  assert.equal(priceFromCost(2.01, 'markup', 0, '0.05'), 2.05);
  assert.equal(priceFromCost(1.15, 'markup', 0, '0.05'), 1.15);
});

test('no price without a cost or with an impossible rate', () => {
  assert.equal(priceFromCost(0, 'markup', 30, 'none'), null);
  assert.equal(priceFromCost(NaN, 'markup', 30, 'none'), null);
  assert.equal(priceFromCost(5, 'margin', 100, 'none'), null);
  assert.equal(priceFromCost(5, 'markup', NaN, 'none'), null);
});

test('document numbers have at least four digits and are never cut', () => {
  assert.equal(docRef('DN', 42), 'DN-0042');
  assert.equal(docRef('DEL', 12345), 'DEL-12345');
  assert.equal(docRef(undefined, 7), '0007');
});
