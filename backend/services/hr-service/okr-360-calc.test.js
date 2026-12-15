// Tests for the OKR and 360 feedback calculations. Run from this folder: node --test okr-360-calc.test.js
const { test } = require('node:test');
const assert = require('node:assert/strict');
const {
  keyResultProgress,
  objectiveProgress,
  timeElapsed,
  okrStatus,
  assertNoCycle,
  buildTree,
  validateKeyResult,
  report360
} = require('./okr-360-calc');

const Q1 = { period_start: '2027-01-01', period_end: '2027-03-31' };
const MID_Q1 = new Date('2027-02-15T00:00:00Z');

// ---------------------------------------------------------------- key results

test('keyResultProgress measures an increasing key result from start to target', () => {
  const result = keyResultProgress({ start_value: 10, target_value: 110, current_value: 60, direction: 'up' });
  assert.equal(result.progress, 50);
  assert.equal(result.achievement, 50);
});

test('keyResultProgress measures a decreasing key result', () => {
  const result = keyResultProgress({ start_value: 20, target_value: 5, current_value: 11, direction: 'down' });
  assert.equal(result.progress, 60);
});

test('keyResultProgress caps over-achievement at 100 but keeps the raw achievement', () => {
  const up = keyResultProgress({ start_value: 0, target_value: 100, current_value: 150, direction: 'up' });
  assert.equal(up.progress, 100);
  assert.equal(up.achievement, 150);
  const down = keyResultProgress({ start_value: 20, target_value: 10, current_value: 5, direction: 'down' });
  assert.equal(down.progress, 100);
  assert.equal(down.achievement, 150);
});

test('keyResultProgress floors going the wrong way at 0', () => {
  assert.equal(keyResultProgress({ start_value: 10, target_value: 20, current_value: 5, direction: 'up' }).progress, 0);
  assert.equal(keyResultProgress({ start_value: 10, target_value: 5, current_value: 12, direction: 'down' }).progress, 0);
});

test('keyResultProgress treats target equal to start as met or not met', () => {
  assert.equal(keyResultProgress({ start_value: 5, target_value: 5, current_value: 5, direction: 'up' }).progress, 100);
  assert.equal(keyResultProgress({ start_value: 5, target_value: 5, current_value: 4, direction: 'up' }).progress, 0);
  assert.equal(keyResultProgress({ start_value: 0, target_value: 0, current_value: 0, direction: 'down' }).progress, 100);
  assert.equal(keyResultProgress({ start_value: 0, target_value: 0, current_value: 2, direction: 'down' }).progress, 0);
});

test('keyResultProgress uses start as current when no check-in yet', () => {
  assert.equal(keyResultProgress({ start_value: 3, target_value: 13, direction: 'up' }).progress, 0);
});

test('validateKeyResult rejects a target that goes against the direction', () => {
  assert.throws(() => validateKeyResult({ title: 'Cut churn', start_value: 5, target_value: 10, direction: 'down' }), /target/i);
  assert.throws(() => validateKeyResult({ title: 'Grow', start_value: 10, target_value: 5, direction: 'up' }), /target/i);
  assert.throws(() => validateKeyResult({ title: '', start_value: 0, target_value: 1 }), /title/i);
  assert.throws(() => validateKeyResult({ title: 'X', start_value: 'abc', target_value: 1 }), /start/i);
  assert.throws(() => validateKeyResult({ title: 'X', start_value: 0, target_value: 1, weight: 0 }), /weight/i);
  assert.throws(() => validateKeyResult({ title: 'X', start_value: 0, target_value: 1, confidence: 11 }), /confidence/i);
});

test('validateKeyResult returns clean values with defaults', () => {
  const kr = validateKeyResult({ title: '  Win deals ', start_value: '0', target_value: '12', unit: 'deals' });
  assert.deepEqual(kr, {
    title: 'Win deals', unit: 'deals', direction: 'up', start_value: 0, target_value: 12,
    current_value: 0, weight: 1, confidence: null
  });
});

// ---------------------------------------------------------------- objectives

test('objectiveProgress is the weighted mean of its key results, over-achievement capped', () => {
  const krs = [
    { start_value: 0, target_value: 100, current_value: 200, direction: 'up', weight: 1 },
    { start_value: 0, target_value: 10, current_value: 0, direction: 'up', weight: 3 }
  ];
  assert.equal(objectiveProgress(krs), 25);
});

test('objectiveProgress is null for an objective with no key results', () => {
  assert.equal(objectiveProgress([]), null);
  assert.equal(objectiveProgress(undefined), null);
});

// ---------------------------------------------------------------- status

test('timeElapsed is a 0-100 share of the period', () => {
  assert.equal(timeElapsed(Q1, new Date('2026-12-01T00:00:00Z')), 0);
  assert.equal(timeElapsed(Q1, new Date('2027-06-01T00:00:00Z')), 100);
  const mid = timeElapsed(Q1, MID_Q1);
  assert.ok(mid > 45 && mid < 55, `expected about half, got ${mid}`);
});

test('okrStatus compares progress with time elapsed', () => {
  assert.equal(okrStatus({ progress: 50, ...Q1 }, MID_Q1), 'on_track');
  assert.equal(okrStatus({ progress: 30, ...Q1 }, MID_Q1), 'at_risk');
  assert.equal(okrStatus({ progress: 5, ...Q1 }, MID_Q1), 'off_track');
  assert.equal(okrStatus({ progress: 100, ...Q1 }, MID_Q1), 'done');
});

test('okrStatus is not_started with no key results and low confidence lowers the status', () => {
  assert.equal(okrStatus({ progress: null, ...Q1 }, MID_Q1), 'not_started');
  assert.equal(okrStatus({ progress: 60, confidence: 2, ...Q1 }, MID_Q1), 'at_risk');
  assert.equal(okrStatus({ progress: 60, confidence: 8, ...Q1 }, MID_Q1), 'on_track');
});

test('okrStatus before the period starts is on track', () => {
  assert.equal(okrStatus({ progress: 0, ...Q1 }, new Date('2026-12-01T00:00:00Z')), 'on_track');
});

// ---------------------------------------------------------------- alignment tree

const A = '00000000-0000-4000-8000-00000000000a';
const B = '00000000-0000-4000-8000-00000000000b';
const C = '00000000-0000-4000-8000-00000000000c';
const D = '00000000-0000-4000-8000-00000000000d';

test('assertNoCycle allows a valid parent and rejects loops', () => {
  const objectives = [{ id: A, parent_id: null }, { id: B, parent_id: A }, { id: C, parent_id: B }];
  assert.doesNotThrow(() => assertNoCycle(objectives, D, C));
  assert.doesNotThrow(() => assertNoCycle(objectives, C, A));
  assert.throws(() => assertNoCycle(objectives, A, C), /loop/i);
  assert.throws(() => assertNoCycle(objectives, A, A), /own parent/i);
  assert.doesNotThrow(() => assertNoCycle(objectives, A, null));
});

test('buildTree rejects stored data that already contains a loop', () => {
  const objectives = [{ id: A, parent_id: B, ...Q1 }, { id: B, parent_id: A, ...Q1 }];
  assert.throws(() => buildTree(objectives, [], MID_Q1), /loop/i);
});

test('buildTree rolls progress up the alignment tree', () => {
  const objectives = [
    { id: A, parent_id: null, title: 'Company', ...Q1 },
    { id: B, parent_id: A, title: 'Sales team', ...Q1 },
    { id: C, parent_id: A, title: 'Empty team', ...Q1 },
    { id: D, parent_id: B, title: 'Rep', ...Q1 }
  ];
  const keyResults = [
    { objective_id: A, start_value: 0, target_value: 100, current_value: 40, direction: 'up' },
    { objective_id: B, start_value: 0, target_value: 10, current_value: 10, direction: 'up' },
    { objective_id: D, start_value: 0, target_value: 10, current_value: 0, direction: 'up' }
  ];
  const { roots, count } = buildTree(objectives, keyResults, MID_Q1);
  assert.equal(count, 4);
  assert.equal(roots.length, 1);
  const company = roots[0];
  const sales = company.children.find((node) => node.id === B);
  const empty = company.children.find((node) => node.id === C);
  const rep = sales.children[0];
  assert.equal(rep.rolled_progress, 0);
  assert.equal(sales.progress, 100);
  assert.equal(sales.rolled_progress, 50);
  assert.equal(empty.progress, null);
  assert.equal(empty.rolled_progress, null);
  assert.equal(empty.status, 'not_started');
  // Own 40 and child 50; the empty child is skipped
  assert.equal(company.rolled_progress, 45);
  assert.equal(company.key_results[0].progress, 40);
});

test('buildTree treats a parent outside the list as a root', () => {
  const { roots } = buildTree([{ id: B, parent_id: A, ...Q1 }], [], MID_Q1);
  assert.equal(roots.length, 1);
  assert.equal(roots[0].id, B);
});

// ---------------------------------------------------------------- 360 report

const results = (overrides = {}) => ({
  round_id: A,
  anonymous_min: 3,
  groups: [
    { bucket: 'self', answers: 1 },
    { bucket: 'manager', answers: 1 },
    { bucket: 'peer', answers: 3 },
    { bucket: 'report', answers: 2 }
  ],
  questions: [
    {
      id: 'q1', kind: 'rating', text: 'Communicates clearly',
      by_group: [
        { bucket: 'self', average: 5, count: 1 },
        { bucket: 'manager', average: 3, count: 1 },
        { bucket: 'peer', average: 4, count: 3 },
        { bucket: 'report', average: 1, count: 2 }
      ],
      comments: [{ bucket: 'peer', text: 'Clear' }, { bucket: 'report', text: 'Leaky' }]
    },
    {
      id: 'q2', kind: 'rating', text: 'Keeps people informed',
      by_group: [
        { bucket: 'self', average: 4, count: 1 },
        { bucket: 'manager', average: 2, count: 1 },
        { bucket: 'peer', average: 3, count: 3 }
      ],
      comments: []
    },
    { id: 'q3', kind: 'text', text: 'Keep doing?', by_group: [], comments: [{ bucket: 'self', text: 'Mine' }] }
  ],
  ...overrides
});

test('report360 hides peer and report groups under 3 answers and keeps self and manager', () => {
  const report = report360(results(), { q1: 'Communication', q2: 'Communication' });
  const comm = report.competencies.find((item) => item.competency === 'Communication');
  const buckets = comm.by_group.map((group) => group.bucket);
  assert.deepEqual(buckets, ['self', 'manager', 'peer']);
  assert.equal(report.hidden_groups.includes('report'), true);
  // The hidden group's comment does not come through
  const q1 = report.questions.find((item) => item.id === 'q1');
  assert.deepEqual(q1.comments.map((c) => c.text), ['Clear']);
});

test('report360 never lowers the threshold below 3 even when the round says 2', () => {
  const report = report360(results({ anonymous_min: 2 }), {});
  assert.equal(report.min_group, 3);
  assert.equal(report.hidden_groups.includes('report'), true);
});

test('report360 aggregates per competency and gives the self vs others gap', () => {
  const report = report360(results(), { q1: 'Communication', q2: 'Communication' });
  const comm = report.competencies.find((item) => item.competency === 'Communication');
  const self = comm.by_group.find((group) => group.bucket === 'self');
  const peer = comm.by_group.find((group) => group.bucket === 'peer');
  assert.equal(self.average, 4.5);
  assert.equal(peer.average, 3.5);
  // Others = manager (3, 2) + peer (4 x3, 3 x3) = (3 + 2 + 12 + 9) / 8 = 3.25
  assert.equal(comm.others_average, 3.25);
  assert.equal(comm.gap, 1.25);
  assert.equal(report.overall.self, 4.5);
  assert.equal(report.overall.others, 3.25);
  assert.equal(report.overall.gap, 1.25);
});

test('report360 puts questions without a competency under General and skips text questions', () => {
  const report = report360(results(), { q1: 'Communication' });
  const names = report.competencies.map((item) => item.competency);
  assert.deepEqual(names, ['Communication', 'General']);
});

test('report360 with no responses returns empty scores and no gap', () => {
  const report = report360(results({ groups: [], questions: results().questions.map((q) => ({ ...q, by_group: [], comments: [] })) }), {});
  assert.equal(report.responses, 0);
  assert.equal(report.overall.self, null);
  assert.equal(report.overall.others, null);
  assert.equal(report.overall.gap, null);
  for (const item of report.competencies) {
    assert.deepEqual(item.by_group, []);
    assert.equal(item.gap, null);
  }
});

test('report360 has no gap when there is no self review', () => {
  const base = results();
  const report = report360({
    ...base,
    groups: base.groups.filter((group) => group.bucket !== 'self'),
    questions: base.questions.map((q) => ({ ...q, by_group: q.by_group.filter((g) => g.bucket !== 'self') }))
  }, {});
  assert.equal(report.overall.self, null);
  assert.equal(report.overall.gap, null);
  assert.ok(report.overall.others > 0);
});

test('validateObjective needs a team for team level, a person for person level and a valid period', () => {
  const { validateObjective } = require('./okr-360-calc');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  const base = { title: 'Grow', period_start: '2027-01-01', period_end: '2027-03-31' };
  assert.equal(validateObjective(base, UUID).level, 'company');
  assert.throws(() => validateObjective({ ...base, level: 'team' }, UUID), /team/i);
  assert.throws(() => validateObjective({ ...base, level: 'person' }, UUID), /person/i);
  assert.throws(() => validateObjective({ ...base, period_end: '2026-12-01' }, UUID), /end/i);
  assert.throws(() => validateObjective({ ...base, parent_id: 'nope' }, UUID), /parent/i);
  assert.equal(validateObjective({ ...base, level: 'team', department_id: A }, UUID).department_id, A);
});
