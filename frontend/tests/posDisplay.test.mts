import { test } from 'node:test';
import assert from 'node:assert/strict';
import { buildDisplaySnapshot, displayChannelName, formatDisplayAmount, isDisplayCode, newerSnapshot } from '@/lib/posDisplay';

test('a display code is exactly six digits', () => {
  assert.equal(isDisplayCode('123456'), true);
  assert.equal(isDisplayCode(' 123456 '), true);
  assert.equal(isDisplayCode('12345'), false);
  assert.equal(isDisplayCode('1234567'), false);
  assert.equal(isDisplayCode('12a456'), false);
  assert.equal(isDisplayCode(''), false);
});

test('the channel name is built from the secret channel key', () => {
  assert.equal(displayChannelName('abc123'), 'pos-display:abc123');
});

test('the newer snapshot wins, so an old one arriving late is ignored', () => {
  const first = buildDisplaySnapshot({ phase: 'sale', currency: 'GBP', lines: [], subtotal: 0, tax: 0, total: 5, change: 0 }, 10);
  const later = buildDisplaySnapshot({ phase: 'sale', currency: 'GBP', lines: [], subtotal: 0, tax: 0, total: 9, change: 0 }, 11);

  assert.equal(newerSnapshot(null, first), first);
  assert.equal(newerSnapshot(later, first), later);
  assert.equal(newerSnapshot(first, later), later);
  assert.equal(newerSnapshot(first, first), first);
});

test('the same snapshot received twice changes nothing', () => {
  const snap = buildDisplaySnapshot({ phase: 'idle', currency: 'GBP', lines: [], subtotal: 0, tax: 0, total: 0, change: 0 }, 7);
  assert.equal(newerSnapshot(snap, snap), snap);
});

test('amounts show in the till currency, and fall back when the currency is unknown', () => {
  assert.match(formatDisplayAmount(12.5, 'GBP'), /12\.50/);
  assert.equal(formatDisplayAmount(3, 'NOTACODE'), '3.00 NOTACODE');
  assert.equal(formatDisplayAmount(Number.NaN, ''), '0.00');
});
