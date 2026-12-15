// Tests for competency gaps, certificate expiry and training suggestions.
// Run from this folder: node --test competency-certs-calc.test.js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const {
  addMonths,
  daysBetween,
  certExpiry,
  certStatus,
  employeeCertCompliance,
  complianceReport,
  expiringCertificates,
  latestLevels,
  employeeGaps,
  teamGaps,
  suggestTraining,
  suggestTeamTraining,
  validateLevel,
  validateDate,
  validateEvidenceUrl
} = require('./competency-certs-calc');

const ALICE = { id: 'e1', first_name: 'Alice', last_name: 'Ng', job_title: 'Electrician', department_id: 'd1' };
const BOB = { id: 'e2', first_name: 'Bob', last_name: 'Ray', job_title: ' electrician ', department_id: 'd1' };
const CARA = { id: 'e3', first_name: 'Cara', last_name: 'Li', job_title: 'Clerk', department_id: 'd2' };

// ---------------------------------------------------------------- date maths

test('addMonths keeps the day when the month has it', () => {
  assert.equal(addMonths('2027-03-15', 12), '2028-03-15');
  assert.equal(addMonths('2027-11-30', 3), '2028-02-29');
});

test('addMonths clamps month-end to the last day of a shorter month', () => {
  assert.equal(addMonths('2027-01-31', 1), '2027-02-28');
  assert.equal(addMonths('2028-01-31', 1), '2028-02-29');
  assert.equal(addMonths('2027-08-31', 1), '2027-09-30');
});

test('addMonths moves a leap day to 28 February in a common year', () => {
  assert.equal(addMonths('2028-02-29', 12), '2029-02-28');
  assert.equal(addMonths('2028-02-29', 48), '2032-02-29');
});

test('daysBetween counts whole calendar days', () => {
  assert.equal(daysBetween('2027-12-31', '2028-01-01'), 1);
  assert.equal(daysBetween('2028-03-01', '2028-02-28'), -2);
});

// ---------------------------------------------------------------- certificate status

const FIRST_AID = { id: 't1', name: 'First aid', validity_months: 36, renewal_lead_days: 30, mandatory_job_titles: ['Electrician'] };
const FORKLIFT = { id: 't2', name: 'Forklift', validity_months: 12, renewal_lead_days: 60, mandatory_job_titles: [] };
const DEGREE = { id: 't3', name: 'Degree', validity_months: null, renewal_lead_days: 30, mandatory_job_titles: ['Clerk'] };

test('certExpiry prefers the stored expiry date, else issue date plus validity, else never', () => {
  assert.equal(certExpiry({ issued_on: '2027-01-01', expires_on: '2027-06-30' }, FIRST_AID), '2027-06-30');
  assert.equal(certExpiry({ issued_on: '2027-01-31', expires_on: null }, { validity_months: 1 }), '2027-02-28');
  assert.equal(certExpiry({ issued_on: '2027-01-01' }, DEGREE), null);
});

test('certStatus: still valid on the expiry day, expired the day after', () => {
  const cert = { issued_on: '2026-01-01', expires_on: '2027-05-10' };
  const onDay = certStatus(cert, FIRST_AID, '2027-05-10');
  assert.equal(onDay.status, 'expiring');
  assert.equal(onDay.days_left, 0);
  const after = certStatus(cert, FIRST_AID, '2027-05-11');
  assert.equal(after.status, 'expired');
  assert.equal(after.days_left, -1);
});

test('certStatus: expiring exactly at the lead window edge, valid one day before it', () => {
  const cert = { issued_on: '2026-01-01', expires_on: '2027-05-31' };
  assert.equal(certStatus(cert, FIRST_AID, '2027-05-01').status, 'expiring');
  assert.equal(certStatus(cert, FIRST_AID, '2027-04-30').status, 'valid');
});

test('certStatus: a certificate with no expiry is always valid', () => {
  const result = certStatus({ issued_on: '2001-01-01' }, DEGREE, '2040-01-01');
  assert.equal(result.status, 'valid');
  assert.equal(result.expires_on, null);
  assert.equal(result.days_left, null);
});

test('certStatus: a certificate issued in the future is not yet valid', () => {
  assert.equal(certStatus({ issued_on: '2027-06-01' }, FORKLIFT, '2027-05-01').status, 'not_yet_valid');
});

// ---------------------------------------------------------------- compliance

test('employeeCertCompliance flags a missing mandatory certificate for the job title (case and spaces ignored)', () => {
  const result = employeeCertCompliance({ employee: BOB, certTypes: [FIRST_AID, FORKLIFT, DEGREE], certs: [], today: '2027-05-01' });
  assert.equal(result.items.length, 1);
  assert.equal(result.items[0].cert_type_id, 't1');
  assert.equal(result.items[0].status, 'missing');
  assert.equal(result.items[0].mandatory, true);
  assert.equal(result.compliant, false);
});

test('employeeCertCompliance keeps the longest-lasting certificate of a type and lists optional ones held', () => {
  const certs = [
    { id: 'c1', employee_id: 'e1', cert_type_id: 't1', issued_on: '2023-01-01', expires_on: '2026-01-01' },
    { id: 'c2', employee_id: 'e1', cert_type_id: 't1', issued_on: '2026-02-01', expires_on: null },
    { id: 'c3', employee_id: 'e1', cert_type_id: 't2', issued_on: '2026-06-01', expires_on: null }
  ];
  const result = employeeCertCompliance({ employee: ALICE, certTypes: [FIRST_AID, FORKLIFT], certs, today: '2027-05-01' });
  const aid = result.items.find((item) => item.cert_type_id === 't1');
  assert.equal(aid.certificate_id, 'c2');
  assert.equal(aid.expires_on, '2029-02-01');
  assert.equal(aid.status, 'valid');
  const fork = result.items.find((item) => item.cert_type_id === 't2');
  assert.equal(fork.mandatory, false);
  assert.equal(fork.status, 'expiring'); // expires 2027-06-01, 31 days left, inside the 60-day lead window
});

test('employeeCertCompliance: optional expired certificate does not break compliance', () => {
  const certs = [
    { id: 'c1', employee_id: 'e1', cert_type_id: 't1', issued_on: '2026-02-01' },
    { id: 'c3', employee_id: 'e1', cert_type_id: 't2', issued_on: '2025-01-01' }
  ];
  const result = employeeCertCompliance({ employee: ALICE, certTypes: [FIRST_AID, FORKLIFT], certs, today: '2027-05-01' });
  assert.equal(result.items.find((item) => item.cert_type_id === 't2').status, 'expired');
  assert.equal(result.compliant, true);
});

test('complianceReport groups by team and counts statuses', () => {
  const certs = [{ id: 'c1', employee_id: 'e1', cert_type_id: 't1', issued_on: '2024-05-20' }]; // expires 2027-05-20
  const report = complianceReport({ employees: [ALICE, BOB, CARA], certTypes: [FIRST_AID, DEGREE], certs, today: '2027-05-01' });
  const d1 = report.teams.find((team) => team.department_id === 'd1');
  assert.equal(d1.people, 2);
  assert.equal(d1.mandatory_required, 2);
  assert.equal(d1.counts.expiring, 1);
  assert.equal(d1.counts.missing, 1);
  assert.equal(d1.compliance_pct, 50);
  assert.equal(d1.compliant_people, 1);
  const d2 = report.teams.find((team) => team.department_id === 'd2');
  assert.equal(d2.counts.missing, 1);
  assert.equal(d2.compliance_pct, 0);
  assert.equal(report.totals.mandatory_required, 3);
  assert.equal(report.totals.compliance_pct, 33.3);
});

test('complianceReport: a team with nothing mandatory is 100% compliant', () => {
  const report = complianceReport({ employees: [CARA], certTypes: [FIRST_AID], certs: [], today: '2027-05-01' });
  assert.equal(report.teams[0].mandatory_required, 0);
  assert.equal(report.teams[0].compliance_pct, 100);
});

test('expiringCertificates lists expired and expiring ones, soonest first, within the extra window', () => {
  const certs = [
    { id: 'a', employee_id: 'e1', cert_type_id: 't1', issued_on: '2024-05-20' },
    { id: 'b', employee_id: 'e2', cert_type_id: 't1', issued_on: '2024-04-20' },
    { id: 'c', employee_id: 'e3', cert_type_id: 't1', issued_on: '2026-01-01' }
  ];
  const list = expiringCertificates({ employees: [ALICE, BOB, CARA], certTypes: [FIRST_AID], certs, today: '2027-05-01' });
  assert.deepEqual(list.map((row) => row.certificate_id), ['b', 'a']);
  assert.equal(list[0].status, 'expired');
  const wider = expiringCertificates({ employees: [ALICE, BOB, CARA], certTypes: [FIRST_AID], certs, today: '2027-05-01', withinDays: 2000 });
  assert.equal(wider.length, 3);
});

// ---------------------------------------------------------------- competency gaps

const COMPETENCIES = [
  { id: 'k1', name: 'Wiring' },
  { id: 'k2', name: 'Safety' },
  { id: 'k3', name: 'Customer care' }
];
const ROLE_LEVELS = [
  { job_title: 'Electrician', competency_id: 'k1', required_level: 4, is_critical: false },
  { job_title: 'electrician', competency_id: 'k2', required_level: 5, is_critical: true },
  { job_title: 'Electrician', competency_id: 'k3', required_level: 2, is_critical: false }
];

test('latestLevels keeps the newest assessment per person and competency', () => {
  const levels = latestLevels([
    { employee_id: 'e1', competency_id: 'k1', level: 2, assessed_on: '2027-01-01' },
    { employee_id: 'e1', competency_id: 'k1', level: 3, assessed_on: '2027-03-01' },
    { employee_id: 'e1', competency_id: 'k1', level: 1, assessed_on: '2026-12-01' }
  ]);
  assert.equal(levels.get('e1').get('k1'), 3);
});

test('employeeGaps: gap = required - assessed, critical gaps weigh double, biggest priority first', () => {
  const assessments = [
    { employee_id: 'e1', competency_id: 'k1', level: 1, assessed_on: '2027-01-01' },
    { employee_id: 'e1', competency_id: 'k2', level: 3, assessed_on: '2027-01-01' },
    { employee_id: 'e1', competency_id: 'k3', level: 5, assessed_on: '2027-01-01' }
  ];
  const result = employeeGaps({ employee: ALICE, roleLevels: ROLE_LEVELS, assessments, competencies: COMPETENCIES });
  assert.deepEqual(result.gaps.map((gap) => [gap.competency_id, gap.gap, gap.priority]), [['k2', 2, 4], ['k1', 3, 3]]);
  assert.equal(result.gaps[0].rank, 1);
  // over-qualified: shows as surplus, never a negative gap
  assert.deepEqual(result.surplus.map((item) => [item.competency_id, item.surplus]), [['k3', 3]]);
  assert.equal(result.met_count, 1);
  assert.equal(result.required_count, 3);
  // readiness: (1 + 3 + 2) / (4 + 5 + 2)
  assert.equal(result.readiness_pct, 54.5);
});

test('employeeGaps: an unassessed competency counts as level 0', () => {
  const result = employeeGaps({ employee: ALICE, roleLevels: ROLE_LEVELS, assessments: [], competencies: COMPETENCIES });
  assert.equal(result.gaps.length, 3);
  assert.equal(result.gaps.find((gap) => gap.competency_id === 'k1').assessed_level, 0);
  assert.equal(result.gaps.find((gap) => gap.competency_id === 'k1').assessed, false);
  assert.equal(result.readiness_pct, 0);
});

test('employeeGaps: no requirements for the job title gives no gaps and no readiness score', () => {
  const result = employeeGaps({ employee: CARA, roleLevels: ROLE_LEVELS, assessments: [], competencies: COMPETENCIES });
  assert.equal(result.required_count, 0);
  assert.deepEqual(result.gaps, []);
  assert.equal(result.readiness_pct, null);
});

test('employeeGaps: an employee with no job title has no requirements', () => {
  const result = employeeGaps({ employee: { id: 'e9', job_title: null }, roleLevels: ROLE_LEVELS, assessments: [], competencies: COMPETENCIES });
  assert.equal(result.required_count, 0);
});

test('teamGaps sums gaps per competency across the team, biggest first', () => {
  const assessments = [
    { employee_id: 'e1', competency_id: 'k1', level: 4, assessed_on: '2027-01-01' },
    { employee_id: 'e2', competency_id: 'k1', level: 2, assessed_on: '2027-01-01' }
  ];
  const report = teamGaps({ employees: [ALICE, BOB, CARA], roleLevels: ROLE_LEVELS, assessments, competencies: COMPETENCIES });
  assert.equal(report.people.length, 3);
  assert.deepEqual(report.competencies.map((row) => [row.competency_id, row.people_with_gap, row.total_gap]),
    [['k2', 2, 10], ['k3', 2, 4], ['k1', 1, 2]]);
  assert.equal(report.people_without_requirements, 1);
});

// ---------------------------------------------------------------- training suggestions

const COURSES = [
  { id: 'c-wiring', title: 'Wiring basics' },
  { id: 'c-safety', title: 'Site safety' },
  { id: 'c-combo', title: 'Electrician bootcamp' },
  { id: 'c-none', title: 'Excel' }
];
const TAGS = [
  { course_id: 'c-wiring', competency_id: 'k1', target_level: 3 },
  { course_id: 'c-safety', competency_id: 'k2', target_level: 5 },
  { course_id: 'c-combo', competency_id: 'k1', target_level: 4 },
  { course_id: 'c-combo', competency_id: 'k2', target_level: 4 }
];

test('suggestTraining picks a course covering several gaps first, then what is left', () => {
  const gaps = [
    { competency_id: 'k1', required_level: 4, assessed_level: 1, gap: 3, priority: 3 },
    { competency_id: 'k2', required_level: 5, assessed_level: 3, gap: 2, priority: 4 }
  ];
  const result = suggestTraining({ gaps, courses: COURSES, courseCompetencies: TAGS });
  assert.deepEqual(result.suggestions.map((row) => row.course_id), ['c-combo', 'c-safety']);
  assert.deepEqual(result.suggestions[0].covers.map((c) => [c.competency_id, c.from_level, c.to_level]), [['k1', 1, 4], ['k2', 3, 4]]);
  assert.equal(result.suggestions[0].points, 4);
  assert.deepEqual(result.suggestions[1].covers.map((c) => [c.competency_id, c.from_level, c.to_level]), [['k2', 4, 5]]);
  assert.deepEqual(result.uncovered, []);
});

test('suggestTraining never counts a course that only reaches the current level, and reports gaps no course covers', () => {
  const gaps = [
    { competency_id: 'k1', required_level: 4, assessed_level: 3, gap: 1, priority: 1 },
    { competency_id: 'k3', required_level: 2, assessed_level: 0, gap: 2, priority: 2 }
  ];
  const result = suggestTraining({ gaps, courses: COURSES, courseCompetencies: TAGS });
  assert.deepEqual(result.suggestions.map((row) => row.course_id), ['c-combo']);
  assert.deepEqual(result.uncovered.map((row) => [row.competency_id, row.remaining_gap]), [['k3', 2]]);
});

test('suggestTraining with no gaps suggests nothing', () => {
  const result = suggestTraining({ gaps: [], courses: COURSES, courseCompetencies: TAGS });
  assert.deepEqual(result.suggestions, []);
});

test('suggestTraining respects the limit', () => {
  const gaps = [
    { competency_id: 'k1', required_level: 4, assessed_level: 1, gap: 3, priority: 3 },
    { competency_id: 'k2', required_level: 5, assessed_level: 3, gap: 2, priority: 4 }
  ];
  assert.equal(suggestTraining({ gaps, courses: COURSES, courseCompetencies: TAGS, limit: 1 }).suggestions.length, 1);
});

test('suggestTeamTraining ranks courses by how many people and gap points they cover', () => {
  const people = [
    { employee_id: 'e1', gaps: [{ competency_id: 'k2', required_level: 5, assessed_level: 4, gap: 1, priority: 2 }] },
    { employee_id: 'e2', gaps: [{ competency_id: 'k2', required_level: 5, assessed_level: 2, gap: 3, priority: 6 }] }
  ];
  const result = suggestTeamTraining({ people, courses: COURSES, courseCompetencies: TAGS });
  assert.equal(result[0].course_id, 'c-safety');
  assert.equal(result[0].people, 2);
  assert.deepEqual(result[0].employee_ids, ['e1', 'e2']);
});

// ---------------------------------------------------------------- validation

test('validateLevel accepts whole numbers 1 to 5 only', () => {
  assert.equal(validateLevel('3'), 3);
  assert.throws(() => validateLevel(0), /1 to 5/);
  assert.throws(() => validateLevel(2.5), /1 to 5/);
  assert.throws(() => validateLevel(6), /1 to 5/);
});

test('validateDate rejects impossible dates such as 29 February in a common year', () => {
  assert.equal(validateDate('2028-02-29', 'bad'), '2028-02-29');
  assert.throws(() => validateDate('2027-02-29', 'Enter a real date'), /real date/);
  assert.throws(() => validateDate('2027-13-01', 'Enter a real date'), /real date/);
});

test('validateEvidenceUrl allows only http(s) links', () => {
  assert.equal(validateEvidenceUrl(''), null);
  assert.equal(validateEvidenceUrl('https://files.example.com/a.pdf'), 'https://files.example.com/a.pdf');
  assert.throws(() => validateEvidenceUrl('javascript:alert(1)'), /https/);
});
