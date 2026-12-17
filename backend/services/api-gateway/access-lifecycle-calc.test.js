// Tests for access lifecycle calc (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  EVENT_TYPES,
  DEFAULT_STALE_THRESHOLD_DAYS,
  MIN_STALE_THRESHOLD_DAYS,
  MAX_STALE_THRESHOLD_DAYS,
  describeLifecycleEvent,
  parseStaleThresholdDays,
  rankStale,
} = require('./access-lifecycle-calc');

test('event types cover onboarding, role change and offboarding only', () => {
  assert.deepEqual(EVENT_TYPES, ['member_added', 'role_changed', 'member_removed']);
});

test('describeLifecycleEvent describes a member being added', () => {
  const line = describeLifecycleEvent({ event_type: 'member_added', email: 'ana@example.com', new_role: 'admin' });
  assert.equal(line, 'ana@example.com joined as admin');
});

test('describeLifecycleEvent describes a role change', () => {
  const line = describeLifecycleEvent({
    event_type: 'role_changed',
    email: 'bob@example.com',
    old_role: 'viewer',
    new_role: 'accountant',
  });
  assert.equal(line, "bob@example.com's role changed from viewer to accountant");
});

test('describeLifecycleEvent describes a member being removed', () => {
  const line = describeLifecycleEvent({ event_type: 'member_removed', email: 'cam@example.com', old_role: 'viewer' });
  assert.equal(line, 'cam@example.com was removed (was viewer)');
});

test('describeLifecycleEvent falls back when the event type is unknown, and when email is missing', () => {
  assert.equal(describeLifecycleEvent({ event_type: 'something_else' }), 'Unknown access change');
  assert.equal(describeLifecycleEvent({ event_type: 'member_added', new_role: 'viewer' }), 'Someone joined as viewer');
});

test('parseStaleThresholdDays accepts a valid integer', () => {
  assert.equal(parseStaleThresholdDays('30'), 30);
  assert.equal(parseStaleThresholdDays(180), 180);
});

test('parseStaleThresholdDays falls back to the default for missing, non-numeric, non-integer or out-of-range input', () => {
  assert.equal(parseStaleThresholdDays(undefined), DEFAULT_STALE_THRESHOLD_DAYS);
  assert.equal(parseStaleThresholdDays('abc'), DEFAULT_STALE_THRESHOLD_DAYS);
  assert.equal(parseStaleThresholdDays(30.5), DEFAULT_STALE_THRESHOLD_DAYS);
  assert.equal(parseStaleThresholdDays(0), DEFAULT_STALE_THRESHOLD_DAYS);
  assert.equal(parseStaleThresholdDays(MIN_STALE_THRESHOLD_DAYS - 1), DEFAULT_STALE_THRESHOLD_DAYS);
  assert.equal(parseStaleThresholdDays(MAX_STALE_THRESHOLD_DAYS + 1), DEFAULT_STALE_THRESHOLD_DAYS);
});

test('parseStaleThresholdDays accepts the boundaries', () => {
  assert.equal(parseStaleThresholdDays(MIN_STALE_THRESHOLD_DAYS), MIN_STALE_THRESHOLD_DAYS);
  assert.equal(parseStaleThresholdDays(MAX_STALE_THRESHOLD_DAYS), MAX_STALE_THRESHOLD_DAYS);
});

test('rankStale orders the longest-inactive member first', () => {
  const rows = [
    { email: 'a@example.com', days_inactive: 40 },
    { email: 'b@example.com', days_inactive: 200 },
    { email: 'c@example.com', days_inactive: 95 },
  ];
  const ranked = rankStale(rows);
  assert.deepEqual(ranked.map((row) => row.email), ['b@example.com', 'c@example.com', 'a@example.com']);
});

test('rankStale breaks ties by email', () => {
  const rows = [
    { email: 'zed@example.com', days_inactive: 100 },
    { email: 'ann@example.com', days_inactive: 100 },
  ];
  const ranked = rankStale(rows);
  assert.deepEqual(ranked.map((row) => row.email), ['ann@example.com', 'zed@example.com']);
});

test('rankStale drops rows with a missing or negative days_inactive instead of throwing', () => {
  const rows = [
    { email: 'a@example.com', days_inactive: null },
    { email: 'b@example.com', days_inactive: -5 },
    { email: 'c@example.com', days_inactive: 'not-a-number' },
    { email: 'd@example.com', days_inactive: 10 },
  ];
  const ranked = rankStale(rows);
  assert.deepEqual(ranked.map((row) => row.email), ['d@example.com']);
});

test('rankStale coerces a numeric string days_inactive', () => {
  const ranked = rankStale([{ email: 'a@example.com', days_inactive: '12' }]);
  assert.equal(ranked[0].days_inactive, 12);
});
