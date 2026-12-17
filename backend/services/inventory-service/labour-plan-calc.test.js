// Tests for the labour plan (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const { computeLabourPlan } = require('./labour-plan-calc');

const task = (overrides) => ({ id: 'T', zone: 'Picking', standardMinutes: 60, ...overrides });
const worker = (overrides) => ({ id: 'W', hoursAvailable: 8, zones: ['Picking'], ...overrides });

test('plans hours per zone from standard minutes and assigns each task to a skilled worker', () => {
  const tasks = [
    task({ id: 'T1', standardMinutes: 120 }),
    task({ id: 'T2', standardMinutes: 60 }),
    task({ id: 'T3', zone: 'Packing', standardMinutes: 90 }),
    task({ id: 'T4', zone: 'Packing', standardMinutes: 30 }),
  ];
  const workers = [
    worker({ id: 'W1', hoursAvailable: 3, zones: ['Picking'] }),
    worker({ id: 'W2', hoursAvailable: 2, zones: ['Picking', 'Packing'] }),
    worker({ id: 'W3', hoursAvailable: 1, zones: ['Packing'] }),
  ];

  const plan = computeLabourPlan(tasks, workers, {});

  assert.deepEqual(plan.zones.map((zone) => [zone.zone, zone.plannedHours, zone.assignedHours, zone.unassignedHours, zone.overCapacity]), [
    ['Packing', 2, 2, 0, false],
    ['Picking', 3, 3, 0, false],
  ]);
  assert.deepEqual(plan.unassigned, []);
  assert.deepEqual(plan.assignments.map((row) => [row.taskId, row.workerId, row.hours]).sort(), [
    ['T1', 'W1', 2],
    ['T2', 'W1', 1],
    ['T3', 'W2', 1.5],
    ['T4', 'W3', 0.5],
  ].sort());
});

test('never assigns a task to a worker without that zone skill', () => {
  const plan = computeLabourPlan(
    [task({ id: 'T1', zone: 'Packing', standardMinutes: 30 })],
    [worker({ id: 'W1', hoursAvailable: 8, zones: ['Picking'] })],
    {},
  );

  assert.deepEqual(plan.assignments, []);
  assert.deepEqual(plan.unassigned, [{ taskId: 'T1', zone: 'Packing', hours: 0.5, reason: 'no_skilled_worker' }]);
  assert.equal(plan.zones[0].overCapacity, true);
});

test('reports over-capacity when tasks do not fit the skilled workers hours', () => {
  const plan = computeLabourPlan(
    [task({ id: 'T1', standardMinutes: 240 })],
    [worker({ id: 'W1', hoursAvailable: 3 })],
    {},
  );

  assert.deepEqual(plan.assignments, []);
  assert.deepEqual(plan.unassigned, [{ taskId: 'T1', zone: 'Picking', hours: 4, reason: 'over_capacity' }]);
  assert.deepEqual(plan.zones, [
    { zone: 'Picking', plannedHours: 4, skilledCapacityHours: 3, assignedHours: 0, unassignedHours: 4, overCapacity: true },
  ]);
});

test('reports idle hours per worker as capacity left after assignment', () => {
  const plan = computeLabourPlan(
    [task({ id: 'T1', standardMinutes: 60 })],
    [worker({ id: 'W1', hoursAvailable: 3 })],
    {},
  );

  assert.deepEqual(plan.workers, [
    { id: 'W1', hoursAvailable: 3, capacityHours: 3, assignedHours: 1, idleHours: 2 },
  ]);
});

test('uses the utilisation option to cut each worker to a share of their hours', () => {
  const plan = computeLabourPlan(
    [task({ id: 'T1', standardMinutes: 90 }), task({ id: 'T2', standardMinutes: 60 })],
    [worker({ id: 'W1', hoursAvailable: 2 })],
    { utilisation: 0.5 },
  );

  assert.deepEqual(plan.assignments.map((row) => row.taskId), ['T2']);
  assert.deepEqual(plan.unassigned, [{ taskId: 'T1', zone: 'Picking', hours: 1.5, reason: 'over_capacity' }]);
  assert.equal(plan.workers[0].capacityHours, 1);
  assert.equal(plan.workers[0].idleHours, 0);
});

test('gives each task to the skilled worker with the most hours left', () => {
  const plan = computeLabourPlan(
    [task({ id: 'T1', standardMinutes: 60 }), task({ id: 'T2', standardMinutes: 60 })],
    [worker({ id: 'W1', hoursAvailable: 2 }), worker({ id: 'W2', hoursAvailable: 4 })],
    {},
  );

  assert.deepEqual(plan.assignments.map((row) => [row.taskId, row.workerId]), [
    ['T1', 'W2'],
    ['T2', 'W2'],
  ]);
});

test('reports invalid tasks and workers instead of planning them', () => {
  const plan = computeLabourPlan(
    [task({ id: 'BAD', standardMinutes: -5 }), task({ id: 'OK', standardMinutes: 30 })],
    [worker({ id: 'NAN', hoursAvailable: Number.NaN }), worker({ id: 'W1', hoursAvailable: 1 })],
    {},
  );

  assert.deepEqual(plan.unassigned, [{ taskId: 'BAD', zone: 'Picking', hours: 0, reason: 'invalid_minutes' }]);
  assert.deepEqual(plan.assignments.map((row) => row.taskId), ['OK']);
  assert.deepEqual(plan.issues, [{ kind: 'worker', id: 'NAN', reason: 'invalid_hours' }]);
  assert.deepEqual(plan.workers.map((row) => row.id), ['W1']);
});

test('accepts a task that exactly fills the remaining hours despite float rounding', () => {
  const plan = computeLabourPlan(
    [1, 2, 3].map((n) => task({ id: `T${n}`, standardMinutes: 6 })),
    [worker({ id: 'W1', hoursAvailable: 0.3 })],
    {},
  );

  assert.deepEqual(plan.unassigned, []);
  assert.equal(plan.assignments.length, 3);
  assert.equal(plan.workers[0].idleHours, 0);
});

test('rejects a single task longer than a day and a non-text zone without echoing it', () => {
  const plan = computeLabourPlan(
    [task({ id: 'LONG', standardMinutes: 24 * 60 + 1 }), task({ id: 'ODD', zone: { name: 'x' }, standardMinutes: 5 })],
    [worker({ id: 'W1', hoursAvailable: 8 })],
    {},
  );

  assert.deepEqual(plan.unassigned, [
    { taskId: 'LONG', zone: 'Picking', hours: 0, reason: 'invalid_minutes' },
    { taskId: 'ODD', zone: null, hours: 0, reason: 'missing_zone' },
  ]);
});

test('treats the number 1 and the text "1" as the same worker id', () => {
  const plan = computeLabourPlan(
    [task({ id: 'T1', standardMinutes: 30 })],
    [worker({ id: 1 }), worker({ id: '1' })],
    {},
  );

  assert.deepEqual(plan.issues, [{ kind: 'worker', id: '1', reason: 'duplicate_worker' }]);
  assert.deepEqual(plan.workers.map((row) => row.id), [1]);
});

test('returns an empty plan when there are no tasks', () => {
  assert.deepEqual(computeLabourPlan([], [worker()], {}), {
    zones: [],
    workers: [{ id: 'W', hoursAvailable: 8, capacityHours: 8, assignedHours: 0, idleHours: 8 }],
    assignments: [],
    unassigned: [],
    issues: [],
  });
});

test('rejects a utilisation outside 0 to 1, excluding 0', () => {
  assert.throws(() => computeLabourPlan([], [], { utilisation: 0 }), TypeError);
  assert.throws(() => computeLabourPlan([], [], { utilisation: 1.5 }), TypeError);
});
