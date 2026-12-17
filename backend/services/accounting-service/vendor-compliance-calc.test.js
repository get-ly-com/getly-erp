// Tests for vendor compliance automation (pure functions). Focused heavily on classifyStatus,
// the expiry-flagging logic this gap item is actually about.
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  KINDS, MIN_TIERS, STATUSES, EXPIRING_WITHIN_DAYS,
  classifyStatus, parseRequirementInput, summarizeChecklist, summarizeFlags,
} = require('./vendor-compliance-calc');

const TODAY = new Date('2026-12-17T12:00:00Z');
const daysFromToday = (n) => {
  const d = new Date(TODAY);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
};

// ---------- classifyStatus ----------

test('no evidence at all is missing', () => {
  assert.equal(classifyStatus(null, TODAY), 'missing');
  assert.equal(classifyStatus(undefined, TODAY), 'missing');
  assert.equal(classifyStatus({}, TODAY), 'missing');
});

test('evidence present with no expiry date is valid (e.g. a signed NDA)', () => {
  assert.equal(classifyStatus({ evidenceId: 'e1', expiresOn: null }, TODAY), 'valid');
});

test('an expiry date strictly in the past is expired', () => {
  assert.equal(classifyStatus({ evidenceId: 'e1', expiresOn: daysFromToday(-1) }, TODAY), 'expired');
  assert.equal(classifyStatus({ evidenceId: 'e1', expiresOn: daysFromToday(-365) }, TODAY), 'expired');
});

test('today itself is not expired', () => {
  assert.equal(classifyStatus({ evidenceId: 'e1', expiresOn: daysFromToday(0) }, TODAY), 'expiring');
});

test(`expiry within ${EXPIRING_WITHIN_DAYS} days is expiring`, () => {
  assert.equal(classifyStatus({ evidenceId: 'e1', expiresOn: daysFromToday(1) }, TODAY), 'expiring');
  assert.equal(classifyStatus({ evidenceId: 'e1', expiresOn: daysFromToday(EXPIRING_WITHIN_DAYS) }, TODAY), 'expiring');
});

test(`expiry just past the ${EXPIRING_WITHIN_DAYS}-day window is valid`, () => {
  assert.equal(classifyStatus({ evidenceId: 'e1', expiresOn: daysFromToday(EXPIRING_WITHIN_DAYS + 1) }, TODAY), 'valid');
  assert.equal(classifyStatus({ evidenceId: 'e1', expiresOn: daysFromToday(365) }, TODAY), 'valid');
});

test('an unparsable expiry date falls back to valid, not a crash', () => {
  assert.equal(classifyStatus({ evidenceId: 'e1', expiresOn: 'not-a-date' }, TODAY), 'valid');
});

test('accepts a Date object for expiresOn, not just a string', () => {
  assert.equal(classifyStatus({ evidenceId: 'e1', expiresOn: new Date(daysFromToday(-2)) }, TODAY), 'expired');
});

test('defaults today to now when not given (sanity check only, no fixed assertion on value)', () => {
  const status = classifyStatus({ evidenceId: 'e1', expiresOn: daysFromToday(-1) });
  assert.ok(STATUSES.includes(status));
});

// ---------- parseRequirementInput ----------

test('parseRequirementInput accepts a minimal valid requirement and defaults minTier/active/title', () => {
  const parsed = parseRequirementInput({ kind: 'insurance' });
  assert.equal(parsed.kind, 'insurance');
  assert.equal(parsed.min_tier, 'low');
  assert.equal(parsed.active, true);
  assert.equal(parsed.title, 'Insurance certificate');
});

test('parseRequirementInput accepts every recognised kind', () => {
  KINDS.forEach((kind) => {
    assert.equal(parseRequirementInput({ kind, title: 'x' }).kind, kind);
  });
});

test('parseRequirementInput accepts every recognised minTier', () => {
  MIN_TIERS.forEach((minTier) => {
    assert.equal(parseRequirementInput({ kind: 'nda', minTier, title: 'x' }).min_tier, minTier);
  });
});

test('parseRequirementInput rejects an unknown kind', () => {
  assert.throws(() => parseRequirementInput({ kind: 'sanctions_screening' }), /kind must be one of/);
});

test('parseRequirementInput rejects an unknown minTier', () => {
  assert.throws(() => parseRequirementInput({ kind: 'w9', minTier: 'critical' }), /minTier must be one of/);
});

test('parseRequirementInput rejects an empty or overlong title', () => {
  assert.throws(() => parseRequirementInput({ kind: 'w9', title: '' }), /title must be/);
  assert.throws(() => parseRequirementInput({ kind: 'w9', title: 'x'.repeat(201) }), /title must be/);
});

test('parseRequirementInput honours an explicit active:false', () => {
  assert.equal(parseRequirementInput({ kind: 'dpa', title: 'x', active: false }).active, false);
});

test('parseRequirementInput treats a non-object input as an empty requirement and rejects it', () => {
  assert.throws(() => parseRequirementInput(null), /kind must be one of/);
  assert.throws(() => parseRequirementInput('nope'), /kind must be one of/);
});

// ---------- summarizeChecklist ----------

const checklistRow = (overrides = {}) => ({
  kind: 'insurance', title: 'Insurance certificate', min_tier: 'low',
  evidence_id: null, issued_on: null, expires_on: null, status: 'missing',
  ...overrides,
});

test('an empty checklist is compliant', () => {
  const summary = summarizeChecklist([]);
  assert.equal(summary.checked, 0);
  assert.equal(summary.compliant, true);
  STATUSES.forEach((status) => assert.equal(summary.counts[status], 0));
});

test('a missing or non-array row list is treated as empty', () => {
  assert.equal(summarizeChecklist(undefined).checked, 0);
  assert.equal(summarizeChecklist('nope').checked, 0);
});

test('a checklist with only valid rows is compliant', () => {
  const summary = summarizeChecklist([checklistRow({ status: 'valid', evidence_id: 'e1' })]);
  assert.equal(summary.compliant, true);
  assert.equal(summary.counts.valid, 1);
});

test('any missing, expired, or expiring row makes the vendor non-compliant', () => {
  assert.equal(summarizeChecklist([checklistRow({ status: 'missing' })]).compliant, false);
  assert.equal(summarizeChecklist([checklistRow({ status: 'expired', evidence_id: 'e1' })]).compliant, false);
  assert.equal(summarizeChecklist([checklistRow({ status: 'expiring', evidence_id: 'e1' })]).compliant, false);
});

test('an unrecognised status from the database falls back to missing, not a crash', () => {
  const summary = summarizeChecklist([checklistRow({ status: 'mystery' })]);
  assert.equal(summary.rows[0].status, 'missing');
  assert.equal(summary.counts.missing, 1);
});

test('checklist rows are shaped to camelCase with labels', () => {
  const summary = summarizeChecklist([checklistRow({ status: 'expiring', evidence_id: 'e1', expires_on: '2027-01-01' })]);
  const row = summary.rows[0];
  assert.equal(row.evidenceId, 'e1');
  assert.equal(row.expiresOn, '2027-01-01');
  assert.equal(row.kindLabel, 'Insurance certificate');
  assert.equal(row.statusLabel, 'Expiring soon');
});

// ---------- summarizeFlags ----------

const flagRow = (overrides = {}) => ({
  profile_id: 'p1', vendor_name: 'Acme Supplies', tier: 'high',
  missing_count: 1, expired_count: 0, expiring_count: 0, worst_status: 'missing',
  ...overrides,
});

test('no flagged vendors gives a clean, empty summary', () => {
  const summary = summarizeFlags([]);
  assert.equal(summary.flaggedVendors, 0);
  assert.equal(summary.needsAttention, 0);
  assert.deepEqual(summary.rows, []);
});

test('needsAttention counts missing and expired but not merely-expiring vendors', () => {
  const summary = summarizeFlags([
    flagRow({ profile_id: 'p1', worst_status: 'missing' }),
    flagRow({ profile_id: 'p2', worst_status: 'expired' }),
    flagRow({ profile_id: 'p3', worst_status: 'expiring' }),
  ]);
  assert.equal(summary.flaggedVendors, 3);
  assert.equal(summary.needsAttention, 2);
});

test('flag rows are shaped to camelCase', () => {
  const summary = summarizeFlags([flagRow()]);
  assert.equal(summary.rows[0].vendorName, 'Acme Supplies');
  assert.equal(summary.rows[0].missingCount, 1);
});
