const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./coaching-feedback-calc');

const EMP = '11111111-1111-1111-1111-111111111111';
const EMP2 = '22222222-2222-2222-2222-222222222222';

// ------------------------------------------------------------ feedback notes

test('validateFeedbackNote accepts a minimal valid note and defaults visibility to private', () => {
  const result = calc.validateFeedbackNote({ to_employee_id: EMP, kind: 'praise', body: 'Great work on the release' });
  assert.deepEqual(result, {
    to_employee_id: EMP,
    kind: 'praise',
    visibility: 'private',
    body: 'Great work on the release',
    reply_to: null
  });
});

test('validateFeedbackNote trims the body and keeps an explicit reply_to', () => {
  const result = calc.validateFeedbackNote({
    to_employee_id: EMP,
    kind: 'suggestion',
    visibility: 'manager',
    body: '  try pairing more often  ',
    reply_to: EMP2
  });
  assert.equal(result.body, 'try pairing more often');
  assert.equal(result.visibility, 'manager');
  assert.equal(result.reply_to, EMP2);
});

test('validateFeedbackNote rejects a missing subject', () => {
  assert.throws(() => calc.validateFeedbackNote({ kind: 'praise', body: 'x' }), /who the feedback is about/);
});

test('validateFeedbackNote rejects an invalid kind', () => {
  assert.throws(() => calc.validateFeedbackNote({ to_employee_id: EMP, kind: 'rant', body: 'x' }), /praise, suggestion or request/);
});

test('validateFeedbackNote rejects an invalid visibility', () => {
  assert.throws(
    () => calc.validateFeedbackNote({ to_employee_id: EMP, kind: 'praise', visibility: 'public', body: 'x' }),
    /private or manager/
  );
});

test('validateFeedbackNote rejects an empty body', () => {
  assert.throws(() => calc.validateFeedbackNote({ to_employee_id: EMP, kind: 'praise', body: '   ' }), /between 1 and 2000/);
});

test('validateFeedbackNote rejects a body over 2000 characters', () => {
  const body = 'a'.repeat(2001);
  assert.throws(() => calc.validateFeedbackNote({ to_employee_id: EMP, kind: 'praise', body }), /between 1 and 2000/);
});

// ------------------------------------------------------------ series

test('validateSeries accepts a minimal series and defaults cadence to fortnightly', () => {
  const result = calc.validateSeries({ employee_id: EMP, next_on: '2026-12-20' });
  assert.deepEqual(result, { employee_id: EMP, cadence: 'fortnightly', next_on: '2026-12-20' });
});

test('validateSeries rejects a missing employee', () => {
  assert.throws(() => calc.validateSeries({ next_on: '2026-12-20' }), /who this series is with/);
});

test('validateSeries rejects an invalid cadence', () => {
  assert.throws(() => calc.validateSeries({ employee_id: EMP, cadence: 'daily', next_on: '2026-12-20' }), /weekly, fortnightly or monthly/);
});

test('validateSeries rejects an invalid date', () => {
  assert.throws(() => calc.validateSeries({ employee_id: EMP, next_on: 'next tuesday' }), /next meeting date/);
});

test('validateSeriesUpdate accepts a partial update', () => {
  assert.deepEqual(calc.validateSeriesUpdate({ active: false }), { active: false });
});

test('validateSeriesUpdate rejects an empty update', () => {
  assert.throws(() => calc.validateSeriesUpdate({}), /Nothing to update/);
});

// ------------------------------------------------------------ meetings

test('validateMeeting accepts a valid date', () => {
  assert.deepEqual(calc.validateMeeting({ meet_on: '2026-12-20' }), { meet_on: '2026-12-20' });
});

test('validateMeeting rejects a missing date', () => {
  assert.throws(() => calc.validateMeeting({}), /meeting date/);
});

test('validateMeetingUpdate sets held_at when status moves to held', () => {
  const result = calc.validateMeetingUpdate({ status: 'held', mood: 4 });
  assert.equal(result.status, 'held');
  assert.equal(result.mood, 4);
  assert.ok(typeof result.held_at === 'string' && result.held_at.length > 0);
});

test('validateMeetingUpdate rejects an invalid status', () => {
  assert.throws(() => calc.validateMeetingUpdate({ status: 'done' }), /planned, held or cancelled/);
});

test('validateMeetingUpdate rejects an out-of-range mood', () => {
  assert.throws(() => calc.validateMeetingUpdate({ mood: 7 }), /1 to 5/);
});

test('validateMeetingUpdate allows clearing mood', () => {
  assert.deepEqual(calc.validateMeetingUpdate({ mood: null }), { mood: null });
});

test('validateMeetingUpdate rejects an empty update', () => {
  assert.throws(() => calc.validateMeetingUpdate({}), /Nothing to update/);
});

// ------------------------------------------------------------ agenda items

test('validateAgendaItem defaults topic to other', () => {
  assert.deepEqual(calc.validateAgendaItem({ body: 'discuss workload' }), { topic: 'other', body: 'discuss workload' });
});

test('validateAgendaItem rejects an invalid topic', () => {
  assert.throws(() => calc.validateAgendaItem({ topic: 'gossip', body: 'x' }), /valid topic/);
});

// ------------------------------------------------------------ actions

test('validateAction accepts a minimal action with no due date', () => {
  assert.deepEqual(calc.validateAction({ title: 'Send the doc', action_owner: EMP }), {
    title: 'Send the doc',
    action_owner: EMP,
    due_on: null
  });
});

test('validateAction rejects a missing owner', () => {
  assert.throws(() => calc.validateAction({ title: 'Send the doc' }), /who owns this action/);
});

test('validateAction rejects an empty title', () => {
  assert.throws(() => calc.validateAction({ title: '   ', action_owner: EMP }), /title of up to 300/);
});

test('validateActionUpdate marks done and sets done_at', () => {
  const result = calc.validateActionUpdate({ done: true });
  assert.equal(result.done, true);
  assert.ok(typeof result.done_at === 'string');
});

test('validateActionUpdate clears done_at when marked not done', () => {
  assert.deepEqual(calc.validateActionUpdate({ done: false }), { done: false, done_at: null });
});

test('validateActionUpdate rejects an empty update', () => {
  assert.throws(() => calc.validateActionUpdate({}), /Nothing to update/);
});
