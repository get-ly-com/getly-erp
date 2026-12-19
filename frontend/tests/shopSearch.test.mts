import { test } from 'node:test';
import assert from 'node:assert/strict';
import { searchScore } from '@/lib/shopSearch';

const beans = { name: 'House blend coffee beans 1kg', description: 'Medium roast with cocoa notes', sku: 'HB-1' };
const cup = { name: 'Paper cups', description: 'For coffee to go' };
const g = (...terms: string[]) => terms.map((t) => [t]);

test('exact and starts-with words match', () => {
  assert.ok(searchScore(beans, g('coffee')) > 0);
  assert.ok(searchScore(beans, g('cof')) > 0);
});

test('one typo in a short word and two in a long word are forgiven', () => {
  assert.ok(searchScore(beans, g('cofee')) > 0);
  assert.ok(searchScore(beans, g('coffe')) > 0);
  assert.ok(searchScore({ name: 'Chocolate brownie' }, g('chocolatte')) > 0);
  assert.equal(searchScore(beans, g('tea')), 0);
});

test('plurals and singulars find each other', () => {
  assert.ok(searchScore(cup, g('cup')) > 0);
  assert.ok(searchScore({ name: 'Paper cup' }, g('cups')) > 0);
  assert.ok(searchScore({ name: 'Fresh berry' }, g('berries')) > 0);
});

test('every search word must match', () => {
  assert.ok(searchScore(beans, g('coffee', 'beans')) > 0);
  assert.equal(searchScore(beans, g('coffee', 'kettle')), 0);
});

test('a match in the name ranks above a match in the description', () => {
  assert.ok(searchScore(beans, g('coffee')) > searchScore(cup, g('coffee')));
});

test('a synonym in the group counts', () => {
  assert.ok(searchScore(cup, [['mug', 'cup']]) > 0);
});

test('accents are ignored', () => {
  assert.ok(searchScore({ name: 'Café crème' }, g('cafe creme')) > 0);
});

test('very short words need to match exactly', () => {
  assert.equal(searchScore({ name: 'Mug' }, g('mag')), 0);
});
