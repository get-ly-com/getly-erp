// Audit sampling: sample size, sample selection and evaluation. Pure functions, no database, no AI.
//
// Methods: random (seeded), systematic (fixed interval, seeded random start), monetary unit sampling
// (MUS, probability proportional to size; items at or above the interval are always taken) and
// stratified by amount band (seeded random inside each band).
// Sample sizes and upper limits use the Poisson approximation that the AICPA audit sampling tables are
// built on. Negative amounts (credit notes, reversals) are kept as they are for the book value and
// sampled on their absolute value, so a large credit is as likely to be picked as a large debit.

const METHODS = ['random', 'systematic', 'mus', 'stratified'];
const MAX_POPULATION = 200000;
const MAX_ATTRIBUTE_SAMPLE = 5000;

// AICPA expansion factors for expected misstatement in MUS sample sizes, by confidence level.
const EXPANSION_FACTORS = { 0.99: 1.9, 0.95: 1.6, 0.9: 1.5, 0.85: 1.4, 0.8: 1.3, 0.75: 1.25, 0.7: 1.2 };

const AUDIT_TEMPLATES = [
  {
    key: 'revenue',
    name: 'Revenue and receivables',
    steps: [
      { title: 'Agree revenue in the ledger to the sales listing', area: 'revenue' },
      { title: 'Vouch a sample of invoices to orders and delivery proof', area: 'revenue', testType: 'monetary' },
      { title: 'Test cut-off: invoices either side of period end', area: 'revenue' },
      { title: 'Confirm a sample of customer balances', area: 'receivables', testType: 'monetary' },
      { title: 'Review overdue debts and the bad debt allowance', area: 'receivables' },
    ],
  },
  {
    key: 'purchases',
    name: 'Purchases and payables',
    steps: [
      { title: 'Agree payables in the ledger to the supplier listing', area: 'payables' },
      { title: 'Vouch a sample of bills to purchase orders and goods received', area: 'purchases', testType: 'monetary' },
      { title: 'Test approval of a sample of bills', area: 'purchases', testType: 'attribute' },
      { title: 'Search for unrecorded liabilities after period end', area: 'payables' },
      { title: 'Reconcile main supplier statements', area: 'payables' },
    ],
  },
  {
    key: 'cash',
    name: 'Cash and bank',
    steps: [
      { title: 'Get bank confirmations for every account', area: 'cash' },
      { title: 'Re-perform the period-end bank reconciliations', area: 'cash' },
      { title: 'Vouch a sample of payments to support and approval', area: 'cash', testType: 'attribute' },
      { title: 'Review large or unusual receipts and payments', area: 'cash' },
    ],
  },
  {
    key: 'payroll',
    name: 'Payroll',
    steps: [
      { title: 'Agree payroll cost to payroll reports', area: 'payroll' },
      { title: 'Check a sample of employees exist and pay rates are approved', area: 'payroll', testType: 'attribute' },
      { title: 'Re-perform tax and deduction calculations for the sample', area: 'payroll' },
      { title: 'Review leavers paid after their leaving date', area: 'payroll' },
    ],
  },
  {
    key: 'journals',
    name: 'Journal entries',
    steps: [
      { title: 'Get the full journal listing and agree it to the trial balance', area: 'journals' },
      { title: 'Pick out manual, weekend and round-sum journals', area: 'journals' },
      { title: 'Vouch a sample of journals to support and approval', area: 'journals', testType: 'attribute' },
      { title: 'Review period-end and post-close journals', area: 'journals' },
    ],
  },
];

const fail = (message) => {
  throw new Error(message);
};

const round2 = (value) => Math.round(value * 100) / 100;

// ---- seeded random numbers ----

// FNV-1a hash of the seed text, then mulberry32. Same seed, same numbers, on every machine.
const createRng = (seed) => {
  if (seed === undefined || seed === null || String(seed).trim() === '') fail('A seed is required');
  const text = String(seed);
  let hash = 2166136261;
  for (let i = 0; i < text.length; i += 1) {
    hash ^= text.charCodeAt(i);
    hash = Math.imul(hash, 16777619) >>> 0;
  }
  let state = hash;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
};

// ---- population ----

const normalizePopulation = (population) => {
  if (!Array.isArray(population)) fail('Population must be a list of records');
  if (population.length > MAX_POPULATION) fail(`Population can have at most ${MAX_POPULATION} records`);
  const seen = new Set();
  const items = population.map((record) => {
    const id = record && record.id !== undefined && record.id !== null ? String(record.id).trim() : '';
    if (!id) fail('Every record needs an id');
    if (seen.has(id)) fail(`Record ${id} is in the population twice`);
    seen.add(id);
    const amount = typeof record.amount === 'string' && record.amount.trim() !== '' ? Number(record.amount) : record.amount;
    if (typeof amount !== 'number' || !Number.isFinite(amount)) fail(`Record ${id} needs a numeric amount`);
    return {
      id,
      amount: round2(amount),
      absAmount: round2(Math.abs(amount)),
      date: record.date ? String(record.date) : null,
      label: record.label ? String(record.label) : null,
    };
  });
  const key = (item) => `${item.date || ''}|${item.id}`;
  return items.sort((a, b) => (key(a) < key(b) ? -1 : key(a) > key(b) ? 1 : 0));
};

const sumAbs = (items) => round2(items.reduce((sum, item) => sum + item.absAmount, 0));

const assertSampleSize = (value) => {
  if (!Number.isInteger(value) || value < 0) fail('Sample size must be a whole number, zero or more');
  return value;
};

const summary = (method, population, picked, extra = {}) => ({
  method,
  populationCount: population.length,
  populationValue: sumAbs(population),
  sampleCount: picked.length,
  sampleValue: sumAbs(picked),
  items: picked,
  ...extra,
});

// ---- statistics ----

const poissonCdf = (k, lambda) => {
  let term = Math.exp(-lambda);
  let total = term;
  for (let i = 1; i <= k; i += 1) {
    term *= lambda / i;
    total += term;
  }
  return total;
};

const assertConfidence = (confidence) => {
  if (typeof confidence !== 'number' || !(confidence > 0 && confidence < 1)) fail('Confidence must be between 0 and 1, for example 0.95');
  return confidence;
};

// Upper limit factor: the mean at which seeing k or fewer events has probability 1 - confidence.
const poissonFactor = (k, confidence) => {
  if (!Number.isInteger(k) || k < 0) fail('Deviation count must be a whole number, zero or more');
  assertConfidence(confidence);
  const target = 1 - confidence;
  let low = 0;
  let high = Math.max(10, 2 * (k + 10));
  while (poissonCdf(k, high) > target) high *= 2;
  for (let i = 0; i < 200; i += 1) {
    const mid = (low + high) / 2;
    if (poissonCdf(k, mid) > target) low = mid;
    else high = mid;
  }
  return (low + high) / 2;
};

const assertRate = (value, name) => {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0 || value >= 1) fail(`${name} must be a rate from 0 up to (not including) 1`);
  return value;
};

// Attribute (tests of controls) sample size: smallest n where the upper deviation limit for the
// deviations we expect to find, ceil(n x expected rate), is within the tolerable rate.
const attributeSampleSize = ({ confidence, tolerableRate, expectedRate = 0, populationSize } = {}) => {
  assertConfidence(confidence);
  assertRate(tolerableRate, 'Tolerable deviation rate');
  if (tolerableRate === 0) fail('Tolerable deviation rate must be above 0');
  assertRate(expectedRate, 'Expected deviation rate');
  if (expectedRate >= tolerableRate) fail('Expected deviation rate must be below the tolerable rate');

  for (let n = 1; n <= MAX_ATTRIBUTE_SAMPLE; n += 1) {
    const expectedDeviations = Math.max(0, Math.ceil(n * expectedRate - 1e-9));
    const factor = poissonFactor(expectedDeviations, confidence);
    if (factor / n <= tolerableRate) {
      const capped = Number.isInteger(populationSize) && populationSize >= 0 && n > populationSize;
      return {
        sampleSize: capped ? populationSize : n,
        expectedDeviations,
        factor: Math.round(factor * 10000) / 10000,
        cappedAtPopulation: capped,
        basis: 'Poisson approximation',
      };
    }
  }
  return fail('The expected rate is too close to the tolerable rate for a sensible sample');
};

const assertMoney = (value, name, { allowZero = false } = {}) => {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0 || (!allowZero && value === 0)) {
    fail(`${name} must be ${allowZero ? 'zero or more' : 'more than zero'}`);
  }
  return value;
};

// MUS sample size: confidence factor x population value / (tolerable - expected x expansion factor).
const musSampleSize = ({ confidence, populationValue, tolerableMisstatement, expectedMisstatement = 0 } = {}) => {
  assertConfidence(confidence);
  assertMoney(populationValue, 'Population value');
  assertMoney(tolerableMisstatement, 'Tolerable misstatement');
  assertMoney(expectedMisstatement, 'Expected misstatement', { allowZero: true });

  let expansionFactor = 0;
  if (expectedMisstatement > 0) {
    expansionFactor = EXPANSION_FACTORS[Math.round(confidence * 100) / 100];
    if (!expansionFactor) fail('With expected misstatement, confidence must be 0.70, 0.75, 0.80, 0.85, 0.90, 0.95 or 0.99');
  }
  const room = tolerableMisstatement - expectedMisstatement * expansionFactor;
  if (room <= 0) fail('Expected misstatement is too large for the tolerable misstatement');

  const factor = poissonFactor(0, confidence);
  const sampleSize = Math.max(1, Math.ceil(factor * populationValue / room - 1e-9));
  return {
    sampleSize,
    interval: round2(populationValue / sampleSize),
    confidenceFactor: Math.round(factor * 10000) / 10000,
    expansionFactor,
  };
};

// ---- selection ----

const randomPick = (items, n, rng) => {
  const pool = items.map((_, index) => index);
  const take = Math.min(n, pool.length);
  for (let i = 0; i < take; i += 1) {
    const j = i + Math.floor(rng() * (pool.length - i));
    [pool[i], pool[j]] = [pool[j], pool[i]];
  }
  return pool.slice(0, take).sort((a, b) => a - b).map((index) => items[index]);
};

const randomSample = (population, sampleSize, seed) => {
  const items = normalizePopulation(population);
  const n = assertSampleSize(sampleSize);
  const rng = createRng(seed);
  const picked = randomPick(items, n, rng).map((item) => ({ ...item }));
  return summary('random', items, picked, { seed: String(seed), wholePopulation: items.length > 0 && n >= items.length });
};

const systematicSample = (population, sampleSize, seed) => {
  const items = normalizePopulation(population);
  const n = assertSampleSize(sampleSize);
  const rng = createRng(seed);
  if (n === 0 || items.length === 0) return summary('systematic', items, [], { seed: String(seed), interval: null, randomStart: null, wholePopulation: false });
  if (n >= items.length) {
    return summary('systematic', items, items.map((item) => ({ ...item })), { seed: String(seed), interval: 1, randomStart: 0, wholePopulation: true });
  }
  const interval = items.length / n;
  const randomStart = rng() * interval;
  const picked = [];
  for (let k = 0; k < n; k += 1) picked.push({ ...items[Math.floor(randomStart + k * interval)] });
  return summary('systematic', items, picked, {
    seed: String(seed),
    interval: Math.round(interval * 10000) / 10000,
    randomStart: Math.round(randomStart * 10000) / 10000,
    wholePopulation: false,
  });
};

// MUS: each currency unit is a sampling unit. Selection points are start + k x interval over the
// running total of absolute values; a record is picked if any point lands in it. Records at or above
// the interval always hold a point (top stratum). Zero-value records can never be picked.
const musSample = (population, { sampleSize, interval: fixedInterval, seed } = {}) => {
  const items = normalizePopulation(population);
  const rng = createRng(seed);
  const nonZero = items.filter((item) => item.absAmount > 0);
  const zeroValueCount = items.length - nonZero.length;
  const total = sumAbs(nonZero);
  const base = { seed: String(seed), zeroValueCount };

  if (fixedInterval === undefined || fixedInterval === null) assertSampleSize(sampleSize);
  else assertMoney(fixedInterval, 'Sampling interval');

  if (total === 0 || (fixedInterval == null && sampleSize === 0)) {
    return summary('mus', items, [], { ...base, interval: null, randomStart: null, wholePopulation: false });
  }
  if (fixedInterval == null && sampleSize >= nonZero.length) {
    const all = nonZero.map((item) => ({ ...item, hits: 1, topStratum: true }));
    return summary('mus', items, all, { ...base, interval: null, randomStart: null, wholePopulation: true });
  }

  const interval = fixedInterval == null ? total / sampleSize : fixedInterval;
  const randomStart = rng() * interval;
  const picked = [];
  let point = randomStart;
  let cumulative = 0;
  for (const item of nonZero) {
    const from = cumulative;
    cumulative += item.absAmount;
    let hits = 0;
    while (point >= from && point < cumulative) {
      hits += 1;
      point += interval;
    }
    if (hits > 0) picked.push({ ...item, hits, topStratum: item.absAmount >= interval });
  }
  return summary('mus', items, picked, {
    ...base,
    interval: round2(interval),
    randomStart: round2(randomStart),
    wholePopulation: false,
  });
};

const assertBoundaries = (boundaries) => {
  if (!Array.isArray(boundaries) || boundaries.length === 0) fail('Band boundaries must be a list of amounts, for example [1000, 10000]');
  boundaries.forEach((value, index) => {
    if (typeof value !== 'number' || !Number.isFinite(value) || value <= 0) fail('Band boundaries must be amounts above zero');
    if (index > 0 && value <= boundaries[index - 1]) fail('Band boundaries must rise from low to high');
  });
  return boundaries;
};

// Largest-remainder share of a total by weight, never more than each band holds.
const allocate = (total, weights, caps) => {
  const sum = weights.reduce((acc, weight) => acc + weight, 0);
  if (sum === 0) return weights.map(() => 0);
  const raw = weights.map((weight) => (total * weight) / sum);
  const sizes = raw.map(Math.floor);
  let left = total - sizes.reduce((acc, size) => acc + size, 0);
  const order = raw.map((value, index) => ({ index, rest: value - Math.floor(value) })).sort((a, b) => b.rest - a.rest || a.index - b.index);
  for (const { index } of order) {
    if (left <= 0) break;
    sizes[index] += 1;
    left -= 1;
  }
  return sizes.map((size, index) => Math.min(size, caps[index]));
};

const bandLabel = (low, high) => (high === null ? `${low} and over` : `${low} to under ${high}`);

const stratifiedSample = (population, { boundaries, sampleSizes, sampleSize, seed } = {}) => {
  const items = normalizePopulation(population);
  assertBoundaries(boundaries);
  createRng(seed);
  const edges = [0, ...boundaries];
  const bands = edges.map((low, index) => {
    const high = index + 1 < edges.length ? edges[index + 1] : null;
    const members = items.filter((item) => item.absAmount >= low && (high === null || item.absAmount < high));
    return { name: bandLabel(low, high), low, high, members };
  });

  let sizes;
  if (Array.isArray(sampleSizes)) {
    if (sampleSizes.length !== bands.length) fail(`Give one sample size per band (${bands.length})`);
    sizes = sampleSizes.map((size) => Math.min(assertSampleSize(size), Number.MAX_SAFE_INTEGER));
  } else {
    assertSampleSize(sampleSize);
    const values = bands.map((band) => sumAbs(band.members));
    const byValue = values.some((value) => value > 0);
    sizes = allocate(sampleSize, byValue ? values : bands.map((band) => band.members.length), bands.map((band) => band.members.length));
  }

  const picked = [];
  const strata = bands.map((band, index) => {
    const chosen = randomPick(band.members, sizes[index], createRng(`${seed}#${index}`));
    chosen.forEach((item) => picked.push({ ...item, stratum: band.name }));
    return {
      name: band.name,
      low: band.low,
      high: band.high,
      count: band.members.length,
      value: sumAbs(band.members),
      sampled: chosen.length,
      sampledValue: sumAbs(chosen),
      wholeStratum: band.members.length > 0 && chosen.length === band.members.length,
    };
  });
  const key = (item) => `${item.date || ''}|${item.id}`;
  picked.sort((a, b) => (key(a) < key(b) ? -1 : key(a) > key(b) ? 1 : 0));
  return summary('stratified', items, picked, { seed: String(seed), strata, wholePopulation: items.length > 0 && picked.length === items.length });
};

const drawSample = ({ method, population, sampleSize, interval, boundaries, sampleSizes, seed } = {}) => {
  if (!METHODS.includes(method)) fail(`Sampling method must be one of: ${METHODS.join(', ')}`);
  if (method !== 'stratified' || !Array.isArray(sampleSizes)) {
    if (!(method === 'mus' && interval != null)) assertSampleSize(sampleSize);
  }
  if (method === 'random') return randomSample(population, sampleSize, seed);
  if (method === 'systematic') return systematicSample(population, sampleSize, seed);
  if (method === 'mus') return musSample(population, { sampleSize, interval, seed });
  return stratifiedSample(population, { boundaries, sampleSizes, sampleSize, seed });
};

// ---- evaluation ----

const evaluateAttribute = ({ sampleSize, deviations, confidence, tolerableRate } = {}) => {
  if (!Number.isInteger(sampleSize) || sampleSize <= 0) fail('The sample has no tested items');
  if (!Number.isInteger(deviations) || deviations < 0 || deviations > sampleSize) fail('Deviations must be a whole number from 0 up to the sample size');
  assertRate(tolerableRate, 'Tolerable deviation rate');
  const factor = poissonFactor(deviations, confidence);
  const upperLimit = Math.min(1, factor / sampleSize);
  return {
    testType: 'attribute',
    sampleSize,
    deviations,
    sampleRate: deviations / sampleSize,
    upperLimit: Math.round(upperLimit * 1000000) / 1000000,
    allowanceForSamplingRisk: Math.round((upperLimit - deviations / sampleSize) * 1000000) / 1000000,
    tolerableRate,
    result: upperLimit <= tolerableRate ? 'pass' : 'fail',
  };
};

// Misstatement sized against the absolute book value: positive = overstated, negative = understated.
const misstatementOf = (item) => {
  const book = Number(item.bookValue);
  const audited = Number(item.auditedValue);
  if (!Number.isFinite(book) || !Number.isFinite(audited)) fail(`Item ${item.id} needs a book value and an audited value`);
  const sign = book < 0 ? -1 : 1;
  return { book, size: Math.abs(book), misstatement: sign * (book - audited) };
};

// One side (over- or understatement) of a MUS evaluation: projected + basic precision + incremental allowance.
const musSide = (lower, topTotal, interval, confidence) => {
  const ranked = [...lower].sort((a, b) => b.projected - a.projected);
  const basicPrecision = poissonFactor(0, confidence) * interval;
  let incrementalAllowance = 0;
  ranked.forEach((entry, index) => {
    const step = poissonFactor(index + 1, confidence) - poissonFactor(index, confidence);
    incrementalAllowance += (step - 1) * entry.projected;
  });
  const projectedLower = ranked.reduce((sum, entry) => sum + entry.projected, 0);
  const projectedMisstatement = round2(projectedLower + topTotal);
  return {
    projectedMisstatement,
    basicPrecision: round2(basicPrecision),
    incrementalAllowance: round2(incrementalAllowance),
    upperLimit: round2(projectedMisstatement + basicPrecision + incrementalAllowance),
  };
};

const evaluateMus = ({ interval, confidence, tolerableMisstatement, items = [] } = {}) => {
  assertMoney(interval, 'Sampling interval');
  assertConfidence(confidence);
  assertMoney(tolerableMisstatement, 'Tolerable misstatement');
  if (!Array.isArray(items)) fail('Items must be a list');

  const over = { lower: [], top: 0 };
  const under = { lower: [], top: 0 };
  const details = [];
  for (const item of items) {
    const { size, misstatement } = misstatementOf(item);
    if (size === 0) fail(`Item ${item.id} has a book value of 0, which MUS cannot pick`);
    if (misstatement === 0) continue;
    const side = misstatement > 0 ? over : under;
    const amount = Math.abs(misstatement);
    if (size >= interval) {
      side.top += amount;
      details.push({ id: item.id, misstatement: round2(misstatement), topStratum: true, tainting: null, projected: round2(misstatement) });
    } else {
      const tainting = amount / size;
      side.lower.push({ id: item.id, projected: tainting * interval });
      details.push({ id: item.id, misstatement: round2(misstatement), topStratum: false, tainting: Math.round(tainting * 10000) / 10000, projected: round2(Math.sign(misstatement) * tainting * interval) });
    }
  }

  const overstatement = musSide(over.lower, over.top, interval, confidence);
  const understatement = musSide(under.lower, under.top, interval, confidence);
  const passes = overstatement.upperLimit <= tolerableMisstatement && understatement.upperLimit <= tolerableMisstatement;
  return {
    testType: 'monetary',
    basis: 'mus',
    interval,
    ...overstatement,
    topStratumMisstatement: round2(over.top),
    understatement: { ...understatement, topStratumMisstatement: round2(under.top) },
    tolerableMisstatement,
    misstatements: details,
    result: passes ? 'pass' : 'fail',
  };
};

// Ratio projection for random, systematic and stratified samples: misstatement / sample value x
// population value, per stratum. Strata tested in full count as found. No statistical upper limit.
const evaluateRatio = ({ tolerableMisstatement, strata = [] } = {}) => {
  assertMoney(tolerableMisstatement, 'Tolerable misstatement');
  if (!Array.isArray(strata) || strata.length === 0) fail('At least one stratum is needed');
  const rows = strata.map((stratum) => {
    const misstatement = Number(stratum.misstatement) || 0;
    if (stratum.wholeStratum) return { name: stratum.name, misstatement: round2(misstatement), projected: round2(misstatement) };
    if (!(stratum.sampleValue > 0)) {
      if (misstatement === 0) return { name: stratum.name, misstatement: 0, projected: 0 };
      fail(`Stratum ${stratum.name} has no sample value to project from`);
    }
    return { name: stratum.name, misstatement: round2(misstatement), projected: round2((misstatement / stratum.sampleValue) * stratum.populationValue) };
  });
  const projectedMisstatement = round2(rows.reduce((sum, row) => sum + row.projected, 0));
  return {
    testType: 'monetary',
    basis: 'ratio',
    projectedMisstatement,
    upperLimit: null,
    strata: rows,
    tolerableMisstatement,
    result: Math.abs(projectedMisstatement) <= tolerableMisstatement ? 'pass' : 'fail',
  };
};

// Evaluates a saved sample: picks attribute, MUS or ratio evaluation from the sample's set-up.
const evaluateSampleRun = ({ testType, method, interval, confidence, tolerableRate, tolerableMisstatement, populationValue, strata, items = [] } = {}) => {
  const untested = items.filter((item) => !item.tested).length;
  if (untested > 0) fail(`${untested} sampled item(s) are not tested yet`);
  if (testType === 'attribute') {
    return evaluateAttribute({ sampleSize: items.length, deviations: items.filter((item) => item.isException).length, confidence, tolerableRate });
  }
  if (testType !== 'monetary') fail('Test type must be attribute or monetary');

  const withValues = items.map((item) => ({
    id: item.id,
    bookValue: Number(item.bookValue),
    auditedValue: item.auditedValue === null || item.auditedValue === undefined ? Number(item.bookValue) : Number(item.auditedValue),
    stratum: item.stratum || null,
  }));
  if (method === 'mus' && interval) return evaluateMus({ interval, confidence, tolerableMisstatement, items: withValues });

  const groups = Array.isArray(strata) && strata.length
    ? strata.map((stratum) => ({ ...stratum, members: withValues.filter((item) => item.stratum === stratum.name) }))
    : [{ name: 'all', populationValue, wholeStratum: method === 'mus', members: withValues }];
  return evaluateRatio({
    tolerableMisstatement,
    strata: groups.map((group) => ({
      name: group.name,
      populationValue: Number(group.populationValue ?? group.value) || 0,
      sampleValue: round2(group.members.reduce((sum, item) => sum + Math.abs(item.bookValue), 0)),
      misstatement: group.members.reduce((sum, item) => sum + misstatementOf(item).misstatement, 0),
      wholeStratum: Boolean(group.wholeStratum),
    })),
  });
};

module.exports = {
  METHODS,
  AUDIT_TEMPLATES,
  EXPANSION_FACTORS,
  createRng,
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
};
