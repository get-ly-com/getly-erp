// Tests for the straight-line deferred revenue calc. Run from this folder: node --test revenue-schedule-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  buildStraightLineSchedule,
  checkSchedule,
  balanceAsOf,
  ScheduleInputError
} = require('./revenue-schedule-calc');

test('splits an amount that does not divide evenly and puts the remainder cents in the last period', () => {
  // Arrange
  const input = { contractValue: 1000, startMonth: '2026-01-01', periods: 3 };

  // Act
  const schedule = buildStraightLineSchedule(input);

  // Assert
  assert.deepEqual(schedule.lines.map((l) => l.recognised), [333.33, 333.33, 333.34]);
});

test('leaves no remainder when the amount divides evenly', () => {
  // Arrange
  const input = { contractValue: 1200, startMonth: '2026-01-01', periods: 12 };

  // Act
  const schedule = buildStraightLineSchedule(input);

  // Assert
  assert.ok(schedule.lines.every((l) => l.recognised === 100));
  assert.equal(schedule.lines.at(-1).deferred, 0);
});

test('gives the whole remainder to the last period when the period count is large', () => {
  // Arrange: 1000.00 over 7 periods is 142.85 each with 5 cents left over
  const input = { contractValue: 1000, startMonth: '2026-01-01', periods: 7 };

  // Act
  const schedule = buildStraightLineSchedule(input);

  // Assert
  assert.deepEqual(schedule.lines.map((l) => l.recognised), [142.85, 142.85, 142.85, 142.85, 142.85, 142.85, 142.9]);
});

test('avoids floating point drift on decimal amounts', () => {
  // Arrange
  const input = { contractValue: 0.3, startMonth: '2026-01-01', periods: 3 };

  // Act
  const schedule = buildStraightLineSchedule(input);

  // Assert
  assert.deepEqual(schedule.lines.map((l) => l.recognised), [0.1, 0.1, 0.1]);
  assert.equal(schedule.lines.at(-1).cumulative, 0.3);
});

test('normalises the start to the first of its month and steps month by month across a year end', () => {
  // Arrange
  const input = { contractValue: 1400, startMonth: '2026-11-15', periods: 14 };

  // Act
  const schedule = buildStraightLineSchedule(input);

  // Assert
  assert.equal(schedule.lines[0].period, '2026-11-01');
  assert.equal(schedule.lines[1].period, '2026-12-01');
  assert.equal(schedule.lines[2].period, '2027-01-01');
  assert.equal(schedule.lines.at(-1).period, '2027-12-01');
});

test('numbers periods from 1 and tracks cumulative recognised and deferred on every line', () => {
  // Arrange
  const input = { contractValue: 300, startMonth: '2026-01-01', periods: 3 };

  // Act
  const schedule = buildStraightLineSchedule(input);

  // Assert
  assert.deepEqual(schedule.lines.map((l) => l.period_index), [1, 2, 3]);
  assert.deepEqual(schedule.lines.map((l) => l.cumulative), [100, 200, 300]);
  assert.deepEqual(schedule.lines.map((l) => l.deferred), [200, 100, 0]);
});

test('a freshly built schedule passes the recognised plus deferred check', () => {
  // Arrange
  const schedule = buildStraightLineSchedule({ contractValue: 1000, startMonth: '2026-01-01', periods: 3 });

  // Act
  const check = checkSchedule(schedule.lines, 1000);

  // Assert
  assert.equal(check.ok, true);
  assert.equal(check.recognised, 1000);
  assert.equal(check.deferred, 0);
});

test('the check fails when a stored line has been changed', () => {
  // Arrange
  const schedule = buildStraightLineSchedule({ contractValue: 1000, startMonth: '2026-01-01', periods: 3 });
  const tampered = schedule.lines.map((l, i) => (i === 0 ? { ...l, recognised: 400 } : l));

  // Act
  const check = checkSchedule(tampered, 1000);

  // Assert
  assert.equal(check.ok, false);
});

test('the check fails when the schedule does not end with nothing deferred', () => {
  // Arrange
  const schedule = buildStraightLineSchedule({ contractValue: 1000, startMonth: '2026-01-01', periods: 3 });
  const short = schedule.lines.slice(0, 2);

  // Act
  const check = checkSchedule(short, 1000);

  // Assert
  assert.equal(check.ok, false);
  assert.equal(check.deferred, 333.34);
});

test('reports the recognised to date and the deferred balance as at a month', () => {
  // Arrange
  const schedule = buildStraightLineSchedule({ contractValue: 1200, startMonth: '2026-01-01', periods: 12 });

  // Act
  const at = balanceAsOf(schedule.lines, 1200, '2026-03-20');

  // Assert
  assert.equal(at.recognised, 300);
  assert.equal(at.deferred, 900);
  assert.equal(at.ok, true);
});

test('nothing is recognised before the first period', () => {
  // Arrange
  const schedule = buildStraightLineSchedule({ contractValue: 1200, startMonth: '2026-06-01', periods: 12 });

  // Act
  const at = balanceAsOf(schedule.lines, 1200, '2026-05-31');

  // Assert
  assert.equal(at.recognised, 0);
  assert.equal(at.deferred, 1200);
});

test('everything is recognised after the last period', () => {
  // Arrange
  const schedule = buildStraightLineSchedule({ contractValue: 1000, startMonth: '2026-01-01', periods: 3 });

  // Act
  const at = balanceAsOf(schedule.lines, 1000, '2030-01-01');

  // Assert
  assert.equal(at.recognised, 1000);
  assert.equal(at.deferred, 0);
});

test('rejects a contract value that is zero, negative, not a number or has more than two decimals', () => {
  // Arrange
  const bad = [0, -5, 'abc', NaN, 10.001];

  // Act and assert
  for (const contractValue of bad) {
    assert.throws(
      () => buildStraightLineSchedule({ contractValue, startMonth: '2026-01-01', periods: 3 }),
      ScheduleInputError,
      `expected ${contractValue} to be rejected`
    );
  }
});

test('rejects a period count outside 1 to 600 or not a whole number', () => {
  // Arrange
  const bad = [0, 601, 2.5, '12'];

  // Act and assert
  for (const periods of bad) {
    assert.throws(
      () => buildStraightLineSchedule({ contractValue: 100, startMonth: '2026-01-01', periods }),
      ScheduleInputError,
      `expected ${periods} periods to be rejected`
    );
  }
});

test('rejects a start that is not a valid YYYY-MM-DD date', () => {
  // Act and assert
  assert.throws(
    () => buildStraightLineSchedule({ contractValue: 100, startMonth: '2026-02-30', periods: 3 }),
    ScheduleInputError
  );
  assert.throws(
    () => buildStraightLineSchedule({ contractValue: 100, startMonth: 'January 2026', periods: 3 }),
    ScheduleInputError
  );
});

test('rejects an amount too small to give every period at least one cent', () => {
  // Act and assert
  assert.throws(
    () => buildStraightLineSchedule({ contractValue: 0.02, startMonth: '2026-01-01', periods: 3 }),
    ScheduleInputError
  );
});
