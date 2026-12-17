const test = require('node:test');
const assert = require('node:assert/strict');

const { validateSections, buildReport, assertPeriod, REPORT_TYPES, CONTROL_TYPES } = require('./sox-report-calc');

test('REPORT_TYPES and CONTROL_TYPES are the expected fixed lists', () => {
  assert.deepEqual(REPORT_TYPES, ['quarterly_certification', 'annual_certification', 'control_testing_summary', 'deficiency_log']);
  assert.deepEqual(CONTROL_TYPES, ['preventive', 'detective']);
});

// --- assertPeriod ---

test('assertPeriod rejects a non-ISO date', () => {
  assert.throws(() => assertPeriod({ start: '2026/01/01', end: '2026-03-31' }), /YYYY-MM-DD/);
});

test('assertPeriod rejects end before start', () => {
  assert.throws(() => assertPeriod({ start: '2026-03-31', end: '2026-01-01' }), /on or after/);
});

test('assertPeriod accepts a valid range', () => {
  assert.doesNotThrow(() => assertPeriod({ start: '2026-01-01', end: '2026-03-31' }));
});

// --- validateSections ---

test('validateSections rejects an empty list', () => {
  assert.throws(() => validateSections([]), /non-empty/);
});

test('validateSections rejects a section with no title', () => {
  assert.throws(() => validateSections([{ process: 'Payroll' }]), /needs a title/);
});

test('validateSections rejects an unknown control_type', () => {
  assert.throws(() => validateSections([{ title: 'ITGC', control_type: 'vibes' }]), /control_type must be one of/);
});

test('validateSections normalizes null filters and trims text', () => {
  const sections = validateSections([{ title: '  Payroll  ', process: ' Payroll ', control_type: null }]);
  assert.deepEqual(sections, [{ title: 'Payroll', process: 'Payroll', control_type: null }]);
});

test('validateSections rejects more than 50 sections', () => {
  const sections = Array.from({ length: 51 }, (_, i) => ({ title: `Section ${i}` }));
  assert.throws(() => validateSections(sections), /at most 50/);
});

// --- buildReport ---

const CONTROLS = [
  { id: 'c1', code: 'PAY-01', name: 'Payroll master data changes approved', process: 'Payroll', control_type: 'preventive', owner_role: 'HR Lead', owner_name: null, status: 'active' },
  { id: 'c2', code: 'PAY-02', name: 'Payroll register reviewed', process: 'Payroll', control_type: 'detective', owner_role: 'Controller', owner_name: null, status: 'active' },
  { id: 'c3', code: 'ITGC-01', name: 'Quarterly user access review', process: 'IT general controls', control_type: 'detective', owner_role: 'IT Manager', owner_name: null, status: 'active' },
  { id: 'c4', code: 'INACTIVE-01', name: 'Retired control', process: 'Payroll', control_type: 'detective', owner_role: null, owner_name: null, status: 'inactive' },
];

const TEMPLATE = {
  name: 'Q3 Management Certification',
  report_type: 'quarterly_certification',
  sections: [
    { title: 'Payroll', process: 'Payroll', control_type: null },
    { title: 'ITGC', process: 'IT general controls', control_type: null },
  ],
};

const PERIOD = { start: '2026-07-01', end: '2026-09-30' };

test('buildReport requires template.sections', () => {
  assert.throws(() => buildReport({ template: {}, controls: [], runs: [], period: PERIOD }), /sections is required/);
});

test('buildReport groups controls into the template sections and excludes inactive controls', () => {
  const report = buildReport({ template: TEMPLATE, controls: CONTROLS, runs: [], period: PERIOD });
  assert.equal(report.sections.length, 2);
  const payroll = report.sections.find((s) => s.title === 'Payroll');
  assert.equal(payroll.totalControls, 2); // PAY-01, PAY-02 — not the inactive one
  assert.deepEqual(payroll.controls.map((c) => c.code), ['PAY-01', 'PAY-02']);
  const itgc = report.sections.find((s) => s.title === 'ITGC');
  assert.equal(itgc.totalControls, 1);
});

test('buildReport computes pass/fail counts from the latest run in period per control', () => {
  const runs = [
    { id: 'r1', control_id: 'c1', result: 'pass', tested_at: '2026-08-01T00:00:00Z', exception_count: 0, exceptions: [] },
    { id: 'r2', control_id: 'c2', result: 'fail', tested_at: '2026-08-05T00:00:00Z', exception_count: 2, exceptions: [{ sample: 'S1' }] },
    { id: 'r3', control_id: 'c3', result: 'pass', tested_at: '2026-06-01T00:00:00Z', exception_count: 0, exceptions: [] }, // outside period
  ];
  const report = buildReport({ template: TEMPLATE, controls: CONTROLS, runs, period: PERIOD });

  const payroll = report.sections.find((s) => s.title === 'Payroll');
  assert.equal(payroll.testedControls, 2);
  assert.equal(payroll.passCount, 1);
  assert.equal(payroll.failCount, 1);
  assert.equal(payroll.passRate, 50);

  const itgc = report.sections.find((s) => s.title === 'ITGC');
  assert.equal(itgc.testedControls, 0); // the only run for c3 is outside the period
  assert.equal(itgc.passRate, null);

  assert.equal(report.certificationSummary.totalControlsInScope, 3);
  assert.equal(report.certificationSummary.testedControls, 2);
  assert.equal(report.certificationSummary.neverTestedInPeriod, 1);
});

test('buildReport logs a deficiency as open when the last run in period still failed', () => {
  const runs = [
    { id: 'r1', control_id: 'c2', result: 'fail', tested_at: '2026-08-05T00:00:00Z', exception_count: 1, exceptions: [{ sample: 'S1' }] },
  ];
  const report = buildReport({ template: TEMPLATE, controls: CONTROLS, runs, period: PERIOD });
  assert.equal(report.deficiencyLog.length, 1);
  assert.equal(report.deficiencyLog[0].controlCode, 'PAY-02');
  assert.equal(report.deficiencyLog[0].status, 'open');
  assert.equal(report.certificationSummary.openDeficiencies, 1);
  assert.equal(report.certificationSummary.remediatedDuringPeriod, 0);
});

test('buildReport marks a deficiency remediated_in_period when a later run in period passed', () => {
  const runs = [
    { id: 'r1', control_id: 'c2', result: 'fail', tested_at: '2026-08-01T00:00:00Z', exception_count: 1, exceptions: [] },
    { id: 'r2', control_id: 'c2', result: 'pass', tested_at: '2026-09-01T00:00:00Z', exception_count: 0, exceptions: [] },
  ];
  const report = buildReport({ template: TEMPLATE, controls: CONTROLS, runs, period: PERIOD });
  assert.equal(report.deficiencyLog.length, 1);
  assert.equal(report.deficiencyLog[0].status, 'remediated_in_period');
  assert.equal(report.certificationSummary.openDeficiencies, 0);
  assert.equal(report.certificationSummary.remediatedDuringPeriod, 1);
});

test('buildReport produces no deficiency log entry for a control with only passing runs', () => {
  const runs = [
    { id: 'r1', control_id: 'c1', result: 'pass', tested_at: '2026-08-01T00:00:00Z', exception_count: 0, exceptions: [] },
  ];
  const report = buildReport({ template: TEMPLATE, controls: CONTROLS, runs, period: PERIOD });
  assert.equal(report.deficiencyLog.length, 0);
});

test('buildReport does not duplicate a deficiency entry when a control matches two sections', () => {
  const template = {
    name: 'Overlap',
    report_type: 'deficiency_log',
    sections: [
      { title: 'All detective', process: null, control_type: 'detective' },
      { title: 'Payroll', process: 'Payroll', control_type: null },
    ],
  };
  const runs = [
    { id: 'r1', control_id: 'c2', result: 'fail', tested_at: '2026-08-01T00:00:00Z', exception_count: 1, exceptions: [] },
  ];
  const report = buildReport({ template, controls: CONTROLS, runs, period: PERIOD });
  assert.equal(report.deficiencyLog.length, 1);
});
