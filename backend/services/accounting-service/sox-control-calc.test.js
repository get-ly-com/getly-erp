// Tests for SOX control library and control testing (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  KEY_CONTROLS,
  MIN_SAMPLE_SIZE,
  FREQUENCY_CYCLE_DAYS,
  validateControl,
  evaluateSample,
  testControl,
  rankOverdue,
} = require('./sox-control-calc');

const PERIOD = { start: '2026-10-01', end: '2026-12-31' };
const CONTROL = { code: 'P2P-03', frequency: 'weekly', requiresApproval: true };

const goodSample = (overrides = {}) => ({
  sampleId: 'S-001',
  evidenceRef: 'pay-run-2026-10-07.pdf',
  evidenceDate: '2026-10-07',
  preparer: 'ana@example.com',
  approver: 'bob@example.com',
  ...overrides,
});

test('key control library has owner, frequency and evidence requirement for every control', () => {
  assert.ok(KEY_CONTROLS.length >= 10);
  for (const control of KEY_CONTROLS) {
    assert.deepEqual(validateControl(control), [], `${control.code} should be valid`);
    assert.ok(control.ownerRole, `${control.code} needs an owner`);
    assert.ok(control.evidenceRequirement, `${control.code} needs an evidence requirement`);
  }
});

test('library control codes are unique', () => {
  const codes = KEY_CONTROLS.map((control) => control.code);
  assert.equal(new Set(codes).size, codes.length);
});

test('validateControl reports missing owner, unknown frequency and missing evidence requirement', () => {
  const errors = validateControl({ code: 'X-01', name: 'Test', frequency: 'hourly' });
  assert.ok(errors.some((message) => /owner/i.test(message)));
  assert.ok(errors.some((message) => /frequency/i.test(message)));
  assert.ok(errors.some((message) => /evidence/i.test(message)));
});

test('a sample with evidence in the period, approved by someone else, passes', () => {
  const result = evaluateSample(goodSample(), CONTROL, PERIOD);
  assert.deepEqual(result, { sampleId: 'S-001', passed: true, reasons: [] });
});

test('a sample with no evidence reference fails with evidence_missing', () => {
  const result = evaluateSample(goodSample({ evidenceRef: '   ' }), CONTROL, PERIOD);
  assert.equal(result.passed, false);
  assert.deepEqual(result.reasons.map((reason) => reason.code), ['evidence_missing']);
});

test('a sample with no evidence date fails with evidence_missing', () => {
  const result = evaluateSample(goodSample({ evidenceDate: null }), CONTROL, PERIOD);
  assert.deepEqual(result.reasons.map((reason) => reason.code), ['evidence_missing']);
});

test('evidence dated outside the period fails with outside_period, including both boundaries', () => {
  const before = evaluateSample(goodSample({ evidenceDate: '2026-09-30' }), CONTROL, PERIOD);
  const after = evaluateSample(goodSample({ evidenceDate: '2027-01-01' }), CONTROL, PERIOD);
  const onStart = evaluateSample(goodSample({ evidenceDate: '2026-10-01' }), CONTROL, PERIOD);
  const onEnd = evaluateSample(goodSample({ evidenceDate: '2026-12-31' }), CONTROL, PERIOD);
  assert.deepEqual(before.reasons.map((reason) => reason.code), ['outside_period']);
  assert.deepEqual(after.reasons.map((reason) => reason.code), ['outside_period']);
  assert.equal(onStart.passed, true);
  assert.equal(onEnd.passed, true);
});

test('preparer who also approved fails with sod_violation, ignoring case and spaces', () => {
  const result = evaluateSample(
    goodSample({ preparer: ' Ana@Example.com ', approver: 'ana@example.com' }),
    CONTROL,
    PERIOD,
  );
  assert.equal(result.passed, false);
  assert.deepEqual(result.reasons.map((reason) => reason.code), ['sod_violation']);
});

test('control requiring approval with no approver fails with approval_missing', () => {
  const result = evaluateSample(goodSample({ approver: '' }), CONTROL, PERIOD);
  assert.deepEqual(result.reasons.map((reason) => reason.code), ['approval_missing']);
});

test('control not requiring approval ignores missing approver', () => {
  const control = { ...CONTROL, requiresApproval: false };
  const result = evaluateSample(goodSample({ approver: null }), control, PERIOD);
  assert.equal(result.passed, true);
});

test('control requiring approval with no preparer fails with preparer_missing', () => {
  const result = evaluateSample(goodSample({ preparer: null }), CONTROL, PERIOD);
  assert.deepEqual(result.reasons.map((reason) => reason.code), ['preparer_missing']);
});

test('a control with enough clean samples in the period passes', () => {
  const samples = [1, 2, 3, 4, 5].map((n) => goodSample({ sampleId: `S-${n}`, evidenceDate: `2026-10-0${n}` }));
  const result = testControl({ control: CONTROL, samples, period: PERIOD });
  assert.equal(result.result, 'pass');
  assert.equal(result.sampleSize, 5);
  assert.equal(result.minimumSampleSize, MIN_SAMPLE_SIZE.weekly);
  assert.deepEqual(result.exceptions, []);
});

test('one bad sample fails the control and is reported with its sample id and reason', () => {
  const samples = [
    goodSample({ sampleId: 'S-1' }),
    goodSample({ sampleId: 'S-2' }),
    goodSample({ sampleId: 'S-3' }),
    goodSample({ sampleId: 'S-4' }),
    goodSample({ sampleId: 'S-5', approver: 'ana@example.com' }),
  ];
  const result = testControl({ control: CONTROL, samples, period: PERIOD });
  assert.equal(result.result, 'fail');
  assert.equal(result.exceptions.length, 1);
  assert.equal(result.exceptions[0].sampleId, 'S-5');
  assert.deepEqual(result.exceptions[0].reasons.map((reason) => reason.code), ['sod_violation']);
});

test('samples outside the period are exceptions but do not count toward sample size', () => {
  const samples = [
    goodSample({ sampleId: 'A' }),
    goodSample({ sampleId: 'B', evidenceDate: '2025-10-01' }),
    goodSample({ sampleId: 'C' }),
    goodSample({ sampleId: 'D' }),
    goodSample({ sampleId: 'E' }),
  ];
  const result = testControl({ control: CONTROL, samples, period: PERIOD });
  assert.equal(result.sampleSize, 4);
  assert.equal(result.result, 'fail');
  assert.deepEqual(result.exceptions.map((item) => item.sampleId), ['B']);
  assert.ok(result.controlReasons.includes('insufficient_sample_size'));
});

test('a control with no samples fails with insufficient_sample_size', () => {
  const result = testControl({ control: CONTROL, samples: [], period: PERIOD });
  assert.equal(result.result, 'fail');
  assert.equal(result.sampleSize, 0);
  assert.deepEqual(result.controlReasons, ['insufficient_sample_size']);
});

test('an annual control needs only one sample to pass', () => {
  const annual = { code: 'ITGC-02', frequency: 'annually', requiresApproval: true };
  const result = testControl({ control: annual, samples: [goodSample()], period: PERIOD });
  assert.equal(result.result, 'pass');
  assert.equal(result.minimumSampleSize, 1);
});

test('invalid period is rejected', () => {
  assert.throws(() => testControl({ control: CONTROL, samples: [], period: { start: '2026-12-31', end: '2026-10-01' } }), /period/i);
  assert.throws(() => testControl({ control: CONTROL, samples: [], period: { start: 'bad', end: '2026-10-01' } }), /period/i);
});

test('maps a unique-violation database error to a 409 conflict', () => {
  const { conflictFromDatabaseError } = require('./sox-control-calc');
  const conflict = conflictFromDatabaseError({ code: '23505', message: 'duplicate key' });
  assert.equal(conflict.status, 409);
  assert.match(conflict.message, /already exists/);
  assert.equal(conflictFromDatabaseError({ code: '42P01' }), null);
  assert.equal(conflictFromDatabaseError(null), null);
});

// ---- rankOverdue (control testing automation: compliance.sox_control_overdue's read side) ----

test('every scheduled frequency has a calendar cycle length, per_event does not', () => {
  for (const frequency of ['daily', 'weekly', 'monthly', 'quarterly', 'annually']) {
    assert.ok(FREQUENCY_CYCLE_DAYS[frequency] > 0, `${frequency} needs a cycle length`);
  }
  assert.equal(FREQUENCY_CYCLE_DAYS.per_event, undefined);
});

test('rankOverdue orders the most overdue control first', () => {
  const rows = [
    { code: 'R2R-02', next_due: '2026-12-01' },
    { code: 'P2P-03', next_due: '2026-11-01' },
    { code: 'ITGC-01', next_due: '2026-12-10' },
  ];
  const ranked = rankOverdue(rows, '2026-12-15');
  assert.deepEqual(ranked.map((row) => row.code), ['P2P-03', 'R2R-02', 'ITGC-01']);
  assert.equal(ranked[0].days_overdue, 44);
  assert.equal(ranked[2].days_overdue, 5);
});

test('rankOverdue breaks ties by control code', () => {
  const rows = [
    { code: 'R2R-02', next_due: '2026-12-01' },
    { code: 'ITGC-01', next_due: '2026-12-01' },
  ];
  const ranked = rankOverdue(rows, '2026-12-15');
  assert.deepEqual(ranked.map((row) => row.code), ['ITGC-01', 'R2R-02']);
});

test('rankOverdue drops rows with a missing or malformed next_due instead of throwing', () => {
  const rows = [
    { code: 'A', next_due: null },
    { code: 'B', next_due: 'not-a-date' },
    { code: 'C', next_due: '2026-12-01' },
  ];
  const ranked = rankOverdue(rows, '2026-12-15');
  assert.deepEqual(ranked.map((row) => row.code), ['C']);
});

test('rankOverdue rejects a malformed asOf', () => {
  assert.throws(() => rankOverdue([], 'bad-date'), /asOf/i);
});
