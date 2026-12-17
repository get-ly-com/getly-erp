const test = require('node:test');
const assert = require('node:assert/strict');
const { nextQuestion, buildRecommendation } = require('./guided-selling-calc');

const Q1 = '11111111-1111-4111-8111-111111111111';
const Q2 = '22222222-2222-4222-8222-222222222222';
const Q3 = '33333333-3333-4333-8333-333333333333';

const ITEM_A = 'aaaaaaaa-0000-4000-8000-000000000001';
const ITEM_B = 'bbbbbbbb-0000-4000-8000-000000000002';
const ITEM_C = 'cccccccc-0000-4000-8000-000000000003';
const ITEM_D = 'dddddddd-0000-4000-8000-000000000004';

// ---------- nextQuestion ----------

test('nextQuestion returns the first question with no answer yet, in list order', () => {
  const questions = [{ id: Q1 }, { id: Q2 }, { id: Q3 }];
  assert.equal(nextQuestion(questions, {}).id, Q1);
  assert.equal(nextQuestion(questions, { [Q1]: 'A' }).id, Q2);
});

test('nextQuestion returns null once every question is answered', () => {
  const questions = [{ id: Q1 }, { id: Q2 }];
  assert.equal(nextQuestion(questions, { [Q1]: 'A', [Q2]: 'B' }), null);
});

test('nextQuestion treats missing/empty questions and answers as nothing left to ask', () => {
  assert.equal(nextQuestion([], {}), null);
  assert.equal(nextQuestion(undefined, undefined), null);
});

test('nextQuestion ignores extra answers for questions that no longer exist', () => {
  const questions = [{ id: Q1 }];
  assert.equal(nextQuestion(questions, { [Q1]: 'A', [Q2]: 'stale' }), null);
});

// ---------- buildRecommendation: plain scoring, no rules ----------

test('buildRecommendation keeps every scored item when there are no product_rules', () => {
  const scored = [
    { item_id: ITEM_A, name: 'A', price: 10, score: 5, why: [] },
    { item_id: ITEM_B, name: 'B', price: 20, score: 3, why: [] }
  ];
  const result = buildRecommendation(scored, []);
  assert.deepEqual(result.lines.map((l) => l.item_id), [ITEM_A, ITEM_B]);
  assert.deepEqual(result.rejected, []);
  assert.equal(result.lines[0].qty, 1);
});

// ---------- excludes ----------

test('buildRecommendation drops a lower-scored item excluded by a higher-scored one', () => {
  const scored = [
    { item_id: ITEM_A, name: 'A', price: 10, score: 10, why: [] },
    { item_id: ITEM_B, name: 'B', price: 20, score: 5, why: [] }
  ];
  const rules = [{ item_id: ITEM_A, kind: 'excludes', other_item_id: ITEM_B, qty: null }];
  const result = buildRecommendation(scored, rules);
  assert.deepEqual(result.lines.map((l) => l.item_id), [ITEM_A]);
  assert.equal(result.rejected.length, 1);
  assert.equal(result.rejected[0].item_id, ITEM_B);
});

test('buildRecommendation checks excludes from either side of the rule', () => {
  const scored = [
    { item_id: ITEM_A, name: 'A', price: 10, score: 10, why: [] },
    { item_id: ITEM_B, name: 'B', price: 20, score: 5, why: [] }
  ];
  // Rule stored on B pointing at A -- must still block A+B together regardless of which scored first.
  const rules = [{ item_id: ITEM_B, kind: 'excludes', other_item_id: ITEM_A, qty: null }];
  const result = buildRecommendation(scored, rules);
  assert.deepEqual(result.lines.map((l) => l.item_id), [ITEM_A]);
});

// ---------- requires ----------

test('buildRecommendation auto-adds a required item that was not itself scored', () => {
  const scored = [{ item_id: ITEM_A, name: 'A', price: 10, score: 10, why: [] }];
  const rules = [{ item_id: ITEM_A, kind: 'requires', other_item_id: ITEM_B, qty: null }];
  const catalog = [{ item_id: ITEM_B, name: 'B', price: 20 }];
  const result = buildRecommendation(scored, rules, catalog);
  const ids = result.lines.map((l) => l.item_id);
  assert.ok(ids.includes(ITEM_A));
  assert.ok(ids.includes(ITEM_B));
  assert.equal(result.lines.find((l) => l.item_id === ITEM_B).source, 'requires');
});

test('buildRecommendation rejects a candidate whose required item conflicts with what is already chosen', () => {
  // A is chosen first. C requires D, but D excludes A -- C can never be safely added.
  const scored = [
    { item_id: ITEM_A, name: 'A', price: 10, score: 10, why: [] },
    { item_id: ITEM_C, name: 'C', price: 15, score: 8, why: [] }
  ];
  const rules = [
    { item_id: ITEM_C, kind: 'requires', other_item_id: ITEM_D, qty: null },
    { item_id: ITEM_D, kind: 'excludes', other_item_id: ITEM_A, qty: null }
  ];
  const result = buildRecommendation(scored, rules, [{ item_id: ITEM_D, name: 'D', price: 1 }]);
  assert.deepEqual(result.lines.map((l) => l.item_id), [ITEM_A]);
  assert.equal(result.rejected.length, 1);
  assert.equal(result.rejected[0].item_id, ITEM_C);
});

test('buildRecommendation silently drops a required item that is not in the catalog instead of crashing', () => {
  const scored = [{ item_id: ITEM_A, name: 'A', price: 10, score: 10, why: [] }];
  const rules = [{ item_id: ITEM_A, kind: 'requires', other_item_id: ITEM_B, qty: null }];
  const result = buildRecommendation(scored, rules, []);
  assert.deepEqual(result.lines.map((l) => l.item_id), [ITEM_A]);
});

// ---------- min_qty / max_qty ----------

test('buildRecommendation raises qty to min_qty and caps it at max_qty', () => {
  const scored = [{ item_id: ITEM_A, name: 'A', price: 10, score: 10, why: [] }];
  const rules = [
    { item_id: ITEM_A, kind: 'min_qty', other_item_id: null, qty: 5 },
    { item_id: ITEM_A, kind: 'max_qty', other_item_id: null, qty: 3 }
  ];
  const result = buildRecommendation(scored, rules);
  assert.equal(result.lines[0].qty, 3);
});

test('buildRecommendation defaults qty to 1 with no min_qty rule', () => {
  const scored = [{ item_id: ITEM_A, name: 'A', price: 10, score: 10, why: [] }];
  const result = buildRecommendation(scored, [{ item_id: ITEM_A, kind: 'max_qty', other_item_id: null, qty: 10 }]);
  assert.equal(result.lines[0].qty, 1);
});

// ---------- bundle_with ----------

test('buildRecommendation appends a bundle_with partner as a non-mandatory suggestion', () => {
  const scored = [{ item_id: ITEM_A, name: 'A', price: 10, score: 10, why: [] }];
  const rules = [{ item_id: ITEM_A, kind: 'bundle_with', other_item_id: ITEM_B, qty: null, message: 'Goes great with A' }];
  const result = buildRecommendation(scored, rules, [{ item_id: ITEM_B, name: 'B', price: 20 }]);
  assert.deepEqual(result.lines.map((l) => l.item_id), [ITEM_A]); // never forced into the quote
  assert.deepEqual(result.bundle_suggestions, [{ item_id: ITEM_B, name: 'B', price: 20, reason: 'Goes great with A' }]);
});

test('buildRecommendation never bundles a partner that would conflict with what is chosen', () => {
  const scored = [{ item_id: ITEM_A, name: 'A', price: 10, score: 10, why: [] }];
  const rules = [
    { item_id: ITEM_A, kind: 'bundle_with', other_item_id: ITEM_B, qty: null },
    { item_id: ITEM_A, kind: 'excludes', other_item_id: ITEM_B, qty: null }
  ];
  const result = buildRecommendation(scored, rules, [{ item_id: ITEM_B, name: 'B', price: 20 }]);
  assert.deepEqual(result.bundle_suggestions, []);
});
