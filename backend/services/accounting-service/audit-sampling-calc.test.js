// Tests for audit sampling and evaluation (pure functions, no database).
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  AUDIT_TEMPLATES,
  normalizePopulation,
  poissonFactor,
  attributeSampleSize,
  musSampleSize,
  randomSample,
  systematicSample,
  musSample,
  stratifiedSample,
  drawSample,
  evaluateAttribute,
  evaluateMus,
  evaluateRatio,
  evaluateSampleRun,
} = require('./audit-sampling-calc');

const makePopulation = (count, amountOf = (i) => (i + 1) * 10) =>
  Array.from({ length: count }, (_, i) => ({ id: `E-${String(i + 1).padStart(4, '0')}`, amount: amountOf(i) }));

const ids = (sample) => sample.items.map((item) => item.id);

// ---- population ----

test('normalizePopulation rejects a non-array, missing ids, duplicate ids and bad amounts', () => {
  assert.throws(() => normalizePopulation('x'), /list/i);
  assert.throws(() => normalizePopulation([{ amount: 1 }]), /id/i);
  assert.throws(() => normalizePopulation([{ id: 'a', amount: 1 }, { id: 'a', amount: 2 }]), /twice/i);
  assert.throws(() => normalizePopulation([{ id: 'a', amount: 'abc' }]), /amount/i);
  assert.throws(() => normalizePopulation([{ id: 'a', amount: Infinity }]), /amount/i);
});

test('normalizePopulation keeps negative book values and samples on their absolute value', () => {
  const [item] = normalizePopulation([{ id: 'cr-1', amount: -250 }]);
  assert.equal(item.amount, -250);
  assert.equal(item.absAmount, 250);
});

test('normalizePopulation orders by date then id, so input order does not change the sample', () => {
  const a = normalizePopulation([{ id: 'b', amount: 1 }, { id: 'a', amount: 1 }]);
  assert.deepEqual(a.map((item) => item.id), ['a', 'b']);
  const b = normalizePopulation([{ id: 'a', amount: 1, date: '2026-02-01' }, { id: 'b', amount: 1, date: '2026-01-01' }]);
  assert.deepEqual(b.map((item) => item.id), ['b', 'a']);
});

// ---- sample size ----

test('poissonFactor matches the standard reliability factors', () => {
  assert.ok(Math.abs(poissonFactor(0, 0.95) - 2.996) < 0.001);
  assert.ok(Math.abs(poissonFactor(1, 0.95) - 4.744) < 0.001);
  assert.ok(Math.abs(poissonFactor(0, 0.90) - 2.303) < 0.001);
  assert.ok(Math.abs(poissonFactor(2, 0.95) - 6.296) < 0.001);
});

test('attributeSampleSize: 95% confidence, 5% tolerable, 0% expected gives 60', () => {
  const result = attributeSampleSize({ confidence: 0.95, tolerableRate: 0.05, expectedRate: 0 });
  assert.equal(result.sampleSize, 60);
  assert.equal(result.expectedDeviations, 0);
});

test('attributeSampleSize grows with expected deviations and stays near the AICPA table', () => {
  const result = attributeSampleSize({ confidence: 0.95, tolerableRate: 0.05, expectedRate: 0.01 });
  assert.ok(result.sampleSize >= 90 && result.sampleSize <= 100, `got ${result.sampleSize}`);
  const ninety = attributeSampleSize({ confidence: 0.90, tolerableRate: 0.05, expectedRate: 0 });
  assert.equal(ninety.sampleSize, 47);
});

test('attributeSampleSize rejects expected rate at or above tolerable and bad confidence', () => {
  assert.throws(() => attributeSampleSize({ confidence: 0.95, tolerableRate: 0.05, expectedRate: 0.05 }), /expected/i);
  assert.throws(() => attributeSampleSize({ confidence: 1.2, tolerableRate: 0.05, expectedRate: 0 }), /confidence/i);
  assert.throws(() => attributeSampleSize({ confidence: 0.95, tolerableRate: 0, expectedRate: 0 }), /tolerable/i);
});

test('attributeSampleSize is capped at the population size', () => {
  const result = attributeSampleSize({ confidence: 0.95, tolerableRate: 0.05, expectedRate: 0, populationSize: 40 });
  assert.equal(result.sampleSize, 40);
  assert.equal(result.cappedAtPopulation, true);
});

test('musSampleSize = confidence factor x population value / tolerable misstatement', () => {
  const result = musSampleSize({ confidence: 0.95, populationValue: 1000000, tolerableMisstatement: 50000 });
  assert.equal(result.sampleSize, 60); // 2.996 * 20 = 59.9 -> 60
  assert.ok(Math.abs(result.interval - 1000000 / 60) < 0.01);
});

test('musSampleSize uses the expansion factor when misstatement is expected', () => {
  const result = musSampleSize({ confidence: 0.95, populationValue: 1000000, tolerableMisstatement: 50000, expectedMisstatement: 10000 });
  // 2.996 * 1,000,000 / (50,000 - 10,000 * 1.6) = 88.1 -> 89
  assert.equal(result.sampleSize, 89);
  assert.throws(() => musSampleSize({ confidence: 0.95, populationValue: 1000000, tolerableMisstatement: 50000, expectedMisstatement: 40000 }), /expected/i);
});

test('musSampleSize rejects a zero population value', () => {
  assert.throws(() => musSampleSize({ confidence: 0.95, populationValue: 0, tolerableMisstatement: 100 }), /population value/i);
});

// ---- random ----

test('random sample: same seed gives the same sample, a different seed gives a different one', () => {
  const population = makePopulation(500);
  const first = randomSample(population, 25, 'FY2026');
  const again = randomSample([...population].reverse(), 25, 'FY2026');
  const other = randomSample(population, 25, 'FY2027');
  assert.equal(first.items.length, 25);
  assert.deepEqual(ids(first), ids(again));
  assert.notDeepEqual(ids(first), ids(other));
  assert.equal(new Set(ids(first)).size, 25);
});

test('random sample of an empty population is empty', () => {
  const result = randomSample([], 10, 1);
  assert.equal(result.items.length, 0);
  assert.equal(result.populationCount, 0);
});

test('sample size at or above the population takes every item', () => {
  const population = makePopulation(8);
  for (const method of ['random', 'systematic', 'mus']) {
    const result = drawSample({ method, population, sampleSize: 8, seed: 3 });
    assert.equal(result.items.length, 8, method);
    assert.equal(result.wholePopulation, true, method);
  }
  assert.equal(randomSample(population, 50, 1).items.length, 8);
});

// ---- systematic ----

test('systematic sample picks every k-th item from a seeded random start', () => {
  const population = makePopulation(100);
  const result = systematicSample(population, 10, 42);
  assert.equal(result.items.length, 10);
  assert.equal(result.interval, 10);
  assert.ok(result.randomStart >= 0 && result.randomStart < 10);
  const positions = result.items.map((item) => Number(item.id.slice(2)) - 1);
  for (let i = 1; i < positions.length; i += 1) assert.equal(positions[i] - positions[i - 1], 10);
  assert.deepEqual(ids(systematicSample(population, 10, 42)), ids(result));
});

test('systematic sample handles an interval that is not a whole number', () => {
  const result = systematicSample(makePopulation(25), 10, 7);
  assert.equal(result.items.length, 10);
  assert.equal(new Set(ids(result)).size, 10);
});

// ---- MUS ----

test('MUS always includes items at or above the interval (top stratum)', () => {
  const population = makePopulation(50, () => 100);
  population.push({ id: 'BIG-1', amount: 50000 }, { id: 'BIG-2', amount: -20000 });
  const result = musSample(population, { sampleSize: 10, seed: 9 });
  // total 75,000 / 10 = 7,500 interval
  assert.equal(result.interval, 7500);
  assert.ok(ids(result).includes('BIG-1'));
  assert.ok(ids(result).includes('BIG-2'), 'negative amounts are sampled on their absolute value');
  const big = result.items.find((item) => item.id === 'BIG-1');
  assert.equal(big.topStratum, true);
  assert.ok(big.hits >= 6);
});

test('MUS never selects zero-value items and reports how many there were', () => {
  const population = makePopulation(20);
  population.push({ id: 'ZERO-1', amount: 0 }, { id: 'ZERO-2', amount: 0 });
  const result = musSample(population, { sampleSize: 10, seed: 1 });
  assert.ok(!ids(result).includes('ZERO-1'));
  assert.equal(result.zeroValueCount, 2);
});

test('MUS of a population that is all zero is empty, not an error', () => {
  const result = musSample([{ id: 'a', amount: 0 }], { sampleSize: 5, seed: 1 });
  assert.equal(result.items.length, 0);
  assert.equal(result.populationValue, 0);
});

test('MUS is reproducible and accepts a fixed interval instead of a size', () => {
  const population = makePopulation(300);
  const a = musSample(population, { sampleSize: 30, seed: 'x' });
  const b = musSample(population, { sampleSize: 30, seed: 'x' });
  assert.deepEqual(ids(a), ids(b));
  const byInterval = musSample(population, { interval: 15050, seed: 'x' });
  assert.equal(byInterval.interval, 15050);
  assert.ok(byInterval.items.length > 0);
});

test('MUS selection probability follows value: hit count sums to the number of selection points', () => {
  const result = musSample(makePopulation(200), { sampleSize: 40, seed: 5 });
  const hits = result.items.reduce((sum, item) => sum + item.hits, 0);
  assert.equal(hits, 40);
});

// ---- stratified ----

test('stratified sample splits by amount band and takes each band size', () => {
  const population = makePopulation(100); // 10 .. 1000
  const result = stratifiedSample(population, { boundaries: [300, 800], sampleSizes: [5, 5, 100], seed: 2 });
  assert.equal(result.strata.length, 3);
  assert.equal(result.strata[0].count, 29);
  assert.equal(result.strata[2].count, 21);
  assert.equal(result.strata[2].sampled, 21, 'top band asking for more than it has is taken whole');
  assert.equal(result.items.length, 5 + 5 + 21);
  assert.ok(result.items.every((item) => item.stratum));
});

test('stratified sample shares a total size by band value when no band sizes are given', () => {
  const population = makePopulation(100);
  const result = stratifiedSample(population, { boundaries: [500], sampleSize: 20, seed: 2 });
  const total = result.strata.reduce((sum, band) => sum + band.sampled, 0);
  assert.equal(total, 20);
  assert.ok(result.strata[1].sampled > result.strata[0].sampled);
});

test('stratified sample rejects boundaries that are not rising positive numbers', () => {
  assert.throws(() => stratifiedSample(makePopulation(5), { boundaries: [500, 100], sampleSize: 2, seed: 1 }), /boundaries/i);
  assert.throws(() => stratifiedSample(makePopulation(5), { boundaries: [], sampleSize: 2, seed: 1 }), /boundaries/i);
});

test('drawSample rejects an unknown method and a bad sample size', () => {
  assert.throws(() => drawSample({ method: 'haphazard', population: [], sampleSize: 1, seed: 1 }), /method/i);
  assert.throws(() => drawSample({ method: 'random', population: [], sampleSize: -1, seed: 1 }), /sample size/i);
  assert.throws(() => drawSample({ method: 'random', population: [], sampleSize: 1.5, seed: 1 }), /sample size/i);
});

// ---- evaluation ----

test('evaluateAttribute: no deviations in 60 at 95% passes a 5% tolerable rate', () => {
  const result = evaluateAttribute({ sampleSize: 60, deviations: 0, confidence: 0.95, tolerableRate: 0.05 });
  assert.equal(result.sampleRate, 0);
  assert.ok(Math.abs(result.upperLimit - 0.0499) < 0.001);
  assert.equal(result.result, 'pass');
});

test('evaluateAttribute: two deviations in 60 fails a 5% tolerable rate', () => {
  const result = evaluateAttribute({ sampleSize: 60, deviations: 2, confidence: 0.95, tolerableRate: 0.05 });
  assert.ok(Math.abs(result.sampleRate - 2 / 60) < 1e-9);
  assert.ok(result.upperLimit > 0.05);
  assert.equal(result.result, 'fail');
});

test('evaluateAttribute rejects more deviations than items and an empty sample', () => {
  assert.throws(() => evaluateAttribute({ sampleSize: 5, deviations: 6, confidence: 0.95, tolerableRate: 0.05 }), /deviations/i);
  assert.throws(() => evaluateAttribute({ sampleSize: 0, deviations: 0, confidence: 0.95, tolerableRate: 0.05 }), /sample/i);
});

test('evaluateMus with no misstatements: upper limit is basic precision', () => {
  const result = evaluateMus({ interval: 10000, confidence: 0.95, tolerableMisstatement: 50000, items: [] });
  assert.equal(result.projectedMisstatement, 0);
  assert.ok(Math.abs(result.basicPrecision - 29957.32) < 1);
  assert.equal(result.result, 'pass');
});

test('evaluateMus projects taintings, ranks them and adds incremental allowance', () => {
  const result = evaluateMus({
    interval: 10000,
    confidence: 0.95,
    tolerableMisstatement: 50000,
    items: [
      { id: 'a', bookValue: 1000, auditedValue: 900 }, // 10% tainting -> 1,000
      { id: 'b', bookValue: 2000, auditedValue: 1000 }, // 50% tainting -> 5,000
      { id: 'c', bookValue: 25000, auditedValue: 24000 }, // top stratum, actual 1,000
      { id: 'd', bookValue: 500, auditedValue: 500 }, // no misstatement
    ],
  });
  assert.equal(result.topStratumMisstatement, 1000);
  assert.equal(result.projectedMisstatement, 7000);
  // incremental: (4.744-2.996-1)*5000 + (6.296-4.744-1)*1000
  const expectedAllowance = (4.7439 - 2.9957 - 1) * 5000 + (6.2958 - 4.7439 - 1) * 1000;
  assert.ok(Math.abs(result.incrementalAllowance - expectedAllowance) < 5);
  assert.ok(Math.abs(result.upperLimit - (7000 + 29957.32 + expectedAllowance)) < 5);
  assert.equal(result.result, 'pass');
});

test('evaluateMus fails when the upper limit is above tolerable, and reports understatements apart', () => {
  const result = evaluateMus({
    interval: 10000,
    confidence: 0.95,
    tolerableMisstatement: 30000,
    items: [{ id: 'a', bookValue: 1000, auditedValue: 1200 }],
  });
  assert.equal(result.projectedMisstatement, 0);
  assert.equal(result.understatement.projectedMisstatement, 2000);
  assert.ok(result.upperLimit < 30000);
  const failing = evaluateMus({ interval: 10000, confidence: 0.95, tolerableMisstatement: 20000, items: [] });
  assert.equal(failing.result, 'fail');
});

test('evaluateMus handles negative book values by their size', () => {
  const result = evaluateMus({
    interval: 10000,
    confidence: 0.95,
    tolerableMisstatement: 50000,
    items: [{ id: 'cr', bookValue: -1000, auditedValue: -500 }],
  });
  // misstatement of 500 on a book size of 1,000: tainting 50%
  assert.equal(result.understatement.projectedMisstatement + result.projectedMisstatement, 5000);
});

test('evaluateRatio projects per stratum and adds top-stratum misstatement as found', () => {
  const result = evaluateRatio({
    tolerableMisstatement: 10000,
    strata: [
      { name: 'low', populationValue: 100000, sampleValue: 10000, misstatement: 200, wholeStratum: false },
      { name: 'top', populationValue: 50000, sampleValue: 50000, misstatement: 1000, wholeStratum: true },
    ],
  });
  assert.equal(result.projectedMisstatement, 2000 + 1000);
  assert.equal(result.result, 'pass');
  assert.equal(result.upperLimit, null);
  assert.throws(() => evaluateRatio({ tolerableMisstatement: 1, strata: [{ name: 'x', populationValue: 10, sampleValue: 0, misstatement: 1 }] }), /sample value/i);
});

test('evaluateSampleRun refuses to evaluate while items are untested', () => {
  assert.throws(() => evaluateSampleRun({ testType: 'attribute', confidence: 0.95, tolerableRate: 0.05, items: [{ id: 'a', tested: false }] }), /not tested/i);
});

test('evaluateSampleRun counts exceptions for an attribute test', () => {
  const items = Array.from({ length: 60 }, (_, i) => ({ id: `i${i}`, tested: true, isException: i === 0 }));
  const result = evaluateSampleRun({ testType: 'attribute', confidence: 0.95, tolerableRate: 0.1, items });
  assert.equal(result.deviations, 1);
  assert.equal(result.result, 'pass');
});

test('evaluateSampleRun uses MUS for an MUS sample and ratio per band for a stratified one', () => {
  const mus = evaluateSampleRun({
    testType: 'monetary', method: 'mus', interval: 10000, confidence: 0.95, tolerableMisstatement: 50000,
    items: [{ id: 'a', tested: true, bookValue: 1000, auditedValue: 900 }, { id: 'b', tested: true, bookValue: 400, auditedValue: null }],
  });
  assert.equal(mus.basis, 'mus');
  assert.equal(mus.projectedMisstatement, 1000);

  const ratio = evaluateSampleRun({
    testType: 'monetary', method: 'stratified', tolerableMisstatement: 5000,
    strata: [{ name: 'low', value: 20000, wholeStratum: false }, { name: 'top', value: 9000, wholeStratum: true }],
    items: [
      { id: 'a', tested: true, bookValue: 1000, auditedValue: 950, stratum: 'low' },
      { id: 'b', tested: true, bookValue: 1000, auditedValue: 1000, stratum: 'low' },
      { id: 'c', tested: true, bookValue: 9000, auditedValue: 8800, stratum: 'top' },
    ],
  });
  assert.equal(ratio.basis, 'ratio');
  assert.equal(ratio.projectedMisstatement, 50 / 2000 * 20000 + 200);
});

// ---- templates ----

test('audit templates have unique keys and non-empty step lists', () => {
  const keys = AUDIT_TEMPLATES.map((template) => template.key);
  assert.equal(new Set(keys).size, keys.length);
  for (const template of AUDIT_TEMPLATES) {
    assert.ok(template.steps.length >= 3, template.key);
    for (const step of template.steps) assert.ok(step.title, template.key);
  }
});
