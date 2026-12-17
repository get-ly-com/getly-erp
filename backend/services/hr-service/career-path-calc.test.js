// Tests for career pathing: matching an employee to a role profile, deriving candidate next roles from
// grade rank when no explicit edge exists, and merging explicit career_steps edges with that fallback.
// Run from this folder: node --test career-path-calc.test.js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { normTitle, matchRoleProfile, rankOf, deriveCandidates, buildOptions } = require('./career-path-calc');

const ROLE_JUNIOR = { id: 'r1', title: 'Electrician', department_id: 'd1', grade_id: 'g1', status: 'active' };
const ROLE_SENIOR = { id: 'r2', title: 'Senior Electrician', department_id: 'd1', grade_id: 'g2', status: 'active' };
const ROLE_LEAD = { id: 'r3', title: 'Lead Electrician', department_id: 'd1', grade_id: 'g3', status: 'active' };
const ROLE_PEER = { id: 'r4', title: 'Plumber', department_id: 'd1', grade_id: 'g1', status: 'active' };
const ROLE_OTHER_DEPT = { id: 'r5', title: 'Senior Clerk', department_id: 'd2', grade_id: 'g2', status: 'active' };
const ROLE_DRAFT = { id: 'r6', title: 'Draft Electrician', department_id: 'd1', grade_id: 'g2', status: 'draft' };

const GRADES_BY_ID = new Map([
  ['g1', { id: 'g1', rank: 1 }],
  ['g2', { id: 'g2', rank: 2 }],
  ['g3', { id: 'g3', rank: 3 }]
]);

// ---------------------------------------------------------------- normTitle / matchRoleProfile

test('normTitle trims and lower-cases, and is blank for anything else', () => {
  assert.equal(normTitle('  Electrician  '), 'electrician');
  assert.equal(normTitle(null), '');
  assert.equal(normTitle(42), '');
});

test('matchRoleProfile finds the role profile with the same title, case and edges ignored', () => {
  const employee = { job_title: ' electrician ', department_id: 'd1' };
  assert.equal(matchRoleProfile([ROLE_JUNIOR, ROLE_SENIOR], employee).id, 'r1');
});

test('matchRoleProfile prefers the role profile in the employee’s own department when the title is shared', () => {
  const sameTitleOtherDept = { ...ROLE_OTHER_DEPT, title: 'Electrician', department_id: 'd3' };
  const employee = { job_title: 'Electrician', department_id: 'd1' };
  assert.equal(matchRoleProfile([sameTitleOtherDept, ROLE_JUNIOR], employee).id, 'r1');
});

test('matchRoleProfile returns null when no role profile has that title', () => {
  assert.equal(matchRoleProfile([ROLE_JUNIOR], { job_title: 'Nobody', department_id: 'd1' }), null);
});

test('matchRoleProfile returns null when the employee has no job title', () => {
  assert.equal(matchRoleProfile([ROLE_JUNIOR], { job_title: '', department_id: 'd1' }), null);
});

// ---------------------------------------------------------------- rankOf

test('rankOf reads the grade’s rank, and is null for an unknown or missing grade', () => {
  assert.equal(rankOf(GRADES_BY_ID, 'g2'), 2);
  assert.equal(rankOf(GRADES_BY_ID, 'g9'), null);
  assert.equal(rankOf(GRADES_BY_ID, null), null);
});

// ---------------------------------------------------------------- deriveCandidates

test('deriveCandidates finds a promotion one grade up and a sideways move at the same grade, same department', () => {
  const roleProfiles = [ROLE_JUNIOR, ROLE_SENIOR, ROLE_LEAD, ROLE_PEER, ROLE_OTHER_DEPT];
  const candidates = deriveCandidates({ currentProfile: ROLE_JUNIOR, roleProfiles, gradesById: GRADES_BY_ID });
  const byId = new Map(candidates.map((row) => [row.role.id, row.kind]));
  assert.equal(byId.get('r2'), 'promotion');
  assert.equal(byId.get('r4'), 'sideways');
  assert.equal(byId.has('r3'), false, 'two grades up is not a direct candidate');
  assert.equal(byId.has('r5'), false, 'a different department is never a candidate');
});

test('deriveCandidates excludes draft and archived role profiles', () => {
  const roleProfiles = [ROLE_JUNIOR, ROLE_DRAFT];
  const candidates = deriveCandidates({ currentProfile: ROLE_JUNIOR, roleProfiles, gradesById: GRADES_BY_ID });
  assert.equal(candidates.length, 0);
});

test('deriveCandidates returns nothing when the role has no department or its grade is unranked', () => {
  const noDept = { ...ROLE_JUNIOR, department_id: null };
  assert.deepEqual(deriveCandidates({ currentProfile: noDept, roleProfiles: [ROLE_SENIOR], gradesById: GRADES_BY_ID }), []);
  const noGrade = { ...ROLE_JUNIOR, grade_id: 'missing' };
  assert.deepEqual(deriveCandidates({ currentProfile: noGrade, roleProfiles: [ROLE_SENIOR], gradesById: GRADES_BY_ID }), []);
});

// ---------------------------------------------------------------- buildOptions

test('buildOptions lists explicit edges, promotions before sideways moves', () => {
  const steps = [
    { to: { id: 'r4', title: 'Plumber', department_id: 'd1' }, kind: 'sideways', typical_months: null, notes: null },
    { to: { id: 'r2', title: 'Senior Electrician', department_id: 'd1' }, kind: 'promotion', typical_months: 18, notes: 'Needs site-lead sign-off' }
  ];
  const options = buildOptions({ currentProfile: ROLE_JUNIOR, steps, derived: [] });
  assert.deepEqual(options.map((o) => o.to_role_id), ['r2', 'r4']);
  assert.equal(options[0].source, 'explicit');
  assert.equal(options[0].typical_months, 18);
  assert.equal(options[0].notes, 'Needs site-lead sign-off');
});

test('buildOptions falls back to derived candidates only for roles with no explicit edge', () => {
  const derived = [{ role: ROLE_SENIOR, kind: 'promotion' }, { role: ROLE_PEER, kind: 'sideways' }];
  const options = buildOptions({ currentProfile: ROLE_JUNIOR, steps: [], derived });
  assert.equal(options.length, 2);
  assert.ok(options.every((o) => o.source === 'derived'));
  assert.equal(options[0].to_role_id, 'r2', 'promotion sorts before sideways');
});

test('buildOptions never lists the same next role twice, explicit edges winning over a derived guess', () => {
  const steps = [{ to: { id: 'r2', title: 'Senior Electrician', department_id: 'd1' }, kind: 'promotion', typical_months: 12, notes: null }];
  const derived = [{ role: ROLE_SENIOR, kind: 'promotion' }];
  const options = buildOptions({ currentProfile: ROLE_JUNIOR, steps, derived });
  assert.equal(options.length, 1);
  assert.equal(options[0].source, 'explicit');
  assert.equal(options[0].typical_months, 12);
});

test('buildOptions skips a step whose target role could not be loaded', () => {
  const steps = [{ to: null, kind: 'promotion', typical_months: null, notes: null }];
  assert.deepEqual(buildOptions({ currentProfile: ROLE_JUNIOR, steps, derived: [] }), []);
});
