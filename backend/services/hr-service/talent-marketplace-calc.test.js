const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./talent-marketplace-calc');

test('validateKind accepts the four allowed values', () => {
  ['project', 'role', 'cover', 'mentoring'].forEach((value) => assert.equal(calc.validateKind(value), value));
});

test('validateKind rejects anything else', () => {
  assert.throws(() => calc.validateKind('gig'), { status: 400 });
});

test('validateStatus accepts the three allowed values', () => {
  ['open', 'filled', 'closed'].forEach((value) => assert.equal(calc.validateStatus(value), value));
});

test('validateStatus rejects an unknown status', () => {
  assert.throws(() => calc.validateStatus('withdrawn'), { status: 400 });
});

test('validateInterestStatus accepts the three allowed values and rejects withdrawn', () => {
  ['interested', 'accepted', 'declined'].forEach((value) => assert.equal(calc.validateInterestStatus(value), value));
  assert.throws(() => calc.validateInterestStatus('withdrawn'), { status: 400 });
});

test('validateHoursPerWeek accepts 0 to 60 and null', () => {
  assert.equal(calc.validateHoursPerWeek(0), 0);
  assert.equal(calc.validateHoursPerWeek(60), 60);
  assert.equal(calc.validateHoursPerWeek('10'), 10);
  assert.equal(calc.validateHoursPerWeek(null), null);
  assert.equal(calc.validateHoursPerWeek(undefined), null);
  assert.equal(calc.validateHoursPerWeek(''), null);
});

test('validateHoursPerWeek rejects negative or over 60', () => {
  assert.throws(() => calc.validateHoursPerWeek(-1), { status: 400 });
  assert.throws(() => calc.validateHoursPerWeek(61), { status: 400 });
  assert.throws(() => calc.validateHoursPerWeek('nope'), { status: 400 });
});

test('validateDate accepts YYYY-MM-DD and null, rejects anything else', () => {
  assert.equal(calc.validateDate('2026-01-15', 'bad'), '2026-01-15');
  assert.equal(calc.validateDate(null, 'bad'), null);
  assert.equal(calc.validateDate('', 'bad'), null);
  assert.throws(() => calc.validateDate('15/01/2026', 'bad'), { status: 400 });
});

test('validateSkillIds accepts an array of uuids, dedupes, and defaults to empty', () => {
  const uuid = '11111111-1111-1111-1111-111111111111';
  assert.deepEqual(calc.validateSkillIds([uuid, uuid]), [uuid]);
  assert.deepEqual(calc.validateSkillIds(null), []);
  assert.deepEqual(calc.validateSkillIds(undefined), []);
});

test('validateSkillIds rejects a non-uuid entry and too many entries', () => {
  assert.throws(() => calc.validateSkillIds(['not-a-uuid']), { status: 400 });
  const tooMany = Array.from({ length: calc.MAX_SKILLS + 1 }, (_, i) => `11111111-1111-1111-1111-${String(i).padStart(12, '0')}`);
  assert.throws(() => calc.validateSkillIds(tooMany), { status: 400 });
});

test('validateTitle trims, requires non-blank, and caps at 120 characters', () => {
  assert.equal(calc.validateTitle('  Backend mentor  '), 'Backend mentor');
  assert.throws(() => calc.validateTitle(''), { status: 400 });
  assert.throws(() => calc.validateTitle('   '), { status: 400 });
  assert.throws(() => calc.validateTitle('x'.repeat(121)), { status: 400 });
});

test('validateDescription allows null and caps at 2000 characters', () => {
  assert.equal(calc.validateDescription(null), null);
  assert.equal(calc.validateDescription(''), null);
  assert.throws(() => calc.validateDescription('x'.repeat(2001)), { status: 400 });
});

test('validateNote allows null and caps at 500 characters', () => {
  assert.equal(calc.validateNote(undefined), null);
  assert.equal(calc.validateNote('Keen to help'), 'Keen to help');
  assert.throws(() => calc.validateNote('x'.repeat(501)), { status: 400 });
});
