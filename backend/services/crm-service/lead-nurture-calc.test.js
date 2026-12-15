const test = require('node:test');
const assert = require('node:assert/strict');
const { scoreLead, dueNurtureSteps } = require('./lead-nurture-calc');

const DAY = 24 * 60 * 60 * 1000;
const NOW = Date.parse('2026-12-15T09:00:00Z');

const fullFitLead = {
  email: 'ops@acme.test',
  phone: '+971500000000',
  company_name: 'Acme Cleaning',
  job_title: 'Operations Director',
  employees: 40,
  industry: 'cleaning',
  country: 'AE'
};

const targets = { target_industries: ['cleaning'], target_countries: ['AE'] };

test('scoreLead gives 0 with no fit and no engagement', () => {
  // Arrange
  const lead = {};

  // Act
  const result = scoreLead(lead, {}, {});

  // Assert
  assert.equal(result.score, 0);
  assert.deepEqual(result.reasons, []);
});

test('scoreLead lists every fit rule that matches as a reason', () => {
  // Arrange / Act
  const result = scoreLead(fullFitLead, {}, { ...targets, now: NOW });

  // Assert
  const ids = result.reasons.filter((r) => r.component === 'fit').map((r) => r.id);
  assert.deepEqual(ids, ['has_email', 'has_phone', 'has_company', 'decision_maker', 'target_size', 'target_industry', 'target_country']);
  assert.equal(result.fit.points, 48);
  assert.equal(result.fit.points + result.engagement.points, result.score);
});

test('scoreLead keeps fit capped at 50 and never exceeds 100 overall', () => {
  // Arrange
  const engaged = {
    replies: 3,
    meetings_booked: 1,
    email_clicks: 10,
    email_opens: 20,
    site_visits_30d: 10,
    form_submissions: 2,
    last_activity_at: new Date(NOW - DAY).toISOString()
  };

  // Act
  const result = scoreLead(fullFitLead, engaged, { ...targets, now: NOW });

  // Assert
  assert.equal(result.fit.points, 48);
  assert.equal(result.engagement.points, 50);
  assert.equal(result.score, 98);
  assert.ok(result.score <= 100);
});

test('scoreLead explains engagement with counts and the cap', () => {
  // Arrange
  const signals = { email_clicks: 10, email_opens: 2, last_activity_at: new Date(NOW - DAY).toISOString() };

  // Act
  const result = scoreLead({}, signals, { now: NOW });

  // Assert
  const clicks = result.reasons.find((r) => r.id === 'email_clicks');
  assert.equal(clicks.points, 12);
  assert.match(clicks.label, /Clicked 10 links/);
  const opens = result.reasons.find((r) => r.id === 'email_opens');
  assert.equal(opens.points, 2);
  assert.ok(result.reasons.find((r) => r.id === 'recent_activity'));
});

test('scoreLead subtracts points for a lead gone quiet for 90 days', () => {
  // Arrange
  const signals = { last_activity_at: new Date(NOW - 120 * DAY).toISOString() };

  // Act
  const result = scoreLead({ email: 'a@b.test' }, signals, { now: NOW });

  // Assert
  const quiet = result.reasons.find((r) => r.id === 'gone_quiet');
  assert.equal(quiet.points, -10);
  assert.equal(result.engagement.points, 0);
  assert.equal(result.score, 8);
});

test('scoreLead rejects a non-object lead and negative counts', () => {
  assert.throws(() => scoreLead(null, {}, {}), /lead/i);
  assert.throws(() => scoreLead({}, { replies: -1 }, {}), /replies/);
});

const STEPS = [{ delay_days: 0 }, { delay_days: 2 }, { delay_days: 3 }];
const ENROLLED = { enrolled_at: new Date(NOW - 10 * DAY).toISOString(), sent_step_indexes: [], status: 'active' };

test('dueNurtureSteps returns steps whose cumulative delay has passed', () => {
  // Arrange: enrolled 10 days ago; due at day 0, 2 and 5
  // Act
  const result = dueNurtureSteps(STEPS, ENROLLED, { now: NOW });

  // Assert
  assert.deepEqual(result.due.map((d) => d.step_index), [0, 1, 2]);
  assert.equal(result.next, null);
  assert.equal(result.stopped_reason, null);
});

test('dueNurtureSteps does not return a step already sent to this lead', () => {
  // Arrange
  const enrollment = { ...ENROLLED, sent_step_indexes: [0, 1] };

  // Act
  const result = dueNurtureSteps(STEPS, enrollment, { now: NOW });

  // Assert
  assert.deepEqual(result.due.map((d) => d.step_index), [2]);
});

test('dueNurtureSteps reports the next step that is not yet due', () => {
  // Arrange: enrolled 1 day ago; only step 0 is due, step 1 due at day 2
  const enrollment = { enrolled_at: new Date(NOW - DAY).toISOString(), sent_step_indexes: [], status: 'active' };

  // Act
  const result = dueNurtureSteps(STEPS, enrollment, { now: NOW });

  // Assert
  assert.deepEqual(result.due.map((d) => d.step_index), [0]);
  assert.equal(result.next.step_index, 1);
  assert.equal(result.next.due_at, new Date(NOW + DAY).toISOString());
});

test('dueNurtureSteps returns nothing once the lead has replied', () => {
  const enrollment = { ...ENROLLED, replied_at: new Date(NOW - DAY).toISOString() };

  const result = dueNurtureSteps(STEPS, enrollment, { now: NOW });

  assert.deepEqual(result.due, []);
  assert.equal(result.stopped_reason, 'replied');
});

test('dueNurtureSteps returns nothing once the lead has converted', () => {
  const enrollment = { ...ENROLLED, converted_at: new Date(NOW - DAY).toISOString() };

  const result = dueNurtureSteps(STEPS, enrollment, { now: NOW });

  assert.deepEqual(result.due, []);
  assert.equal(result.stopped_reason, 'converted');
});

test('dueNurtureSteps returns nothing for a stopped or finished enrollment', () => {
  const result = dueNurtureSteps(STEPS, { ...ENROLLED, status: 'stopped' }, { now: NOW });

  assert.deepEqual(result.due, []);
  assert.equal(result.stopped_reason, 'inactive');
});

test('dueNurtureSteps flags completion when every step is sent', () => {
  const enrollment = { ...ENROLLED, sent_step_indexes: [0, 1, 2] };

  const result = dueNurtureSteps(STEPS, enrollment, { now: NOW });

  assert.deepEqual(result.due, []);
  assert.equal(result.completed, true);
});

test('dueNurtureSteps rejects negative or non-numeric delays', () => {
  assert.throws(() => dueNurtureSteps([{ delay_days: -1 }], ENROLLED, { now: NOW }), /delay/);
  assert.throws(() => dueNurtureSteps([{ delay_days: 'soon' }], ENROLLED, { now: NOW }), /delay/);
});

test('dueNurtureSteps rejects a missing enrolled_at', () => {
  assert.throws(() => dueNurtureSteps(STEPS, { status: 'active', sent_step_indexes: [] }, { now: NOW }), /enrolled/);
});
