// Pure-logic tests for access-cert-calc.js (next-due date math and overdue ranking). Run with:
//   node --test access-cert-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');

const {
  CERT_CYCLE_DAYS,
  ROLES,
  nextDue,
  rankOverdue,
  validateRole,
} = require('./access-cert-calc');

test('CERT_CYCLE_DAYS is a quarter (91 days), matching compliance.sox_cycle_days("quarterly")', () => {
  assert.equal(CERT_CYCLE_DAYS, 91);
});

test('nextDue adds one quarter to the since date', () => {
  assert.equal(nextDue('2026-01-01'), '2026-04-02');
});

test('nextDue throws on a malformed since date', () => {
  assert.throws(() => nextDue('01/01/2026'), /YYYY-MM-DD/);
  assert.throws(() => nextDue(''), /YYYY-MM-DD/);
  assert.throws(() => nextDue(undefined), /YYYY-MM-DD/);
});

test('rankOverdue orders most-overdue-first, ties broken by user_id', () => {
  const rows = [
    { user_id: 'b', role: 'admin', next_due: '2026-12-01' },
    { user_id: 'a', role: 'viewer', next_due: '2026-11-01' },
    { user_id: 'c', role: 'accountant', next_due: '2026-11-01' },
  ];
  const ranked = rankOverdue(rows, '2026-12-17');
  assert.deepEqual(ranked.map((r) => r.user_id), ['a', 'c', 'b']);
  assert.equal(ranked[0].days_overdue, 46);
  assert.equal(ranked[2].days_overdue, 16);
});

test('rankOverdue drops rows with a malformed or missing next_due instead of throwing', () => {
  const rows = [
    { user_id: 'a', next_due: '2026-11-01' },
    { user_id: 'b', next_due: null },
    { user_id: 'c', next_due: 'not-a-date' },
  ];
  const ranked = rankOverdue(rows, '2026-12-17');
  assert.deepEqual(ranked.map((r) => r.user_id), ['a']);
});

test('rankOverdue throws on a malformed asOf date', () => {
  assert.throws(() => rankOverdue([], 'today'), /YYYY-MM-DD/);
});

test('validateRole accepts exactly the four live tenant_members roles', () => {
  assert.deepEqual(ROLES, ['owner', 'admin', 'accountant', 'viewer']);
  for (const role of ROLES) assert.equal(validateRole(role), true);
});

test('validateRole rejects any role outside the live set, including retired ones', () => {
  for (const role of ['manager', 'auditor', 'hr', 'stock', 'sales', '', null, undefined]) {
    assert.equal(validateRole(role), false);
  }
});
