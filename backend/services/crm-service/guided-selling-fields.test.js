const test = require('node:test');
const assert = require('node:assert/strict');
const { questionFields, ruleFields, walkAnswers, cleanAnswers } = require('./guided-selling-fields');

const Q = '7d123c67-5dd9-4e02-9cd7-0106c6f39314';
const ITEM = 'a1b2c3d4-0000-4000-8000-000000000001';

// ---------- questionFields ----------

test('questionFields requires a non-blank question', () => {
  assert.throws(() => questionFields({ question: '  ', answers: ['a', 'b'] }), /question/);
});

test('questionFields rejects a question over 200 characters', () => {
  assert.throws(() => questionFields({ question: 'x'.repeat(201), answers: ['a', 'b'] }), /question/);
});

test('questionFields requires between 2 and 12 answers', () => {
  assert.throws(() => questionFields({ question: 'How many seats?', answers: ['only one'] }), /2 and 12/);
  assert.throws(() => questionFields({ question: 'How many seats?', answers: Array.from({ length: 13 }, (_, i) => `a${i}`) }), /2 and 12/);
});

test('questionFields trims and de-duplicates answers', () => {
  const result = questionFields({ question: 'Use case?', answers: [' Sales ', 'Support', 'Sales'] });
  assert.deepEqual(result.p_answers, ['Sales', 'Support']);
});

test('questionFields defaults position to 100 and id to null for a new question', () => {
  const result = questionFields({ question: 'Use case?', answers: ['A', 'B'] });
  assert.equal(result.p_position, 100);
  assert.equal(result.p_id, null);
});

test('questionFields carries an id when updating', () => {
  const result = questionFields({ id: Q, question: 'Use case?', answers: ['A', 'B'], position: 5 });
  assert.equal(result.p_id, Q);
  assert.equal(result.p_position, 5);
});

test('questionFields rejects a non-id id', () => {
  assert.throws(() => questionFields({ id: 'nope', question: 'Use case?', answers: ['A', 'B'] }), /id/);
});

// ---------- cleanAnswers ----------

test('cleanAnswers rejects a non-array', () => {
  assert.throws(() => cleanAnswers('A,B'), /list of 2-12 choices/);
});

test('cleanAnswers drops blanks before counting', () => {
  assert.deepEqual(cleanAnswers(['A', '', '  ', 'B']), ['A', 'B']);
});

// ---------- ruleFields ----------

test('ruleFields requires question_id, item_id to be ids', () => {
  assert.throws(() => ruleFields({ question_id: 'nope', answer: 'A', item_id: ITEM, points: 10, reason: 'Popular add-on' }), /question_id/);
  assert.throws(() => ruleFields({ question_id: Q, answer: 'A', item_id: 'nope', points: 10, reason: 'Popular add-on' }), /item_id/);
});

test('ruleFields rejects points of 0', () => {
  assert.throws(
    () => ruleFields({ question_id: Q, answer: 'A', item_id: ITEM, points: 0, reason: 'Popular add-on' }),
    /non-zero/
  );
});

test('ruleFields rejects points outside -100..100', () => {
  assert.throws(() => ruleFields({ question_id: Q, answer: 'A', item_id: ITEM, points: 101, reason: 'x' }), /points/);
  assert.throws(() => ruleFields({ question_id: Q, answer: 'A', item_id: ITEM, points: -101, reason: 'x' }), /points/);
});

test('ruleFields requires a non-blank reason', () => {
  assert.throws(() => ruleFields({ question_id: Q, answer: 'A', item_id: ITEM, points: 10, reason: '  ' }), /reason/);
});

test('ruleFields maps body fields to crm.guide_rule_save params', () => {
  const result = ruleFields({ question_id: Q, answer: ' Enterprise ', item_id: ITEM, points: 25, reason: 'Enterprise tier needs this' });
  assert.deepEqual(result, {
    p_question: Q,
    p_answer: 'Enterprise',
    p_item: ITEM,
    p_points: 25,
    p_reason: 'Enterprise tier needs this'
  });
});

// ---------- walkAnswers ----------

test('walkAnswers accepts an empty/missing answers object', () => {
  assert.deepEqual(walkAnswers(undefined), {});
  assert.deepEqual(walkAnswers(null), {});
  assert.deepEqual(walkAnswers({}), {});
});

test('walkAnswers rejects a non-object', () => {
  assert.throws(() => walkAnswers('nope'), /object/);
  assert.throws(() => walkAnswers(['a']), /object/);
});

test('walkAnswers rejects a key that is not a question id', () => {
  assert.throws(() => walkAnswers({ 'not-a-uuid': 'Sales' }), /question id/);
});

test('walkAnswers rejects a blank answer', () => {
  assert.throws(() => walkAnswers({ [Q]: '   ' }), /non-empty/);
});

test('walkAnswers trims answer text', () => {
  assert.deepEqual(walkAnswers({ [Q]: ' Sales ' }), { [Q]: 'Sales' });
});
