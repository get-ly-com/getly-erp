// Tests for interview scorecard/decision validation and rollup. Run from this folder:
// node --test interview-feedback-calc.test.js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const {
  validateRatings,
  validateOverall,
  validateRecommendation,
  validateNotes,
  validateStage,
  validateDecision,
  validateReason,
  rollupScorecards
} = require('./interview-feedback-calc');

test('validateRatings accepts a plain object of whole 1-5 scores', () => {
  const clean = validateRatings({ Communication: 4, 'Team fit': 5 });
  assert.deepEqual(clean, { Communication: 4, 'Team fit': 5 });
});

test('validateRatings rejects an empty object', () => {
  assert.throws(() => validateRatings({}), /at least one competency/);
});

test('validateRatings rejects a score outside 1-5', () => {
  assert.throws(() => validateRatings({ Skills: 6 }), /Rate "Skills" from 1 to 5/);
});

test('validateRatings rejects a non-integer score', () => {
  assert.throws(() => validateRatings({ Skills: 3.5 }), /Rate "Skills" from 1 to 5/);
});

test('validateRatings rejects more than 20 competencies', () => {
  const many = {};
  for (let i = 0; i < 21; i += 1) many[`Competency ${i}`] = 3;
  assert.throws(() => validateRatings(many), /up to 20 competencies/);
});

test('validateRatings rejects a non-object', () => {
  assert.throws(() => validateRatings('not an object'), /at least one competency/);
  assert.throws(() => validateRatings(null), /at least one competency/);
  assert.throws(() => validateRatings([1, 2]), /at least one competency/);
});

test('validateOverall accepts 1 through 5 and rejects anything else', () => {
  assert.equal(validateOverall(1), 1);
  assert.equal(validateOverall('5'), 5);
  assert.throws(() => validateOverall(0), /overall rating/);
  assert.throws(() => validateOverall(6), /overall rating/);
  assert.throws(() => validateOverall('x'), /overall rating/);
});

test('validateRecommendation only accepts the four known values', () => {
  assert.equal(validateRecommendation('strong_yes'), 'strong_yes');
  assert.throws(() => validateRecommendation('maybe'), /strong_yes, yes, no or strong_no/);
});

test('validateNotes allows blank and enforces the length cap', () => {
  assert.equal(validateNotes(undefined), null);
  assert.equal(validateNotes(''), null);
  assert.equal(validateNotes('Good answer'), 'Good answer');
  assert.throws(() => validateNotes('x'.repeat(4001)), /4000 characters/);
});

test('validateStage trims and rejects blank or overlong stage names', () => {
  assert.equal(validateStage('  Final round  '), 'Final round');
  assert.throws(() => validateStage(''), /Name the stage/);
  assert.throws(() => validateStage('x'.repeat(61)), /Name the stage/);
});

test('validateDecision only accepts advance, hold or decline', () => {
  assert.equal(validateDecision('advance'), 'advance');
  assert.throws(() => validateDecision('hire'), /advance, hold or decline/);
});

test('validateReason allows blank and enforces the length cap', () => {
  assert.equal(validateReason(null), null);
  assert.equal(validateReason('Strong technical round'), 'Strong technical round');
  assert.throws(() => validateReason('x'.repeat(1001)), /1000 characters/);
});

test('rollupScorecards returns a zeroed rollup for no scorecards', () => {
  const rollup = rollupScorecards([]);
  assert.equal(rollup.count, 0);
  assert.equal(rollup.average_overall, null);
  assert.deepEqual(rollup.average_ratings, {});
});

test('rollupScorecards averages overall and per-competency ratings across interviewers', () => {
  const rollup = rollupScorecards([
    { overall: 5, recommendation: 'strong_yes', ratings: { Communication: 4, 'Team fit': 5 } },
    { overall: 3, recommendation: 'yes', ratings: { Communication: 2 } }
  ]);

  assert.equal(rollup.count, 2);
  assert.equal(rollup.average_overall, 4);
  assert.equal(rollup.average_ratings.Communication, 3);
  assert.equal(rollup.average_ratings['Team fit'], 5);
  assert.equal(rollup.recommendation_counts.strong_yes, 1);
  assert.equal(rollup.recommendation_counts.yes, 1);
});

test('rollupScorecards ignores a malformed ratings field instead of throwing', () => {
  const rollup = rollupScorecards([{ overall: 4, recommendation: 'yes', ratings: null }]);
  assert.equal(rollup.count, 1);
  assert.deepEqual(rollup.average_ratings, {});
});
