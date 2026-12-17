// Equity grant vesting math: cliff-then-linear, vested as of any date, with forfeiture when a
// grant is cancelled (early termination). Mirrors comp.vested_units / comp.months_between
// (migration 6363) so the numbers this service shows match what the database computes inside
// comp.save_grant / comp.cancel_grant. Also supports a vesting frequency (monthly, quarterly,
// annual) that the stored schedule does not persist yet -- every live grant vests monthly, so
// the default here matches the database exactly; frequency is kept as a tested, ready-to-wire
// capability for when a vesting_frequency column is added. Pure functions, no database access.

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const FREQUENCIES = { monthly: 1, quarterly: 3, annual: 12 };

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

// Parses a 'YYYY-MM-DD' string into a UTC date, so day-of-month math never drifts with the
// server's local time zone.
const parseDate = (value, label) => {
  if (typeof value !== 'string' || !DATE.test(value)) throw badRequest(`${label} must be a date (YYYY-MM-DD)`);
  const date = new Date(`${value}T00:00:00Z`);
  if (Number.isNaN(date.getTime())) throw badRequest(`${label} must be a date (YYYY-MM-DD)`);
  return date;
};

const toDateStr = (date) => date.toISOString().slice(0, 10);

// Whole months elapsed from `from` to `to`, floored, never negative -- a month only counts
// once its day-of-month has been reached, matching comp.months_between exactly.
const monthsBetween = (from, to) => {
  if (to < from) return 0;
  let months = (to.getUTCFullYear() - from.getUTCFullYear()) * 12 + (to.getUTCMonth() - from.getUTCMonth());
  if (to.getUTCDate() < from.getUTCDate()) months -= 1;
  return Math.max(0, months);
};

const addMonths = (date, months) => new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + months, date.getUTCDate()));

const frequencyStep = (frequency) => {
  const step = FREQUENCIES[frequency || 'monthly'];
  if (!step) throw badRequest(`Vesting frequency must be ${Object.keys(FREQUENCIES).join(', ')}`);
  return step;
};

// Units vested as of `asOf` under a cliff-then-linear schedule: nothing before the cliff,
// everything at or past the full term, and a straight line between the two -- stepped to the
// vesting frequency (monthly by default, which is the only case the database persists today)
// and floored to whole units.
const vestedUnits = ({ units, vestingStart, cliffMonths, vestingMonths, frequency = 'monthly' }, asOf) => {
  if (!(Number(units) >= 0)) throw badRequest('Units must be zero or more');
  if (!(Number.isInteger(cliffMonths) && cliffMonths >= 0)) throw badRequest('Cliff months must be a whole number of zero or more');
  if (!(Number.isInteger(vestingMonths) && vestingMonths > 0 && vestingMonths >= cliffMonths)) {
    throw badRequest('Vesting months must be a positive whole number and at least the cliff');
  }
  const step = frequencyStep(frequency);
  const elapsed = monthsBetween(vestingStart, asOf);
  if (elapsed < cliffMonths) return 0;
  if (elapsed >= vestingMonths) return units;
  const stepped = Math.floor(elapsed / step) * step;
  return Math.floor((units * stepped) / vestingMonths);
};

// The date vesting effectively stops: the earlier of the cancellation date and `asOf`. A grant
// that is still active is unaffected -- it keeps vesting right up to `asOf`.
const effectiveAsOf = (grant, asOf) => {
  if (grant.status === 'cancelled' && grant.cancelledOn) {
    return grant.cancelledOn < asOf ? grant.cancelledOn : asOf;
  }
  return asOf;
};

// Vested/unvested/forfeited units for a grant as of a date. Forfeiture: once a grant is
// cancelled, whatever had not vested by the cancellation date is forfeited for good -- it never
// resumes vesting, however much later `asOf` is asked about.
const grantVesting = (grant, asOf) => {
  const effective = effectiveAsOf(grant, asOf);
  const vested = vestedUnits(grant, effective);
  const unvested = grant.units - vested;
  return {
    vested,
    unvested,
    forfeited: grant.status === 'cancelled' ? unvested : 0,
    fullyVestedOn: addMonths(grant.vestingStart, grant.vestingMonths)
  };
};

// Per-unit value today: options are worth the spread over the strike price (never negative, so
// an underwater option is worth zero, not a negative number); RSUs and plain shares are worth
// the share price. Null when there is no share price on file -- "we don't know" is not zero.
const perUnitValue = (grant, sharePrice) => {
  if (sharePrice === null || sharePrice === undefined) return null;
  if (grant.kind === 'options') return Math.max(sharePrice - (grant.strikePrice || 0), 0);
  return sharePrice;
};

module.exports = {
  FREQUENCIES,
  parseDate,
  toDateStr,
  monthsBetween,
  addMonths,
  vestedUnits,
  grantVesting,
  perUnitValue
};
