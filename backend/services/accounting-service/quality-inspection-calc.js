// Acceptance sampling and statistical process control (SPC) maths. Pure functions, no database.
// The route file validates requests and talks to the database; this file decides.

const SPC_SIGMA = 3;
const SPC_RUN_LENGTH = 7;

const badInput = (message) => Object.assign(new Error(message), { status: 400 });

// Where in the goods flow a plan applies: receiving, mid-production, or the finished item/lot.
const STAGES = ['incoming', 'in_process', 'finished'];

const isBlank = (value) => typeof value !== 'string' || value.trim() === '';

const toLimit = (value, label) => {
  if (value === null || value === undefined || value === '') return null;
  const number = Number(value);
  if (!Number.isFinite(number)) throw badInput(`${label} must be a number`);
  return number;
};

const normalizeCharacteristic = (raw, index) => {
  if (!raw || isBlank(raw.name)) throw badInput(`Characteristic ${index + 1} needs a name`);
  const lsl = toLimit(raw.lsl, `${raw.name} lower limit`);
  const usl = toLimit(raw.usl, `${raw.name} upper limit`);
  if (lsl === null && usl === null) throw badInput(`${raw.name} needs at least one limit`);
  if (lsl !== null && usl !== null && lsl > usl) throw badInput(`${raw.name} lower limit is above its upper limit`);
  return { ...(raw.id ? { id: raw.id } : {}), name: raw.name.trim(), lsl, usl };
};

const normalizeBand = (raw, index) => {
  const lotMin = Number(raw?.lotMin);
  const lotMax = Number(raw?.lotMax);
  const sampleSize = Number(raw?.sampleSize);
  const acceptNumber = Number(raw?.acceptNumber);
  if (!Number.isInteger(lotMin) || lotMin < 1) throw badInput(`Sampling band ${index + 1}: lot minimum must be a whole number of 1 or more`);
  if (!Number.isInteger(lotMax) || lotMax < lotMin) throw badInput(`Sampling band ${index + 1}: lot maximum must be at least its minimum`);
  if (!Number.isInteger(sampleSize) || sampleSize < 1) throw badInput(`Sampling band ${index + 1}: sample size must be a whole number of 1 or more`);
  if (sampleSize > lotMin) throw badInput(`Sampling band ${index + 1}: sample size cannot exceed the smallest lot in its band`);
  if (!Number.isInteger(acceptNumber) || acceptNumber < 0 || acceptNumber >= sampleSize) {
    throw badInput(`Sampling band ${index + 1}: accept number must be from 0 up to one below the sample size`);
  }
  return { lotMin, lotMax, sampleSize, acceptNumber };
};

const assertNoOverlap = (bands) => {
  for (let index = 1; index < bands.length; index += 1) {
    if (bands[index].lotMin <= bands[index - 1].lotMax) {
      throw badInput(`Sampling bands overlap at lot sizes ${bands[index - 1].lotMin}-${bands[index].lotMin}`);
    }
  }
};

// A plan's optional stage: which point in the goods flow it inspects. null means unspecified (legacy plans).
const normalizeStage = (raw) => {
  if (raw === null || raw === undefined || raw === '') return null;
  if (!STAGES.includes(raw)) throw badInput(`Stage must be one of ${STAGES.join(', ')}`);
  return raw;
};

// A plan's optional product link. null means the plan is not tied to one item (legacy plans, or a generic plan).
const normalizeItemId = (raw) => (raw === null || raw === undefined || raw === '' ? null : raw);

// Returns a clean plan: trimmed name, every characteristic checked, sampling bands sorted and non-overlapping.
function validatePlan(input) {
  if (isBlank(input?.name)) throw badInput('Plan name is required');
  const characteristics = Array.isArray(input.characteristics) ? input.characteristics : [];
  if (characteristics.length === 0) throw badInput('Add at least one characteristic to inspect');
  const bands = Array.isArray(input.sampling) ? input.sampling : [];
  if (bands.length === 0) throw badInput('Add at least one sampling band');

  const sampling = bands.map(normalizeBand).sort((a, b) => a.lotMin - b.lotMin);
  assertNoOverlap(sampling);
  return {
    name: input.name.trim(),
    itemId: normalizeItemId(input.itemId),
    stage: normalizeStage(input.stage),
    characteristics: characteristics.map(normalizeCharacteristic),
    sampling,
  };
}

// The sampling band that covers a lot size, or null when no band does.
function findSamplingRule(sampling, lotSize) {
  return sampling.find((band) => lotSize >= band.lotMin && lotSize <= band.lotMax) || null;
}

const outsideLimits = (value, characteristic) => (
  (characteristic.lsl !== null && value < characteristic.lsl)
  || (characteristic.usl !== null && value > characteristic.usl)
);

// Decides one lot. Each sample must carry a measurement for every characteristic, keyed by characteristic id.
// A unit is defective when any measurement is outside its limits. The lot is accepted when defects <= accept number.
function decideLot({ sampling, characteristics, lotSize, samples }) {
  const rule = findSamplingRule(sampling, lotSize);
  if (!rule) throw badInput(`No sampling rule covers a lot of ${lotSize}`);
  if (!Array.isArray(samples) || samples.length !== rule.sampleSize) {
    throw badInput(`This lot needs expected ${rule.sampleSize} samples, got ${Array.isArray(samples) ? samples.length : 0}`);
  }

  const defectiveUnits = [];
  for (const sample of samples) {
    for (const characteristic of characteristics) {
      const raw = sample.measurements?.[characteristic.id];
      if (raw === undefined || raw === null || raw === '') {
        throw badInput(`Sample ${sample.unitNo} is missing a ${characteristic.name} measurement`);
      }
      const value = Number(raw);
      if (!Number.isFinite(value)) throw badInput(`Sample ${sample.unitNo} ${characteristic.name} must be a number`);
      if (outsideLimits(value, characteristic)) {
        defectiveUnits.push(sample.unitNo);
        break;
      }
    }
  }

  const defectCount = defectiveUnits.length;
  return {
    decision: defectCount <= rule.acceptNumber ? 'accept' : 'reject',
    sampleSize: rule.sampleSize,
    acceptNumber: rule.acceptNumber,
    defectCount,
    defectiveUnits,
  };
}

const requireNumbers = (values) => {
  if (!Array.isArray(values)) throw badInput('Measurements must be a list');
  if (values.length < 2) throw badInput('SPC needs at least 2 measurements');
  values.forEach((value) => {
    if (typeof value !== 'number' || !Number.isFinite(value)) throw badInput('Measurements must be finite numbers');
  });
};

const sampleStdDev = (values, mean) => {
  const squares = values.reduce((total, value) => total + (value - mean) ** 2, 0);
  return Math.sqrt(squares / (values.length - 1));
};

// Maximal runs of at least SPC_RUN_LENGTH consecutive points strictly on one side of the mean.
function findRunViolations(values, mean, runLength) {
  const violations = [];
  let runStart = 0;
  let runSide = null;

  const closeRun = (endIndex) => {
    if (runSide !== null && endIndex - runStart + 1 >= runLength) {
      violations.push({ startIndex: runStart, endIndex, side: runSide });
    }
  };

  values.forEach((value, index) => {
    const side = value > mean ? 'above' : value < mean ? 'below' : null;
    if (side !== runSide) {
      closeRun(index - 1);
      runStart = index;
      runSide = side;
    }
  });
  closeRun(values.length - 1);
  return violations;
}

// Control chart for one characteristic, values in the order they were measured.
// Limits sit at the mean plus or minus 3 sample standard deviations (n - 1).
function evaluateSpc(values) {
  requireNumbers(values);

  const mean = values.reduce((total, value) => total + value, 0) / values.length;
  const stdDev = sampleStdDev(values, mean);
  const ucl = mean + SPC_SIGMA * stdDev;
  const lcl = mean - SPC_SIGMA * stdDev;

  const outOfControlIndexes = values.reduce((found, value, index) => (
    value > ucl || value < lcl ? [...found, index] : found
  ), []);
  const runViolations = findRunViolations(values, mean, SPC_RUN_LENGTH);

  const flagged = new Set(outOfControlIndexes);
  runViolations.forEach(({ startIndex, endIndex }) => {
    for (let index = startIndex; index <= endIndex; index += 1) flagged.add(index);
  });

  return {
    count: values.length,
    mean,
    stdDev,
    ucl,
    lcl,
    outOfControlIndexes,
    runViolations,
    flagged: [...flagged].sort((a, b) => a - b),
  };
}

module.exports = {
  validatePlan,
  findSamplingRule,
  decideLot,
  evaluateSpc,
  STAGES,
  SPC_SIGMA,
  SPC_RUN_LENGTH,
};
