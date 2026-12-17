// Tests for acceptance sampling and SPC control charts (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  validatePlan,
  findSamplingRule,
  decideLot,
  evaluateSpc,
} = require('./quality-inspection-calc');

const basePlan = () => ({
  name: 'Shaft diameter',
  characteristics: [
    { id: 'dia', name: 'Diameter', lsl: 9.9, usl: 10.1 },
    { id: 'len', name: 'Length', lsl: 49, usl: null },
  ],
  sampling: [
    { lotMin: 5, lotMax: 50, sampleSize: 5, acceptNumber: 0 },
    { lotMin: 51, lotMax: 500, sampleSize: 13, acceptNumber: 1 },
  ],
});

const validBasePlan = () => validatePlan(basePlan());

const conformingSample = (unitNo) => ({ unitNo, measurements: { dia: 10.0, len: 50 } });

test('validatePlan accepts a well formed plan and sorts sampling bands by lot size', () => {
  const plan = validatePlan({ ...basePlan(), sampling: basePlan().sampling.reverse() });

  assert.equal(plan.name, 'Shaft diameter');
  assert.equal(plan.sampling[0].lotMin, 5);
  assert.equal(plan.sampling[1].lotMin, 51);
});

test('validatePlan defaults itemId and stage to null when not given', () => {
  const plan = validBasePlan();

  assert.equal(plan.itemId, null);
  assert.equal(plan.stage, null);
});

test('validatePlan keeps a given itemId and stage', () => {
  const plan = validatePlan({ ...basePlan(), itemId: 'a1b2c3d4-0000-0000-0000-000000000000', stage: 'incoming' });

  assert.equal(plan.itemId, 'a1b2c3d4-0000-0000-0000-000000000000');
  assert.equal(plan.stage, 'incoming');
});

test('validatePlan rejects a stage outside incoming, in_process or finished', () => {
  const plan = basePlan();
  plan.stage = 'warehouse';

  assert.throws(() => validatePlan(plan), /Stage must be one of/);
});

test('validatePlan rejects a characteristic with no limits', () => {
  const plan = basePlan();
  plan.characteristics[1] = { name: 'Weight', lsl: null, usl: null };

  assert.throws(() => validatePlan(plan), /at least one limit/);
});

test('validatePlan rejects a lower limit above the upper limit', () => {
  const plan = basePlan();
  plan.characteristics[0] = { name: 'Diameter', lsl: 10.2, usl: 10.1 };

  assert.throws(() => validatePlan(plan), /lower limit/);
});

test('validatePlan rejects overlapping lot bands', () => {
  const plan = basePlan();
  plan.sampling[1].lotMin = 40;

  assert.throws(() => validatePlan(plan), /overlap/);
});

test('validatePlan rejects an accept number that is not below the sample size', () => {
  const plan = basePlan();
  plan.sampling[0].acceptNumber = 5;

  assert.throws(() => validatePlan(plan), /accept number/);
});

test('validatePlan rejects a sample larger than the smallest lot in its band', () => {
  const plan = basePlan();
  plan.sampling = [
    { lotMin: 1, lotMax: 2, sampleSize: 1, acceptNumber: 0 },
    { lotMin: 3, lotMax: 500, sampleSize: 5, acceptNumber: 0 },
  ];

  assert.throws(() => validatePlan(plan), /sample size/);
});

test('findSamplingRule returns the band that contains the lot size', () => {
  const rule = findSamplingRule(validBasePlan().sampling, 120);

  assert.equal(rule.sampleSize, 13);
  assert.equal(rule.acceptNumber, 1);
});

test('findSamplingRule returns null when no band covers the lot size', () => {
  assert.equal(findSamplingRule(validBasePlan().sampling, 900), null);
});

test('decideLot rejects a lot when defects exceed the accept number', () => {
  const plan = validBasePlan();
  const samples = [conformingSample(1), conformingSample(2), { unitNo: 3, measurements: { dia: 10.2, len: 50 } }, conformingSample(4), conformingSample(5)];

  const result = decideLot({ sampling: plan.sampling, characteristics: plan.characteristics, lotSize: 30, samples });

  assert.equal(result.decision, 'reject');
  assert.equal(result.defectCount, 1);
  assert.deepEqual(result.defectiveUnits, [3]);
});

test('decideLot accepts a lot with zero defects', () => {
  const plan = validBasePlan();
  const samples = [1, 2, 3, 4, 5].map(conformingSample);

  const result = decideLot({ sampling: plan.sampling, characteristics: plan.characteristics, lotSize: 30, samples });

  assert.equal(result.decision, 'accept');
  assert.equal(result.defectCount, 0);
  assert.equal(result.sampleSize, 5);
  assert.equal(result.acceptNumber, 0);
});

test('decideLot accepts a lot with one defect when the band allows one', () => {
  const plan = validBasePlan();
  const samples = Array.from({ length: 13 }, (_, index) => ({
    unitNo: index + 1,
    measurements: { dia: index === 0 ? 9.5 : 10.0, len: 50 },
  }));

  const result = decideLot({ sampling: plan.sampling, characteristics: plan.characteristics, lotSize: 120, samples });

  assert.equal(result.decision, 'accept');
  assert.equal(result.defectCount, 1);
});

test('decideLot rejects a sample count that does not match the plan', () => {
  const plan = validBasePlan();

  assert.throws(
    () => decideLot({ sampling: plan.sampling, characteristics: plan.characteristics, lotSize: 30, samples: [conformingSample(1)] }),
    /expected 5 samples/,
  );
});

test('decideLot rejects a lot size that no band covers', () => {
  const plan = validBasePlan();

  assert.throws(
    () => decideLot({ sampling: plan.sampling, characteristics: plan.characteristics, lotSize: 900, samples: [] }),
    /No sampling rule/,
  );
});

test('decideLot names the characteristic when a measurement is missing', () => {
  const plan = validBasePlan();
  const samples = [1, 2, 3, 4, 5].map((unitNo) => ({ unitNo, measurements: { dia: 10.0 } }));

  assert.throws(
    () => decideLot({ sampling: plan.sampling, characteristics: plan.characteristics, lotSize: 30, samples }),
    /Length/,
  );
});

test('evaluateSpc sets limits at the mean plus or minus 3 sample standard deviations', () => {
  const result = evaluateSpc([10, 12, 11, 13, 9]);

  assert.equal(result.mean, 11);
  assert.ok(Math.abs(result.stdDev - Math.sqrt(2.5)) < 1e-9);
  assert.ok(Math.abs(result.ucl - (11 + 3 * Math.sqrt(2.5))) < 1e-9);
  assert.ok(Math.abs(result.lcl - (11 - 3 * Math.sqrt(2.5))) < 1e-9);
  assert.deepEqual(result.outOfControlIndexes, []);
});

test('evaluateSpc flags a point outside the control limits', () => {
  // Nineteen readings near 10 plus one far outlier at index 18.
  const values = [10, 10.1, 9.9, 10, 10.05, 9.95, 10, 10.02, 9.98, 10, 10.1, 9.9, 10, 10.05, 9.95, 10, 10.02, 9.98, 14];

  const result = evaluateSpc(values);

  assert.deepEqual(result.outOfControlIndexes, [18]);
  assert.ok(result.flagged.includes(18));
});

test('evaluateSpc flags seven consecutive points on one side of the mean', () => {
  const values = [9, 11, 10.5, 10.6, 10.4, 10.7, 10.5, 10.8, 10.6, 9.5, 11, 9];

  const result = evaluateSpc(values);

  assert.deepEqual(result.runViolations, [{ startIndex: 1, endIndex: 8, side: 'above' }]);
  assert.deepEqual(result.outOfControlIndexes, []);
  assert.ok(result.flagged.includes(1) && result.flagged.includes(8));
  assert.ok(!result.flagged.includes(9));
});

test('evaluateSpc does not flag a run of six points on one side', () => {
  const values = [9, 9.5, 10.5, 10.6, 10.4, 10.7, 10.5, 10.6, 9.2, 9.6, 9];

  const result = evaluateSpc(values);

  assert.deepEqual(result.runViolations, []);
});

test('evaluateSpc breaks a run at a point exactly on the mean', () => {
  // Seven readings above 10, one on 10, seven below 10: mean is exactly 10.
  const above = Array(7).fill(10.5);
  const below = Array(7).fill(9.5);
  const values = [...above, 10, ...below];

  const result = evaluateSpc(values);

  assert.equal(result.mean, 10);
  assert.deepEqual(result.runViolations, [
    { startIndex: 0, endIndex: 6, side: 'above' },
    { startIndex: 8, endIndex: 14, side: 'below' },
  ]);
});

test('evaluateSpc needs at least two measurements', () => {
  assert.throws(() => evaluateSpc([10]), /at least 2/);
});

test('evaluateSpc rejects non numeric measurements', () => {
  assert.throws(() => evaluateSpc([10, 'abc', 11]), /finite/);
});
