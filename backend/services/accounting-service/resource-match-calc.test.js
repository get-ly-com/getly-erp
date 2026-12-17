// Tests for resource-match-calc.js (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./resource-match-calc');

// ---------------------------------------------------------------- skillMatch

test('a task with no skill requirements is a full match for anyone', () => {
  const result = calc.skillMatch([], new Map());
  assert.equal(result.score_pct, 100);
  assert.equal(result.meets_all, true);
  assert.deepEqual(result.gaps, []);
});

test('scores partial skill match and lists the gap, biggest gap first', () => {
  const requirements = [
    { competency_id: 'sql', min_level: 4, competency_name: 'SQL' },
    { competency_id: 'js', min_level: 3, competency_name: 'JavaScript' }
  ];
  const levels = new Map([['sql', 2], ['js', 3]]);
  const result = calc.skillMatch(requirements, levels);
  // held = min(2,4) + min(3,3) = 2 + 3 = 5; required = 4 + 3 = 7 -> 71.4%
  assert.equal(result.score_pct, 71.4);
  assert.equal(result.meets_all, false);
  assert.equal(result.gaps.length, 1);
  assert.equal(result.gaps[0].competency_id, 'sql');
  assert.equal(result.gaps[0].gap, 2);
});

test('an unassessed competency counts as level 0', () => {
  const result = calc.skillMatch([{ competency_id: 'sql', min_level: 3 }], new Map());
  assert.equal(result.score_pct, 0);
  assert.equal(result.meets_all, false);
  assert.equal(result.gaps[0].person_level, 0);
});

test('exceeding a required level still caps the held points at the requirement', () => {
  const result = calc.skillMatch([{ competency_id: 'sql', min_level: 2 }], new Map([['sql', 5]]));
  assert.equal(result.score_pct, 100);
  assert.equal(result.meets_all, true);
});

// ---------------------------------------------------------------- workloadByPerson

test('splits a shared task evenly across its assignees', () => {
  const workload = calc.workloadByPerson([
    { id: 't1', assignees: ['a', 'b'], estimated_hours: 20 },
    { id: 't2', assignees: ['a'], estimated_hours: 10 }
  ]);
  assert.equal(workload.get('a').open_hours, 20); // 10 (half of t1) + 10 (all of t2)
  assert.equal(workload.get('a').open_tasks, 2);
  assert.equal(workload.get('b').open_hours, 10);
  assert.equal(workload.get('b').open_tasks, 1);
});

test('ignores a task with no assignees and treats a missing estimate as zero hours', () => {
  const workload = calc.workloadByPerson([
    { id: 't1', assignees: [], estimated_hours: 50 },
    { id: 't2', assignees: ['a'], estimated_hours: null }
  ]);
  assert.equal(workload.size, 1);
  assert.equal(workload.get('a').open_hours, 0);
});

// ---------------------------------------------------------------- utilizationOf

test('classifies utilization as idle, under, balanced or over', () => {
  assert.equal(calc.utilizationOf(0, 40).status, calc.STATUS_IDLE);
  assert.equal(calc.utilizationOf(10, 40).status, calc.STATUS_UNDER); // 25%
  assert.equal(calc.utilizationOf(30, 40).status, calc.STATUS_BALANCED); // 75%
  assert.equal(calc.utilizationOf(50, 40).status, calc.STATUS_OVER); // 125%
});

test('weekly capacity is validated to a sane range', () => {
  assert.equal(calc.validateWeeklyCapacity(undefined), calc.DEFAULT_WEEKLY_CAPACITY_HOURS);
  assert.throws(() => calc.validateWeeklyCapacity(0), { status: 400 });
  assert.throws(() => calc.validateWeeklyCapacity(200), { status: 400 });
});

// ---------------------------------------------------------------- rankCandidates

test('ranks candidates by skill match first, then by who is freer', () => {
  const requirements = [{ competency_id: 'sql', min_level: 3, competency_name: 'SQL' }];
  const people = [
    { user_id: 'busy-expert', employee_id: 'e1', name: 'Busy Expert', job_title: 'DBA' },
    { user_id: 'free-novice', employee_id: 'e2', name: 'Free Novice', job_title: 'Analyst' },
    { user_id: 'free-expert', employee_id: 'e3', name: 'Free Expert', job_title: 'DBA' }
  ];
  const levelsByEmployee = new Map([
    ['e1', new Map([['sql', 5]])],
    ['e2', new Map([['sql', 1]])],
    ['e3', new Map([['sql', 5]])]
  ]);
  const workload = new Map([
    ['busy-expert', { open_hours: 60, open_tasks: 3 }], // 150% of 40h -> over-allocated
    ['free-expert', { open_hours: 4, open_tasks: 1 }]
  ]);
  const ranked = calc.rankCandidates({ requirements, people, levelsByEmployee, workload, weeklyCapacityHours: 40 });
  assert.equal(ranked[0].user_id, 'free-expert');
  assert.equal(ranked[0].meets_all_requirements, true);
  assert.equal(ranked[0].rank, 1);
  assert.ok(ranked[0].score > ranked[1].score);
  // The novice never outranks either expert despite being completely free
  const novice = ranked.find((row) => row.user_id === 'free-novice');
  assert.equal(novice.meets_all_requirements, false);
  assert.ok(novice.rank > ranked.find((row) => row.user_id === 'free-expert').rank);
});

test('limit caps the number of ranked candidates returned', () => {
  const people = Array.from({ length: 5 }, (_, i) => ({ user_id: `u${i}`, employee_id: `e${i}`, name: `Person ${i}` }));
  const ranked = calc.rankCandidates({ requirements: [], people, levelsByEmployee: new Map(), workload: new Map(), limit: 2 });
  assert.equal(ranked.length, 2);
});

// ---------------------------------------------------------------- portfolioReport

test('builds a portfolio report sorted from most to least over-allocated', () => {
  const people = [
    { user_id: 'a', name: 'Alice' },
    { user_id: 'b', name: 'Bob' },
    { user_id: 'c', name: 'Cara' }
  ];
  const openTasks = [
    { id: 't1', assignees: ['a'], estimated_hours: 60 }, // 150%
    { id: 't2', assignees: ['b'], estimated_hours: 10 } // 25%
    // c has nothing open at all -> idle
  ];
  const report = calc.portfolioReport({ people, openTasks, weeklyCapacityHours: 40 });
  assert.equal(report.rows[0].user_id, 'a');
  assert.equal(report.rows[0].status, calc.STATUS_OVER);
  assert.equal(report.counts[calc.STATUS_OVER], 1);
  assert.equal(report.counts[calc.STATUS_UNDER], 1);
  assert.equal(report.counts[calc.STATUS_IDLE], 1);
  assert.equal(report.over_allocated.length, 1);
  assert.ok(report.under_utilized.some((row) => row.user_id === 'b'));
  assert.ok(report.under_utilized.some((row) => row.user_id === 'c'));
  // average utilization only counts people who actually have open hours (a and b), not idle c
  assert.equal(report.average_utilization_pct, 87.5);
});
