// Retention risk score: deterministic rules, no AI/ML. Pure functions, no I/O. Same input, same output.
//
// An employee here is { id, start_date (YYYY-MM-DD), annual (yearly pay or null), currency, band
// ({ min, mid, max, currency } or null), ratings (most-recent-first array of { rating, submitted_at },
// up to 2 completed appraisal cycles), last_move_date (YYYY-MM-DD or null, any internal move),
// open_grievance (boolean) }.
//
// Each factor is scored 0-100 (0 = no sign of risk, 100 = strongest sign) and carries its own weight,
// so the combined score is a transparent weighted average, not a black box. A factor with nothing to
// go on (no appraisal history, no pay data, ...) is marked insufficient_data and drops out of both the
// numerator and the denominator, so it neither inflates nor deflates the score — it is just not counted.

const MAX_AMOUNT = 1e10;
const CURRENCY = /^[A-Z]{3}$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const DAYS_PER_MONTH = 30.4368; // average Gregorian month, good enough for a risk bucket
const STAGNATION_MONTHS = 36; // same 3-year mark hr.mobility_overview already uses for "no internal move"

const FACTORS = ['tenure', 'rating_trend', 'pay_band', 'stagnation', 'manager_flag'];
const WEIGHTS = Object.freeze({ tenure: 25, rating_trend: 25, pay_band: 20, stagnation: 20, manager_flag: 10 });
const BANDS = Object.freeze([
  { max: 34, level: 'low' },
  { max: 64, level: 'medium' },
  { max: 101, level: 'high' }
]);

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const round = (value, places = 1) => {
  const factor = 10 ** places;
  return Math.round((value + Number.EPSILON) * factor) / factor;
};

const clamp = (value, min, max) => Math.min(max, Math.max(min, value));

const parseDate = (value) => {
  if (typeof value !== 'string' || !DATE.test(value)) return null;
  const parsed = new Date(`${value}T00:00:00Z`);
  return Number.isNaN(parsed.getTime()) ? null : parsed;
};

const monthsBetween = (from, to) => (to.getTime() - from.getTime()) / 86400000 / DAYS_PER_MONTH;

// ------------------------------------------------------------------ normalizing

const normalizeBand = (raw, currency, id) => {
  if (raw === null || raw === undefined) return null;
  const min = Number(raw.min);
  const mid = Number(raw.mid);
  const max = Number(raw.max);
  if (![min, mid, max].every(Number.isFinite) || min < 0 || !(min <= mid && mid <= max && max > 0)) {
    throw badRequest(`The pay band for ${id} needs minimum ≤ midpoint ≤ maximum`);
  }
  const bandCurrency = String(raw.currency || currency).toUpperCase();
  if (currency && bandCurrency !== currency) {
    throw badRequest(`The pay band for ${id} is in ${bandCurrency} but pay is in ${currency}. Mixed currencies are not compared.`);
  }
  return { min, mid, max, currency: bandCurrency };
};

const normalizeRatings = (raw, id) => {
  if (raw === null || raw === undefined) return [];
  if (!Array.isArray(raw)) throw badRequest(`Ratings for ${id} must be a list`);
  return raw.slice(0, 2).map((entry) => {
    const rating = Number(entry?.rating);
    if (!Number.isInteger(rating) || rating < 1 || rating > 5) throw badRequest(`Ratings go from 1 to 5 for ${id}`);
    const submittedAt = entry?.submitted_at ?? null;
    return { rating, submitted_at: submittedAt };
  });
};

// Validates and copies. One employee at a time, so a bad record never spoils the batch for anyone else.
function normalizeEmployee(raw, asOf = new Date()) {
  const id = String(raw?.id ?? '');
  if (!id) throw badRequest('Every employee needs an id');
  const startDate = parseDate(raw.start_date);
  if (!startDate) throw badRequest(`Enter a valid start date for ${id}`);
  if (startDate.getTime() > asOf.getTime()) throw badRequest(`${id} has not started yet`);

  const currency = raw.currency ? String(raw.currency).toUpperCase() : null;
  if (currency && !CURRENCY.test(currency)) throw badRequest(`Enter a 3-letter currency for ${id}`);
  const annual = raw.annual === null || raw.annual === undefined ? null : Number(raw.annual);
  if (annual !== null && (!Number.isFinite(annual) || annual <= 0 || annual >= MAX_AMOUNT)) {
    throw badRequest(`Enter a valid salary for ${id}`);
  }

  const lastMoveDate = raw.last_move_date ? parseDate(raw.last_move_date) : null;
  if (raw.last_move_date && !lastMoveDate) throw badRequest(`Enter a valid last move date for ${id}`);

  return {
    id,
    name: raw.name === null || raw.name === undefined ? null : String(raw.name).slice(0, 200),
    job_title: raw.job_title === null || raw.job_title === undefined ? null : String(raw.job_title).slice(0, 100),
    start_date: raw.start_date,
    currency,
    annual: annual === null ? null : round(annual, 2),
    band: normalizeBand(raw.band, currency, id),
    ratings: normalizeRatings(raw.ratings, id),
    last_move_date: raw.last_move_date || null,
    open_grievance: Boolean(raw.open_grievance)
  };
}

function normalizeEmployees(list, asOf = new Date()) {
  if (!Array.isArray(list) || list.length === 0) throw badRequest('Nobody is set up yet, so there is nothing to score');
  const seen = new Set();
  return list.map((raw) => {
    const employee = normalizeEmployee(raw, asOf);
    if (seen.has(employee.id)) throw badRequest(`Employee ${employee.id} is listed twice`);
    seen.add(employee.id);
    return employee;
  });
}

// ------------------------------------------------------------------ per-factor scoring

// Classic attrition curve: new hires still settling in, then a peak around the 1-2 year mark
// (the "one-year itch"), easing off as tenure grows.
function tenureFactor(employee, asOf) {
  const months = monthsBetween(parseDate(employee.start_date), asOf);
  let score;
  let reason;
  if (months < 6) {
    score = 50;
    reason = 'In the first 6 months, while new hires are still deciding if the role is right for them.';
  } else if (months < 12) {
    score = 65;
    reason = 'Approaching the one-year mark, a common point to reconsider.';
  } else if (months < 24) {
    score = 85;
    reason = 'In the 1-2 year window, historically the highest-risk period for voluntary leaving.';
  } else if (months < 48) {
    score = 55;
    reason = 'Past the 2-year mark; risk is easing but still above long-tenure levels.';
  } else if (months < 84) {
    score = 35;
    reason = '4-7 years in; tenure is becoming a retention factor in itself.';
  } else {
    score = 20;
    reason = 'Long-tenured (7+ years); historically the most stable group.';
  }
  return {
    key: 'tenure',
    label: 'Tenure stage',
    weight: WEIGHTS.tenure,
    insufficient_data: false,
    score,
    triggered: score >= 50,
    detail: { months_employed: round(months, 1), reason }
  };
}

// Declining manager ratings across the last two completed cycles, or a low rating with nothing to compare.
function ratingTrendFactor(employee) {
  const ratings = employee.ratings;
  if (ratings.length === 0) {
    return {
      key: 'rating_trend', label: 'Performance rating trend', weight: WEIGHTS.rating_trend,
      insufficient_data: true, score: 0, triggered: false,
      detail: { reason: 'No completed appraisal on record yet.' }
    };
  }
  if (ratings.length === 1) {
    const [latest] = ratings;
    const score = latest.rating <= 2 ? 40 : 0;
    return {
      key: 'rating_trend', label: 'Performance rating trend', weight: WEIGHTS.rating_trend,
      insufficient_data: true, score, triggered: score > 0,
      detail: {
        latest_rating: latest.rating,
        reason: score > 0
          ? 'Only one rating on record, and it is low, but there is no second cycle yet to confirm a trend.'
          : 'Only one completed appraisal cycle on record; a trend needs at least two.'
      }
    };
  }
  const [latest, previous] = ratings;
  const delta = latest.rating - previous.rating;
  let score = 0;
  let reason = 'Rating is steady or improving across the last two cycles.';
  if (delta < 0) {
    score = clamp(Math.abs(delta) * 30 + (latest.rating <= 2 ? 20 : 0), 0, 100);
    reason = `Manager rating dropped from ${previous.rating} to ${latest.rating} across the last two cycles.`;
  } else if (latest.rating <= 2) {
    score = 30;
    reason = `Rating held at a low ${latest.rating}, with no improvement across the last two cycles.`;
  }
  return {
    key: 'rating_trend', label: 'Performance rating trend', weight: WEIGHTS.rating_trend,
    insufficient_data: false, score: round(score), triggered: score > 0,
    detail: { latest_rating: latest.rating, previous_rating: previous.rating, delta, reason }
  };
}

// Pay below the band midpoint, or below the band minimum outright.
function payBandFactor(employee) {
  if (employee.annual === null || !employee.band) {
    return {
      key: 'pay_band', label: 'Pay vs. band', weight: WEIGHTS.pay_band,
      insufficient_data: true, score: 0, triggered: false,
      detail: { reason: employee.annual === null ? 'No pay on record.' : 'Not on a grade with a published band.' }
    };
  }
  const compaRatio = round(employee.annual / employee.band.mid, 3);
  let score = 0;
  let reason = 'Paid at or above the band midpoint.';
  if (employee.annual < employee.band.min) {
    score = 80;
    reason = 'Paid below the band minimum, a known driver of dissatisfaction and attrition.';
  } else if (compaRatio < 1) {
    score = clamp(round((1 - compaRatio) * 150), 0, 60);
    reason = `Paid below the band midpoint (compa-ratio ${compaRatio}).`;
  }
  return {
    key: 'pay_band', label: 'Pay vs. band', weight: WEIGHTS.pay_band,
    insufficient_data: false, score, triggered: score > 0,
    detail: { compa_ratio: compaRatio, reason }
  };
}

// Time since the last internal move (promotion, transfer, secondment, ...), or since joining if there
// has never been one. Mirrors the 3-year "no_move" mark hr.mobility_overview already flags.
function stagnationFactor(employee, asOf) {
  const start = parseDate(employee.start_date);
  const lastMove = employee.last_move_date ? parseDate(employee.last_move_date) : null;
  const since = lastMove && lastMove.getTime() > start.getTime() ? lastMove : start;
  const monthsStagnant = monthsBetween(since, asOf);
  if (monthsStagnant < STAGNATION_MONTHS) {
    return {
      key: 'stagnation', label: 'Time since last internal move', weight: WEIGHTS.stagnation,
      insufficient_data: false, score: 0, triggered: false,
      detail: {
        months_since_move: round(monthsStagnant, 1),
        had_move: Boolean(lastMove),
        reason: lastMove ? 'Had an internal move within the last 3 years.' : 'Under 3 years with the company.'
      }
    };
  }
  const score = clamp(round(40 + (monthsStagnant - STAGNATION_MONTHS) * 1.5), 0, 90);
  return {
    key: 'stagnation', label: 'Time since last internal move', weight: WEIGHTS.stagnation,
    insufficient_data: false, score, triggered: true,
    detail: {
      months_since_move: round(monthsStagnant, 1),
      had_move: Boolean(lastMove),
      reason: lastMove
        ? 'Over 3 years since the last promotion, transfer or other internal move.'
        : 'Over 3 years with the company with no internal move on record.'
    }
  };
}

// Proxy signal only: no dedicated "manager flagged this person" field exists yet, so an open,
// self-raised grievance case is used as the closest evidence of friction. Off (0) when there is none.
function managerFlagFactor(employee) {
  const score = employee.open_grievance ? 60 : 0;
  return {
    key: 'manager_flag', label: 'Open grievance (proxy for manager/HR-visible friction)', weight: WEIGHTS.manager_flag,
    insufficient_data: false, score, triggered: score > 0,
    detail: {
      open_grievance: employee.open_grievance,
      reason: employee.open_grievance
        ? 'Has an open, self-raised grievance case.'
        : 'No open self-raised grievance case on record.'
    }
  };
}

const levelOf = (score) => BANDS.find((band) => score < band.max).level;

// The full score for one employee: every factor shown with its own weight and reasoning, plus the
// combined, weighted figure. Factors with insufficient_data drop out of the weighting entirely.
function scoreEmployee(employee, asOf = new Date()) {
  const factors = [
    tenureFactor(employee, asOf),
    ratingTrendFactor(employee),
    payBandFactor(employee),
    stagnationFactor(employee, asOf),
    managerFlagFactor(employee)
  ];
  const usable = factors.filter((factor) => !factor.insufficient_data);
  const totalWeight = usable.reduce((sum, factor) => sum + factor.weight, 0);
  const score = totalWeight > 0
    ? round(usable.reduce((sum, factor) => sum + factor.score * factor.weight, 0) / totalWeight)
    : null;
  return {
    id: employee.id,
    name: employee.name,
    job_title: employee.job_title,
    score,
    level: score === null ? 'insufficient_data' : levelOf(score),
    factors,
    triggered: factors.filter((factor) => factor.triggered).map((factor) => factor.key)
  };
}

// Every current employee, ranked highest risk first. Employees with no usable factor at all come last.
function scoreEmployees(employees, asOf = new Date()) {
  const rows = employees.map((employee) => scoreEmployee(employee, asOf));
  const ranked = [...rows].sort((a, b) => {
    if (a.score === null && b.score === null) return 0;
    if (a.score === null) return 1;
    if (b.score === null) return -1;
    return b.score - a.score;
  });
  const scored = ranked.filter((row) => row.score !== null);
  return {
    headcount: rows.length,
    scored: scored.length,
    high: scored.filter((row) => row.level === 'high').length,
    medium: scored.filter((row) => row.level === 'medium').length,
    low: scored.filter((row) => row.level === 'low').length,
    average_score: scored.length ? round(scored.reduce((sum, row) => sum + row.score, 0) / scored.length) : null,
    employees: ranked
  };
}

module.exports = {
  FACTORS,
  WEIGHTS,
  STAGNATION_MONTHS,
  normalizeEmployee,
  normalizeEmployees,
  scoreEmployee,
  scoreEmployees
};
