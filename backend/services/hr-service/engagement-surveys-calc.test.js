const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./engagement-surveys-calc');

test('validateQuestionKind accepts the four allowed kinds', () => {
  ['enps', 'scale', 'choice', 'text'].forEach((value) => assert.equal(calc.validateQuestionKind(value), value));
});

test('validateQuestionKind rejects an unknown kind', () => {
  assert.throws(() => calc.validateQuestionKind('sentiment'), { status: 400 });
});

test('validateAudience and validateStatus reject unknown values', () => {
  assert.throws(() => calc.validateAudience('team'), { status: 400 });
  assert.throws(() => calc.validateStatus('archived'), { status: 400 });
});

test('validateOptions requires at least one option for a choice question', () => {
  assert.throws(() => calc.validateOptions([], 'choice'), { status: 400 });
  assert.throws(() => calc.validateOptions(undefined, 'choice'), { status: 400 });
});

test('validateOptions rejects more than 12 options', () => {
  const options = Array.from({ length: 13 }, (_, i) => `Option ${i}`);
  assert.throws(() => calc.validateOptions(options, 'choice'), { status: 400 });
});

test('validateOptions rejects duplicate options (case-insensitive)', () => {
  assert.throws(() => calc.validateOptions(['Yes', 'yes'], 'choice'), { status: 400 });
});

test('validateOptions trims and returns clean options', () => {
  assert.deepEqual(calc.validateOptions([' Yes ', 'No'], 'choice'), ['Yes', 'No']);
});

test('validateOptions returns an empty array for non-choice kinds', () => {
  assert.deepEqual(calc.validateOptions(['a', 'b'], 'scale'), []);
});

test('validateAnswer accepts a 0-10 score for enps and scale, rejects out of range', () => {
  ['enps', 'scale'].forEach((kind) => {
    const question = { kind, body: 'How likely are you to recommend us?' };
    assert.deepEqual(calc.validateAnswer(question, { score: 9 }), { score: 9, choice: null, body: null });
    assert.throws(() => calc.validateAnswer(question, { score: -1 }), { status: 400 });
    assert.throws(() => calc.validateAnswer(question, { score: 11 }), { status: 400 });
    assert.throws(() => calc.validateAnswer(question, { score: 'high' }), { status: 400 });
  });
});

test('validateAnswer accepts a numeric string score', () => {
  const question = { kind: 'scale', body: 'Rate it' };
  assert.deepEqual(calc.validateAnswer(question, { score: '3' }), { score: 3, choice: null, body: null });
});

test('validateAnswer accepts a listed choice and rejects an unlisted one', () => {
  const question = { kind: 'choice', body: 'Pick one', options: ['Yes', 'No'] };
  assert.deepEqual(calc.validateAnswer(question, { choice: 'Yes' }), { score: null, choice: 'Yes', body: null });
  assert.throws(() => calc.validateAnswer(question, { choice: 'Maybe' }), { status: 400 });
});

test('validateAnswer requires text for a required text question', () => {
  const question = { kind: 'text', body: 'Anything else?', required: true };
  assert.throws(() => calc.validateAnswer(question, { body: '' }), { status: 400 });
  assert.deepEqual(calc.validateAnswer(question, { body: 'All good' }), { score: null, choice: null, body: 'All good' });
});

test('validateAnswer allows an empty optional text answer', () => {
  const question = { kind: 'text', body: 'Anything else?', required: false };
  assert.deepEqual(calc.validateAnswer(question, {}), { score: null, choice: null, body: null });
});

test('validateAnswer rejects an overlong text answer', () => {
  const question = { kind: 'text', body: 'Comments', required: false };
  assert.throws(() => calc.validateAnswer(question, { body: 'x'.repeat(4001) }), { status: 400 });
});

test('validateSubmission rejects an answer for a question outside the survey', () => {
  const questions = [{ id: 'q1', kind: 'scale', body: 'Q1', required: true }];
  assert.throws(() => calc.validateSubmission(questions, new Map([['q-other', { score: 3 }]])), { status: 400 });
});

test('validateSubmission rejects a missing required question', () => {
  const questions = [
    { id: 'q1', kind: 'enps', body: 'Recommend?', required: true },
    { id: 'q2', kind: 'text', body: 'Comments', required: false }
  ];
  assert.throws(() => calc.validateSubmission(questions, new Map()), { status: 400 });
});

test('validateSubmission accepts a full valid submission', () => {
  const questions = [
    { id: 'q1', kind: 'enps', body: 'Recommend?', required: true },
    { id: 'q2', kind: 'choice', body: 'Team', options: ['Eng', 'Sales'], required: true }
  ];
  const rows = calc.validateSubmission(questions, new Map([
    ['q1', { score: 10 }],
    ['q2', { choice: 'Eng' }]
  ]));
  assert.equal(rows.length, 2);
  assert.deepEqual(rows.find((row) => row.question_id === 'q1'), { question_id: 'q1', score: 10, choice: null, body: null });
});

test('summarize averages scale answers and counts choice answers', () => {
  const questions = [
    { id: 'q1', kind: 'scale', body: 'Happiness' },
    { id: 'q2', kind: 'choice', body: 'Team', options: ['Eng', 'Sales'] },
    { id: 'q3', kind: 'text', body: 'Comments' }
  ];
  const answers = [
    { response_id: 'r1', question_id: 'q1', score: 8, choice: null, body: null },
    { response_id: 'r2', question_id: 'q1', score: 4, choice: null, body: null },
    { response_id: 'r1', question_id: 'q2', score: null, choice: 'Eng', body: null },
    { response_id: 'r2', question_id: 'q2', score: null, choice: 'Eng', body: null },
    { response_id: 'r1', question_id: 'q3', score: null, choice: null, body: 'Great place' }
  ];
  const summary = calc.summarize(questions, answers);
  const byId = Object.fromEntries(summary.questions.map((question) => [question.question_id, question]));
  assert.equal(byId.q1.average, 6);
  assert.equal(byId.q1.response_count, 2);
  assert.equal(byId.q1.enps, undefined, 'eNPS fields only appear for kind=enps');
  assert.deepEqual(byId.q2.counts, { Eng: 2, Sales: 0 });
  assert.equal(byId.q3.response_count, 1);
  assert.equal(summary.total_responses, 2);
});

test('summarize returns null average for a scale question with no answers', () => {
  const questions = [{ id: 'q1', kind: 'scale', body: 'Happiness' }];
  const summary = calc.summarize(questions, []);
  assert.equal(summary.questions[0].average, null);
  assert.equal(summary.questions[0].response_count, 0);
});

test('summarize computes the standard eNPS split and score for an enps question', () => {
  const questions = [{ id: 'q1', kind: 'enps', body: 'Recommend us?' }];
  // 2 promoters (9,10), 1 passive (7), 1 detractor (3) -> (2-1)/4*100 = 25
  const answers = [
    { response_id: 'r1', question_id: 'q1', score: 9, choice: null, body: null },
    { response_id: 'r2', question_id: 'q1', score: 10, choice: null, body: null },
    { response_id: 'r3', question_id: 'q1', score: 7, choice: null, body: null },
    { response_id: 'r4', question_id: 'q1', score: 3, choice: null, body: null }
  ];
  const summary = calc.summarize(questions, answers);
  const q1 = summary.questions[0];
  assert.equal(q1.promoters, 2);
  assert.equal(q1.passives, 1);
  assert.equal(q1.detractors, 1);
  assert.equal(q1.enps, 25);
});

test('summarize gives a null eNPS score (not NaN) when an enps question has no answers', () => {
  const questions = [{ id: 'q1', kind: 'enps', body: 'Recommend us?' }];
  const summary = calc.summarize(questions, []);
  assert.equal(summary.questions[0].enps, null);
  assert.equal(summary.questions[0].promoters, 0);
});
