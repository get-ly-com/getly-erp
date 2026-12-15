// Usage-based billing, graduated and volume tiers, and mid-cycle proration.
// Pure functions only: no database, no network. Money is returned in currency units rounded to cents.
// Proration works in whole cents so the credit and the charge reconcile exactly.

const DAY_MS = 86400000;
const USAGE_MODES = ['flat', 'graduated', 'volume'];
const DATE_PATTERN = /^\d{4}-\d{2}-\d{2}$/;

class CalcError extends Error {
  constructor(message) {
    super(message);
    this.status = 400;
  }
}

// Rounds to a whole number of cents, tolerating binary float noise (e.g. 1.005 * 100)
const toCents = (value) => Math.round(Number((value * 100).toPrecision(12)));
const roundMoney = (value) => toCents(value) / 100;

const NUMERIC_TEXT = /^\s*[+-]?(\d+\.?\d*|\.\d+)\s*$/;

// Accepts a finite number or a numeric string. Booleans, blanks, arrays and objects are NaN.
const finiteNumber = (value) => {
  if (typeof value === 'number') return value;
  if (typeof value === 'string' && NUMERIC_TEXT.test(value)) return Number(value);
  return Number.NaN;
};

const checkQuantity = (quantity) => {
  const units = finiteNumber(quantity);
  if (!Number.isFinite(units) || units < 0) throw new CalcError('Usage quantity must be a number that is not negative');
  return units;
};

const checkPrice = (price, label = 'Unit price') => {
  const amount = finiteNumber(price);
  if (!Number.isFinite(amount) || amount < 0) throw new CalcError(`${label} must be a number that is not negative`);
  return amount;
};

// Sorts the tiers and checks they form bands: the first starts at 0 and each start is strictly higher than the last
function normalizeTiers(tiers) {
  if (!Array.isArray(tiers) || tiers.length === 0) throw new CalcError('Tiers need at least one tier');
  const bands = tiers
    .map((tier) => ({ from: finiteNumber(tier?.from_quantity), price: checkPrice(tier?.unit_price, 'Tier price') }))
    .map((band) => {
      if (!Number.isFinite(band.from) || band.from < 0) throw new CalcError('Tier start quantity must be a number that is not negative');
      return band;
    })
    .sort((a, b) => a.from - b.from);
  if (bands[0].from !== 0) throw new CalcError('The first tier must start at 0');
  bands.forEach((band, index) => {
    if (index > 0 && band.from <= bands[index - 1].from) throw new CalcError('Tier start quantities must be strictly ascending');
  });
  return bands;
}

function validateTiers(tiers) {
  normalizeTiers(tiers);
  return true;
}

// Each band of units is charged at its own price. A quantity exactly on a boundary stops in the band below.
function graduatedAmount(quantity, tiers) {
  const units = checkQuantity(quantity);
  const bands = normalizeTiers(tiers);
  let total = 0;
  bands.forEach((band, index) => {
    const ceiling = index + 1 < bands.length ? bands[index + 1].from : Infinity;
    const inBand = Math.min(units, ceiling) - band.from;
    if (inBand > 0) total += inBand * band.price;
  });
  return roundMoney(total);
}

// The whole quantity takes the price of the last tier it reaches. Reaching a boundary moves every unit to the new price.
function volumeAmount(quantity, tiers) {
  const units = checkQuantity(quantity);
  const bands = normalizeTiers(tiers);
  const reached = bands.filter((band) => units >= band.from);
  return roundMoney(units * reached[reached.length - 1].price);
}

function usageCharge({ quantity, flatPrice, tiers, mode }) {
  const chosen = mode ?? 'graduated';
  if (!USAGE_MODES.includes(chosen)) throw new CalcError(`Pricing mode must be one of ${USAGE_MODES.join(', ')}`);
  const units = checkQuantity(quantity);
  if (chosen === 'flat' || !Array.isArray(tiers) || tiers.length === 0) {
    const price = checkPrice(flatPrice);
    return { mode: 'flat', quantity: units, amount: roundMoney(units * price) };
  }
  const amount = chosen === 'volume' ? volumeAmount(units, tiers) : graduatedAmount(units, tiers);
  return { mode: chosen, quantity: units, amount };
}

function parseDay(value, label) {
  if (typeof value !== 'string' || !DATE_PATTERN.test(value)) throw new CalcError(`${label} must be a date as YYYY-MM-DD`);
  const ms = Date.parse(`${value}T00:00:00Z`);
  if (!Number.isFinite(ms) || new Date(ms).toISOString().slice(0, 10) !== value) throw new CalcError(`${label} must be a real date`);
  return ms;
}

// Sum of usage recorded in [periodStart, periodEnd): the start is included, the end is not
function periodQuantity(records, periodStart, periodEnd) {
  const start = parseDay(periodStart, 'Period start');
  const end = parseDay(periodEnd, 'Period end');
  if (end <= start) throw new CalcError('The period must end after it starts');
  const total = (records || []).reduce((sum, record) => {
    const at = Date.parse(record?.recorded_at);
    if (!Number.isFinite(at)) throw new CalcError('Each usage record needs a recorded_at time');
    if (at < start || at >= end) return sum;
    return sum + checkQuantity(record.quantity);
  }, 0);
  return Math.round(total * 1000) / 1000;
}

function periodUsageCharge({ records, periodStart, periodEnd, flatPrice, tiers, mode }) {
  const quantity = periodQuantity(records, periodStart, periodEnd);
  const { amount } = usageCharge({ quantity, flatPrice, tiers, mode });
  return { quantity, amount: roundMoney(amount) };
}

// Mid-cycle plan change. The unused days of the period are re-priced: the old plan's value of those days
// is credited, and the new plan is charged for them. usedOld is the part of the old plan already earned.
// Invariants: usedOld + credit = old full charge; periodTotal = usedOld + charge. With no price change, net is 0.
function prorate({ periodStart, periodEnd, changeDate, oldAmount, newAmount }) {
  const start = parseDay(periodStart, 'Period start');
  const end = parseDay(periodEnd, 'Period end');
  if (end <= start) throw new CalcError('The period must end after it starts');
  const change = parseDay(changeDate, 'Change date');
  if (change < start || change >= end) throw new CalcError('The change date must fall inside the period');
  const oldCents = toCents(checkPrice(oldAmount, 'Old amount'));
  const newCents = toCents(checkPrice(newAmount, 'New amount'));

  const cycleDays = Math.round((end - start) / DAY_MS);
  const usedDays = Math.round((change - start) / DAY_MS);
  const remainingDays = cycleDays - usedDays;
  const creditCents = Math.round((oldCents * remainingDays) / cycleDays);
  const chargeCents = Math.round((newCents * remainingDays) / cycleDays);
  const usedOldCents = oldCents - creditCents;

  return {
    cycleDays,
    usedDays,
    remainingDays,
    usedOld: usedOldCents / 100,
    credit: creditCents / 100,
    charge: chargeCents / 100,
    net: (chargeCents - creditCents) / 100,
    periodTotal: (usedOldCents + chargeCents) / 100
  };
}

module.exports = {
  CalcError,
  validateTiers,
  graduatedAmount,
  volumeAmount,
  usageCharge,
  periodQuantity,
  periodUsageCharge,
  prorate
};
