// Straight-line deferred revenue: a contract's value is spread evenly over its months and earned
// each month. All maths is done in whole cents so nothing drifts. Each period gets the same amount
// rounded down to the cent, and the leftover cents go to the last period, so the lines always add
// up to the contract value exactly. Pure functions only; the route file talks to the database.

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const MAX_PERIODS = 600;
const CENTS = 100;

class ScheduleInputError extends Error {
  constructor(message) {
    super(message);
    this.name = 'ScheduleInputError';
  }
}

// Converts a money amount to whole cents, refusing anything that is not a whole number of cents
const toCents = (value, label) => {
  if (typeof value !== 'number' || !Number.isFinite(value)) {
    throw new ScheduleInputError(`${label} must be a number`);
  }
  const cents = Math.round(value * CENTS);
  if (Math.abs(value * CENTS - cents) > 1e-6) {
    throw new ScheduleInputError(`${label} can have at most two decimal places`);
  }
  return cents;
};

const fromCents = (cents) => cents / CENTS;

// First day of the month a YYYY-MM-DD date falls in, as YYYY-MM-DD
const firstOfMonth = (value) => {
  if (typeof value !== 'string' || !DATE.test(value)) {
    throw new ScheduleInputError('Start month must be a date in YYYY-MM-DD form');
  }
  const [year, month, day] = value.split('-').map(Number);
  const probe = new Date(Date.UTC(year, month - 1, day));
  const isReal = probe.getUTCFullYear() === year && probe.getUTCMonth() === month - 1 && probe.getUTCDate() === day;
  if (!isReal) {
    throw new ScheduleInputError('Start month must be a real date');
  }
  return `${value.slice(0, 7)}-01`;
};

// The first-of-month date n months after a first-of-month date
const addMonths = (firstOfMonthDate, months) => {
  const year = Number(firstOfMonthDate.slice(0, 4));
  const monthIndex = Number(firstOfMonthDate.slice(5, 7)) - 1 + months;
  const newYear = year + Math.floor(monthIndex / 12);
  const newMonth = (monthIndex % 12) + 1;
  return `${String(newYear).padStart(4, '0')}-${String(newMonth).padStart(2, '0')}-01`;
};

const validatePeriods = (periods) => {
  if (!Number.isInteger(periods) || periods < 1 || periods > MAX_PERIODS) {
    throw new ScheduleInputError(`Number of months must be a whole number from 1 to ${MAX_PERIODS}`);
  }
};

// Builds the schedule. Returns the lines in period order, each with its cumulative recognised
// amount and the balance still deferred after that period.
const buildStraightLineSchedule = ({ contractValue, startMonth, periods }) => {
  const totalCents = toCents(contractValue, 'Contract value');
  if (totalCents <= 0) {
    throw new ScheduleInputError('Contract value must be above zero');
  }
  validatePeriods(periods);
  if (totalCents < periods) {
    throw new ScheduleInputError('Contract value is too small to give every month at least one cent');
  }

  const start = firstOfMonth(startMonth);
  const evenCents = Math.floor(totalCents / periods);
  const remainderCents = totalCents - evenCents * periods;

  const lines = [];
  let cumulativeCents = 0;
  for (let index = 0; index < periods; index += 1) {
    const isLast = index === periods - 1;
    const recognisedCents = isLast ? evenCents + remainderCents : evenCents;
    cumulativeCents += recognisedCents;
    lines.push({
      period_index: index + 1,
      period: addMonths(start, index),
      recognised: fromCents(recognisedCents),
      cumulative: fromCents(cumulativeCents),
      deferred: fromCents(totalCents - cumulativeCents)
    });
  }
  return { contract_value: fromCents(totalCents), start_month: start, periods, lines };
};

// Checks stored lines against the contract value: each line's cumulative amount must be the running
// total of its recognised amounts, cumulative plus deferred must equal the contract value on every
// line, and the recognised amounts must add up to the whole value (nothing left deferred at the end).
const checkSchedule = (lines, contractValue) => {
  const totalCents = toCents(contractValue, 'Contract value');
  let runningCents = 0;
  let consistent = true;

  for (const line of lines) {
    runningCents += toCents(line.recognised, 'Recognised amount');
    const cumulativeCents = toCents(line.cumulative, 'Cumulative amount');
    const deferredCents = toCents(line.deferred, 'Deferred amount');
    if (cumulativeCents !== runningCents || cumulativeCents + deferredCents !== totalCents) {
      consistent = false;
    }
  }

  const deferredCents = totalCents - runningCents;
  return {
    ok: consistent && deferredCents === 0,
    contract_value: fromCents(totalCents),
    recognised: fromCents(runningCents),
    deferred: fromCents(deferredCents)
  };
};

// Recognised to date and still deferred, as at a date. Only whole months count: a period is
// earned once its first day is on or before the as-of date.
const balanceAsOf = (lines, contractValue, asOf) => {
  if (typeof asOf !== 'string' || !DATE.test(asOf)) {
    throw new ScheduleInputError('As-of date must be in YYYY-MM-DD form');
  }
  const asOfMonth = firstOfMonth(asOf);
  const totalCents = toCents(contractValue, 'Contract value');
  const earnedCents = lines
    .filter((line) => line.period <= asOfMonth)
    .reduce((sum, line) => sum + toCents(line.recognised, 'Recognised amount'), 0);
  const deferredCents = totalCents - earnedCents;
  const scheduleIsSound = checkSchedule(lines, contractValue).ok;

  return {
    as_of: asOf,
    ok: scheduleIsSound && earnedCents >= 0 && deferredCents >= 0,
    recognised: fromCents(earnedCents),
    deferred: fromCents(deferredCents)
  };
};

module.exports = {
  buildStraightLineSchedule,
  checkSchedule,
  balanceAsOf,
  ScheduleInputError,
  MAX_PERIODS
};
