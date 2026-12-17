// Tests for project scheduling maths: critical path, calendar, PERT, baseline variance and resource levelling.
// Pure functions, no database. Run: node --test cpm-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  computeCpm,
  makeCalendar,
  addDates,
  normalCdf,
  computePert,
  computeVariance,
  levelResources,
} = require('./cpm-calc');

const byId = (result) => Object.fromEntries(result.tasks.map((t) => [t.id, t]));

test('single task: starts at 0, finishes at its duration, and is critical', () => {
  const result = computeCpm([{ id: 'A', duration: 5 }], []);
  const a = byId(result).A;
  assert.equal(result.projectDuration, 5);
  assert.deepEqual([a.es, a.ef, a.ls, a.lf], [0, 5, 0, 5]);
  assert.equal(a.totalFloat, 0);
  assert.equal(a.freeFloat, 0);
  assert.equal(a.critical, true);
  assert.deepEqual(result.criticalPaths, [['A']]);
});

test('classic network: forward and backward pass, total and free float', () => {
  // A(3) -> B(4) -> D(2); A -> C(2) -> D
  const result = computeCpm(
    [{ id: 'A', duration: 3 }, { id: 'B', duration: 4 }, { id: 'C', duration: 2 }, { id: 'D', duration: 2 }],
    [{ from: 'A', to: 'B' }, { from: 'A', to: 'C' }, { from: 'B', to: 'D' }, { from: 'C', to: 'D' }],
  );
  const t = byId(result);
  assert.equal(result.projectDuration, 9);
  assert.deepEqual([t.C.es, t.C.ef, t.C.ls, t.C.lf], [3, 5, 5, 7]);
  assert.equal(t.C.totalFloat, 2);
  assert.equal(t.C.freeFloat, 2);
  assert.equal(t.C.critical, false);
  assert.deepEqual(result.criticalPaths, [['A', 'B', 'D']]);
});

test('free float differs from total float when float is shared along a chain', () => {
  // A(10) critical; B(2) -> C(2) parallel to A, both end at project end
  const result = computeCpm(
    [{ id: 'A', duration: 10 }, { id: 'B', duration: 2 }, { id: 'C', duration: 2 }],
    [{ from: 'B', to: 'C' }],
  );
  const t = byId(result);
  assert.equal(t.B.totalFloat, 6);
  assert.equal(t.B.freeFloat, 0);
  assert.equal(t.C.totalFloat, 6);
  assert.equal(t.C.freeFloat, 6);
});

test('parallel paths of equal length give two critical paths', () => {
  const result = computeCpm(
    [{ id: 'S', duration: 1 }, { id: 'X', duration: 3 }, { id: 'Y', duration: 3 }, { id: 'E', duration: 1 }],
    [{ from: 'S', to: 'X' }, { from: 'S', to: 'Y' }, { from: 'X', to: 'E' }, { from: 'Y', to: 'E' }],
  );
  assert.equal(result.projectDuration, 5);
  assert.deepEqual(result.criticalPaths, [['S', 'X', 'E'], ['S', 'Y', 'E']]);
  assert.ok(result.tasks.every((task) => task.critical));
});

test('a dependency cycle is rejected and names the tasks in it', () => {
  assert.throws(
    () => computeCpm(
      [{ id: 'A', duration: 1 }, { id: 'B', duration: 1 }, { id: 'C', duration: 1 }, { id: 'D', duration: 1 }],
      [{ from: 'D', to: 'A' }, { from: 'A', to: 'B' }, { from: 'B', to: 'C' }, { from: 'C', to: 'A' }],
    ),
    (error) => error.code === 'CYCLE' && ['A', 'B', 'C'].every((id) => error.cycle.includes(id)) && !error.cycle.includes('D'),
  );
});

test('bad input is rejected: unknown task, duplicate id, negative duration, bad link type, self link', () => {
  const isInvalid = (error) => error.code === 'INVALID';
  assert.throws(() => computeCpm([{ id: 'A', duration: 1 }], [{ from: 'A', to: 'Z' }]), isInvalid);
  assert.throws(() => computeCpm([{ id: 'A', duration: 1 }, { id: 'A', duration: 2 }], []), isInvalid);
  assert.throws(() => computeCpm([{ id: 'A', duration: -1 }], []), isInvalid);
  assert.throws(() => computeCpm([{ id: 'A', duration: 1 }, { id: 'B', duration: 1 }], [{ from: 'A', to: 'B', type: 'XX' }]), isInvalid);
  assert.throws(() => computeCpm([{ id: 'A', duration: 1 }], [{ from: 'A', to: 'A' }]), isInvalid);
  assert.throws(() => computeCpm([], []), isInvalid);
});

test('FS with negative lag (lead) overlaps tasks', () => {
  const result = computeCpm(
    [{ id: 'A', duration: 5 }, { id: 'B', duration: 3 }],
    [{ from: 'A', to: 'B', type: 'FS', lag: -2 }],
  );
  const t = byId(result);
  assert.equal(t.B.es, 3);
  assert.equal(result.projectDuration, 6);
  assert.ok(t.A.critical && t.B.critical);
});

test('negative lag never pulls a task before the project start', () => {
  const result = computeCpm(
    [{ id: 'A', duration: 2 }, { id: 'B', duration: 3 }],
    [{ from: 'A', to: 'B', type: 'FS', lag: -5 }],
  );
  assert.equal(byId(result).B.es, 0);
  assert.equal(result.projectDuration, 3);
});

test('SS link with lag', () => {
  const result = computeCpm(
    [{ id: 'A', duration: 10 }, { id: 'B', duration: 4 }],
    [{ from: 'A', to: 'B', type: 'SS', lag: 2 }],
  );
  const t = byId(result);
  assert.deepEqual([t.B.es, t.B.ef], [2, 6]);
  assert.equal(result.projectDuration, 10);
  assert.equal(t.B.totalFloat, 4);
  assert.equal(t.B.freeFloat, 4);
  assert.equal(t.A.critical, true);
});

test('FF link: successor cannot finish before predecessor finish plus lag', () => {
  const result = computeCpm(
    [{ id: 'A', duration: 6 }, { id: 'B', duration: 2 }],
    [{ from: 'A', to: 'B', type: 'FF', lag: 1 }],
  );
  const t = byId(result);
  assert.deepEqual([t.B.es, t.B.ef], [5, 7]);
  assert.equal(result.projectDuration, 7);
  assert.ok(t.A.critical && t.B.critical);
  assert.deepEqual(result.criticalPaths, [['A', 'B']]);
});

test('SF link: successor finishes no earlier than predecessor start plus lag', () => {
  const result = computeCpm(
    [{ id: 'A', duration: 3 }, { id: 'B', duration: 2 }, { id: 'P', duration: 4 }],
    [{ from: 'P', to: 'A' }, { from: 'A', to: 'B', type: 'SF', lag: 1 }],
  );
  const t = byId(result);
  // A starts at 4, B must finish at >= 5, so B starts at 3
  assert.equal(t.A.es, 4);
  assert.deepEqual([t.B.es, t.B.ef], [3, 5]);
  assert.equal(result.projectDuration, 7);
  assert.equal(t.B.totalFloat, 2);
});

test('zero-duration milestones sit on the path with no float of their own', () => {
  const result = computeCpm(
    [{ id: 'A', duration: 4 }, { id: 'M', duration: 0 }, { id: 'B', duration: 3 }],
    [{ from: 'A', to: 'M' }, { from: 'M', to: 'B' }],
  );
  const t = byId(result);
  assert.deepEqual([t.M.es, t.M.ef], [4, 4]);
  assert.equal(t.M.milestone, true);
  assert.equal(t.M.critical, true);
  assert.deepEqual(result.criticalPaths, [['A', 'M', 'B']]);
});

test('calendar skips weekends: Friday + 1 working day is Monday', () => {
  const cal = makeCalendar({ startDate: '2026-12-11' }); // Friday
  assert.equal(cal.dateAt(0), '2026-12-11');
  assert.equal(cal.dateAt(1), '2026-12-14');
  assert.equal(cal.dateAt(5), '2026-12-18');
});

test('calendar rolls a weekend start forward and skips holidays', () => {
  const cal = makeCalendar({ startDate: '2026-12-19', holidays: ['2026-12-21', '2026-12-25'] }); // Saturday
  assert.equal(cal.dateAt(0), '2026-12-22');
  assert.equal(cal.dateAt(3), '2026-12-28');
  assert.equal(cal.workdaysBetween('2026-12-22', '2026-12-28'), 3);
  assert.equal(cal.workdaysBetween('2026-12-28', '2026-12-22'), -3);
  assert.equal(cal.workdaysThrough('2026-12-28'), 4);
});

test('calendar accepts other weekend days (Friday-Saturday)', () => {
  const cal = makeCalendar({ startDate: '2026-12-17', weekendDays: [5, 6] }); // Thursday
  assert.equal(cal.dateAt(1), '2026-12-20');
});

test('calendar rejects bad dates', () => {
  assert.throws(() => makeCalendar({ startDate: '2026-13-01' }), (e) => e.code === 'INVALID');
  assert.throws(() => makeCalendar({ startDate: '2026-12-01', holidays: ['nope'] }), (e) => e.code === 'INVALID');
  assert.throws(() => makeCalendar({ startDate: '2026-12-01', weekendDays: [0, 1, 2, 3, 4, 5, 6] }), (e) => e.code === 'INVALID');
});

test('addDates gives start and finish dates; finish is the last working day used', () => {
  const result = computeCpm([{ id: 'A', duration: 3 }, { id: 'M', duration: 0 }], [{ from: 'A', to: 'M' }]);
  const dated = addDates(result, makeCalendar({ startDate: '2026-12-17' })); // Thursday
  const t = byId(dated);
  assert.equal(t.A.start_date, '2026-12-17');
  assert.equal(t.A.finish_date, '2026-12-21');
  assert.equal(t.M.start_date, '2026-12-22');
  assert.equal(t.M.finish_date, '2026-12-22');
  assert.equal(dated.finish_date, '2026-12-21');
});

test('normal CDF matches known values', () => {
  assert.ok(Math.abs(normalCdf(0) - 0.5) < 1e-7);
  assert.ok(Math.abs(normalCdf(1.96) - 0.975) < 1e-4);
  assert.ok(Math.abs(normalCdf(-1) - 0.158655) < 1e-4);
  assert.ok(normalCdf(10) > 0.999999);
});

test('PERT: expected duration, std dev along the critical path, probability of target', () => {
  const pert = computePert(
    [
      { id: 'A', optimistic: 2, mostLikely: 4, pessimistic: 6 },
      { id: 'B', optimistic: 3, mostLikely: 5, pessimistic: 13 },
      { id: 'C', optimistic: 1, mostLikely: 2, pessimistic: 3 },
    ],
    [{ from: 'A', to: 'B' }, { from: 'A', to: 'C' }],
    { targetDuration: 10 },
  );
  // A te=4 sd=2/3, B te=6 sd=10/6
  assert.ok(Math.abs(pert.expectedDuration - 10) < 1e-9);
  assert.deepEqual(pert.criticalPath, ['A', 'B']);
  const variance = (4 / 9) + (100 / 36);
  assert.ok(Math.abs(pert.stdDev - Math.sqrt(variance)) < 1e-6);
  assert.ok(Math.abs(pert.probability - 0.5) < 1e-6);
});

test('PERT with o=m=p has zero spread and a certain or impossible target', () => {
  const tasks = [{ id: 'A', optimistic: 5, mostLikely: 5, pessimistic: 5 }];
  const onTime = computePert(tasks, [], { targetDuration: 5 });
  assert.equal(onTime.expectedDuration, 5);
  assert.equal(onTime.stdDev, 0);
  assert.equal(onTime.probability, 1);
  assert.equal(computePert(tasks, [], { targetDuration: 4 }).probability, 0);
});

test('PERT rejects estimates out of order', () => {
  assert.throws(
    () => computePert([{ id: 'A', optimistic: 5, mostLikely: 3, pessimistic: 8 }], []),
    (e) => e.code === 'INVALID',
  );
});

test('variance reports start and finish slip per task against the baseline', () => {
  const cal = makeCalendar({ startDate: '2026-12-14' });
  const report = computeVariance(
    {
      finish_date: '2026-12-18',
      tasks: [
        { task_id: 'A', start_date: '2026-12-14', finish_date: '2026-12-16' },
        { task_id: 'B', start_date: '2026-12-17', finish_date: '2026-12-18' },
        { task_id: 'GONE', start_date: '2026-12-14', finish_date: '2026-12-14' },
      ],
    },
    {
      finish_date: '2026-12-22',
      tasks: [
        { id: 'A', start_date: '2026-12-14', finish_date: '2026-12-16' },
        { id: 'B', start_date: '2026-12-21', finish_date: '2026-12-22' },
        { id: 'NEW', start_date: '2026-12-14', finish_date: '2026-12-15' },
      ],
    },
    cal,
  );
  const rows = Object.fromEntries(report.tasks.map((r) => [r.task_id, r]));
  assert.equal(rows.A.finish_slip_days, 0);
  assert.equal(rows.B.start_slip_days, 4);
  assert.equal(rows.B.start_slip_working_days, 2);
  assert.equal(rows.B.finish_slip_working_days, 2);
  assert.equal(rows.B.status, 'late');
  assert.equal(rows.GONE.status, 'removed');
  assert.equal(rows.NEW.status, 'added');
  assert.equal(report.project_finish_slip_working_days, 2);
  assert.equal(report.late_tasks, 1);
});

test('levelling delays a non-critical task within its float first', () => {
  // A(4) -> C(2) is critical, B(2) has float 4, A and B both need the crane (capacity 1)
  const result = levelResources(
    [
      { id: 'A', duration: 4, resource: 'crane', units: 1 },
      { id: 'B', duration: 2, resource: 'crane', units: 1 },
      { id: 'C', duration: 2 },
    ],
    [{ from: 'A', to: 'C' }],
    { crane: 1 },
  );
  const t = Object.fromEntries(result.tasks.map((x) => [x.id, x]));
  assert.equal(t.A.leveled_es, 0);
  assert.equal(t.B.leveled_es, 4);
  assert.equal(t.B.delay, 4);
  assert.equal(result.projectDuration, 6);
  assert.equal(result.leveledDuration, 6);
  assert.equal(result.projectDelay, 0);
  assert.equal(result.overallocatedBefore.length > 0, true);
  assert.deepEqual(result.overallocatedAfter, []);
  assert.equal(t.B.within_float, true);
});

test('levelling goes beyond float when it must and reports the project delay', () => {
  const result = levelResources(
    [
      { id: 'A', duration: 3, resource: 'crew', units: 2 },
      { id: 'B', duration: 3, resource: 'crew', units: 2 },
    ],
    [],
    { crew: 3 },
  );
  const t = Object.fromEntries(result.tasks.map((x) => [x.id, x]));
  assert.equal(result.projectDuration, 3);
  assert.equal(result.leveledDuration, 6);
  assert.equal(result.projectDelay, 3);
  assert.equal(t.B.leveled_es, 3);
  assert.equal(t.B.within_float, false);
});

test('levelling keeps successor links after delaying a task', () => {
  const result = levelResources(
    [
      { id: 'A', duration: 2, resource: 'r', units: 1 },
      { id: 'B', duration: 2, resource: 'r', units: 1 },
      { id: 'C', duration: 1 },
    ],
    [{ from: 'B', to: 'C' }],
    { r: 1 },
  );
  const t = Object.fromEntries(result.tasks.map((x) => [x.id, x]));
  assert.ok(t.C.leveled_es >= t.B.leveled_ef);
});

test('levelling flags a task whose demand exceeds capacity on its own', () => {
  const result = levelResources([{ id: 'A', duration: 1, resource: 'r', units: 5 }], [], { r: 2 });
  assert.deepEqual(result.cannotFit, ['A']);
});
