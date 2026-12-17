// AAA-style tests for diversity-calc.js, with emphasis on the small-group suppression rule:
// hide any group under MIN_GROUP_SIZE, and when exactly one group is hidden, hide the next-smallest
// shown group too (same rule as pay-equity-calc.js, migration 6290).
const test = require('node:test');
const assert = require('node:assert/strict');
const calc = require('./diversity-calc');

const applicant = (stage, gender) => ({ applicant_id: `a-${Math.random()}`, stage, gender });

test('throws when the dimension is not one of the known ones', () => {
  // Arrange
  const rows = [applicant('applied', 'woman')];

  // Act & Assert
  assert.throws(() => calc.buildReport(rows, 'eye_color'), /Pick a dimension/);
});

test('groups with fewer than MIN_GROUP_SIZE people are hidden', () => {
  // Arrange: 6 women, 20 non_binary (both enough to show), 3 men (too few)
  const rows = [
    ...Array.from({ length: 6 }, () => applicant('applied', 'woman')),
    ...Array.from({ length: 20 }, () => applicant('applied', 'non_binary')),
    ...Array.from({ length: 3 }, () => applicant('applied', 'man'))
  ];

  // Act
  const report = calc.buildReport(rows, 'gender');

  // Assert
  const nonBinary = report.groups.find((g) => g.group === 'non_binary');
  const man = report.groups.find((g) => g.group === 'man');
  assert.equal(nonBinary.visible, true);
  assert.equal(nonBinary.applied, 20);
  assert.equal(man.visible, false);
  assert.equal(man.applied, undefined);
  // Exactly one group (man) started under the minimum, so the next-smallest shown group (woman, 6)
  // is hidden too -- see the dedicated cascade test below for that rule in isolation.
  assert.equal(report.hidden_groups, 2);
});

test('hides the next-smallest shown group when exactly one group would otherwise be hidden', () => {
  // Arrange: man (3, too few, hidden outright), woman (6, would be shown), non_binary (20, clearly shown).
  // Only one group (man) is below MIN_GROUP_SIZE, so the next-smallest VISIBLE group (woman, 6) must
  // also be hidden -- otherwise woman's count could be worked out from the total minus non_binary.
  const rows = [
    ...Array.from({ length: 3 }, () => applicant('applied', 'man')),
    ...Array.from({ length: 6 }, () => applicant('applied', 'woman')),
    ...Array.from({ length: 20 }, () => applicant('applied', 'non_binary'))
  ];

  // Act
  const report = calc.buildReport(rows, 'gender');

  // Assert
  const man = report.groups.find((g) => g.group === 'man');
  const woman = report.groups.find((g) => g.group === 'woman');
  const nonBinary = report.groups.find((g) => g.group === 'non_binary');
  assert.equal(man.visible, false);
  assert.equal(woman.visible, false, 'the next-smallest shown group must be hidden too');
  assert.equal(nonBinary.visible, true);
  assert.equal(report.hidden_groups, 2);
});

test('does not hide a second group when two or more are already below the minimum', () => {
  // Arrange: two small groups (man: 2, non_binary: 3) and one large group (woman: 20).
  // Two groups are already hidden, so the rule does not apply a third time.
  const rows = [
    ...Array.from({ length: 2 }, () => applicant('applied', 'man')),
    ...Array.from({ length: 3 }, () => applicant('applied', 'non_binary')),
    ...Array.from({ length: 20 }, () => applicant('applied', 'woman'))
  ];

  // Act
  const report = calc.buildReport(rows, 'gender');

  // Assert
  assert.equal(report.hidden_groups, 2);
  assert.equal(report.groups.find((g) => g.group === 'woman').visible, true);
});

test('people who did not share the dimension are grouped as not_shared and excluded from comparison', () => {
  // Arrange
  const rows = [
    ...Array.from({ length: 6 }, () => applicant('applied', 'woman')),
    ...Array.from({ length: 6 }, () => applicant('applied', null)),
    ...Array.from({ length: 6 }, () => applicant('applied', ''))
  ];

  // Act
  const report = calc.buildReport(rows, 'gender');

  // Assert
  const notShared = report.groups.find((g) => g.group === 'not_shared');
  assert.equal(report.shared, 6);
  assert.equal(report.total, 18);
  assert.equal(notShared.visible, true);
  assert.equal(notShared.applied, 12);
  assert.equal(notShared.flag, false);
  assert.match(notShared.why, /did not share/);
});

test('flags a group whose hire rate is below 80% of the best group at that stage', () => {
  // Arrange: woman group hires 50% (5/10), man group hires 10% (1/10) -- 10% < 0.8 * 50%
  const rows = [
    ...Array.from({ length: 5 }, () => applicant('hired', 'woman')),
    ...Array.from({ length: 5 }, () => applicant('rejected', 'woman')),
    ...Array.from({ length: 1 }, () => applicant('hired', 'man')),
    ...Array.from({ length: 9 }, () => applicant('rejected', 'man'))
  ];

  // Act
  const report = calc.buildReport(rows, 'gender');

  // Assert
  const woman = report.groups.find((g) => g.group === 'woman');
  const man = report.groups.find((g) => g.group === 'man');
  assert.equal(woman.hire_rate, 0.5);
  assert.equal(man.hire_rate, 0.1);
  assert.equal(woman.flag, false);
  assert.equal(man.flag, true);
  assert.match(man.why, /Hire rate 10% is below 80% of the best group's 50%/);
  assert.equal(report.flagged_groups, 1);
});

test('does not flag a group within 80% of the best rate', () => {
  // Arrange: woman hires 50% (5/10), man hires 45% (4.5/10 -> use 9/20) which is >= 40% (0.8 * 50%)
  const rows = [
    ...Array.from({ length: 5 }, () => applicant('hired', 'woman')),
    ...Array.from({ length: 5 }, () => applicant('rejected', 'woman')),
    ...Array.from({ length: 9 }, () => applicant('hired', 'man')),
    ...Array.from({ length: 11 }, () => applicant('rejected', 'man'))
  ];

  // Act
  const report = calc.buildReport(rows, 'gender');

  // Assert
  const man = report.groups.find((g) => g.group === 'man');
  assert.equal(man.flag, false);
  assert.equal(report.flagged_groups, 0);
});

test('counts applied, interviewed, offered and hired by the known stage funnel', () => {
  // Arrange: one applicant at each stage, all sharing the same group
  const rows = [
    applicant('applied', 'woman'),
    applicant('screening', 'woman'),
    applicant('interview', 'woman'),
    applicant('offer', 'woman'),
    applicant('hired', 'woman'),
    applicant('rejected', 'woman')
  ];

  // Act
  const report = calc.buildReport(rows, 'gender', { minGroupSize: 5 });

  // Assert
  const woman = report.groups.find((g) => g.group === 'woman');
  assert.equal(woman.applied, 6);
  assert.equal(woman.interviewed, 3); // interview, offer, hired
  assert.equal(woman.offered, 2); // offer, hired
  assert.equal(woman.hired, 1);
});

test('rejects a minGroupSize outside the allowed range', () => {
  // Arrange
  const rows = [applicant('applied', 'woman')];

  // Act & Assert
  assert.throws(() => calc.buildReport(rows, 'gender', { minGroupSize: 2 }), /smallest group shown/);
  assert.throws(() => calc.buildReport(rows, 'gender', { minGroupSize: 999 }), /smallest group shown/);
});

test('an empty list produces a report with no groups and no flags', () => {
  // Arrange
  const rows = [];

  // Act
  const report = calc.buildReport(rows, 'age_band');

  // Assert
  assert.equal(report.total, 0);
  assert.equal(report.shared, 0);
  assert.equal(report.hidden_groups, 0);
  assert.equal(report.flagged_groups, 0);
  assert.deepEqual(report.groups, []);
});
