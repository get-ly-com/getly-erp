// Pay equity audit and raise-budget scenarios. Pure functions, no I/O, no AI. Same input, same output.
//
// An employee here is { id, salary (yearly), currency, group (comparable-role key), attribute (e.g. gender, or null),
// band ({ min, mid, max, currency } or null), rating (1-5 or null) }.
//
// Gaps are always "how much less this category is paid than the reference category", as a % of the reference:
// positive means paid less, negative means paid more.
//   raw gap       every employee of the category against every employee of the reference, whatever their role
//   adjusted gap  like for like: the gap inside each comparable group, weighted by how many of the category are in it
// Privacy: groups and category cells under MIN_GROUP_SIZE are not reported. Inside a group, when exactly one cell is
// hidden the next smallest is hidden too, because the group mean would otherwise give it away. The adjusted gap only
// uses cells that are shown.

const MIN_GROUP_SIZE = 5;
const MAX_GROUP_SIZE_SETTING = 50;
const DEFAULT_OUTLIER_PCT = 10;
const MAX_RAISE_PCT = 100;
const MAX_AMOUNT = 1e10;
const CURRENCY = /^[A-Z]{3}$/;
const METHODS = ['fixed_pct', 'merit_matrix', 'close_gap_first'];
const REMAINDER_RULES = ['pro_rata', 'merit_matrix', 'none'];
const DEFAULT_RATING = 3;

// Same targets as comp.default_matrix (migration 082): rating 1-5 by compa zone 1-4
const DEFAULT_MATRIX = Object.freeze({
  1: Object.freeze([0, 0, 0, 0]),
  2: Object.freeze([2, 1.5, 1, 0]),
  3: Object.freeze([4, 3, 2.5, 1.5]),
  4: Object.freeze([6, 5, 4, 2.5]),
  5: Object.freeze([8, 7, 5.5, 3.5])
});

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const round = (value, places = 2) => {
  const factor = 10 ** places;
  return Math.round((value + Number.EPSILON) * factor) / factor;
};

const toCents = (value) => Math.round(value * 100);
const fromCents = (cents) => cents / 100;

const sum = (values) => values.reduce((total, value) => total + value, 0);
const mean = (values) => (values.length ? sum(values) / values.length : null);

const median = (values) => {
  if (!values.length) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
};

const byId = (a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);
const byText = (a, b) => (a < b ? -1 : a > b ? 1 : 0);

const gapPct = (reference, value) => (reference > 0 && value !== null ? round(((reference - value) / reference) * 100) : null);

const groupBy = (items, keyOf) => {
  const groups = new Map();
  for (const item of items) {
    const key = keyOf(item);
    groups.set(key, [...(groups.get(key) || []), item]);
  }
  return groups;
};

const finiteNumber = (value) => (value === '' || value === null || value === undefined ? NaN : Number(value));

const normalizeBand = (raw, currency, id) => {
  if (raw === null || raw === undefined) return null;
  const min = finiteNumber(raw.min);
  const mid = finiteNumber(raw.mid);
  const max = finiteNumber(raw.max);
  if (![min, mid, max].every(Number.isFinite) || min < 0 || !(min <= mid && mid <= max && max > 0)) {
    throw badRequest(`The pay band for ${id} needs minimum ≤ midpoint ≤ maximum`);
  }
  const bandCurrency = String(raw.currency || currency).toUpperCase();
  if (bandCurrency !== currency) {
    throw badRequest(`The pay band for ${id} is in ${bandCurrency} but pay is in ${currency}. Mixed currencies are not compared.`);
  }
  return { min, mid, max, currency: bandCurrency };
};

const normalizeRating = (value) => {
  if (value === null || value === undefined || value === '') return null;
  const rating = Number(value);
  if (!Number.isInteger(rating) || rating < 1 || rating > 5) throw badRequest('Ratings go from 1 to 5');
  return rating;
};

// Validates and copies. Every employee must be paid in the same currency as the others and as their band.
function normalizeEmployees(list) {
  if (!Array.isArray(list) || list.length === 0) throw badRequest('Nobody has pay set yet, so there is nothing to check');
  const seen = new Set();
  const employees = list.map((raw) => {
    const id = String(raw?.id ?? '');
    if (!id) throw badRequest('Every employee needs an id');
    if (seen.has(id)) throw badRequest(`Employee ${id} is listed twice`);
    seen.add(id);
    const salary = finiteNumber(raw.salary);
    if (!Number.isFinite(salary) || salary <= 0 || salary >= MAX_AMOUNT) throw badRequest(`Enter a valid salary for ${id}`);
    const currency = String(raw.currency || '').toUpperCase();
    if (!CURRENCY.test(currency)) throw badRequest(`Enter a 3-letter currency for ${id}`);
    const attribute = raw.attribute === null || raw.attribute === undefined || String(raw.attribute).trim() === ''
      ? null
      : String(raw.attribute).trim().slice(0, 60);
    return {
      id,
      salary: round(salary),
      currency,
      group: raw.group === null || raw.group === undefined || String(raw.group).trim() === '' ? 'unassigned' : String(raw.group).trim(),
      attribute,
      band: normalizeBand(raw.band, currency, id),
      rating: normalizeRating(raw.rating)
    };
  });
  const currencies = [...new Set(employees.map((row) => row.currency))];
  if (currencies.length > 1) throw badRequest(`Pay is in more than one currency (${currencies.sort().join(', ')}). Mixed currencies are not compared.`);
  return employees;
}

const compaOf = (employee, salary = employee.salary) => (employee.band ? round(salary / employee.band.mid, 3) : null);

const bandPosition = (employee, salary = employee.salary) => {
  if (!employee.band) return 'no_band';
  if (salary < employee.band.min) return 'below_min';
  if (salary > employee.band.max) return 'above_max';
  return 'in_band';
};

const minGroupSizeOf = (value) => {
  if (value === undefined || value === null || value === '') return MIN_GROUP_SIZE;
  const size = Number(value);
  if (!Number.isInteger(size) || size < MIN_GROUP_SIZE || size > MAX_GROUP_SIZE_SETTING) {
    throw badRequest(`The smallest group shown must be between ${MIN_GROUP_SIZE} and ${MAX_GROUP_SIZE_SETTING} people`);
  }
  return size;
};

const outlierPctOf = (value) => {
  if (value === undefined || value === null || value === '') return DEFAULT_OUTLIER_PCT;
  const pct = Number(value);
  if (!Number.isFinite(pct) || pct <= 0 || pct > 90) throw badRequest('The outlier % must be more than 0 and at most 90');
  return pct;
};

// Largest category is the reference unless one is named; ties go alphabetically
const referenceOf = (employees, requested) => {
  const counts = groupBy(employees.filter((row) => row.attribute !== null), (row) => row.attribute);
  if (requested !== undefined && requested !== null && requested !== '') {
    const name = String(requested).trim();
    if (!counts.has(name)) throw badRequest(`Nobody is in the reference category "${name}"`);
    return name;
  }
  const ranked = [...counts.entries()].sort((a, b) => b[1].length - a[1].length || byText(a[0], b[0]));
  return ranked.length ? ranked[0][0] : null;
};

// Cells of one group: each category's headcount, mean and median, with small cells hidden
const groupCells = (members, minSize) => {
  const byCategory = groupBy(members.filter((row) => row.attribute !== null), (row) => row.attribute);
  const cells = [...byCategory.entries()]
    .map(([category, rows]) => ({ category, rows, hidden: rows.length < minSize }))
    .sort((a, b) => byText(a.category, b.category));
  if (cells.filter((cell) => cell.hidden).length === 1) {
    const nextSmallest = cells
      .filter((cell) => !cell.hidden)
      .sort((a, b) => a.rows.length - b.rows.length || byText(a.category, b.category))[0];
    if (nextSmallest) nextSmallest.hidden = true;
  }
  return cells;
};

const describeCell = (cell) => (cell.hidden
  ? { category: cell.category, suppressed: true }
  : {
      category: cell.category,
      suppressed: false,
      headcount: cell.rows.length,
      mean: round(mean(cell.rows.map((row) => row.salary))),
      median: round(median(cell.rows.map((row) => row.salary)))
    });

// Raw and adjusted gaps for a set of employees (used for the audit and for before/after in scenarios)
function equityGaps(employees, { reference, minSize }) {
  const withAttribute = employees.filter((row) => row.attribute !== null);
  const categories = groupBy(withAttribute, (row) => row.attribute);
  if (!reference || !categories.has(reference)) return { reference: null, raw: [], adjusted: [] };

  const referenceRows = categories.get(reference);
  const referenceMean = mean(referenceRows.map((row) => row.salary));
  const referenceMedian = median(referenceRows.map((row) => row.salary));

  const raw = [...categories.entries()].sort((a, b) => byText(a[0], b[0])).map(([category, rows]) => {
    const isReference = category === reference;
    if (rows.length < minSize || (!isReference && referenceRows.length < minSize)) {
      return { category, is_reference: isReference, suppressed: true };
    }
    return {
      category,
      is_reference: isReference,
      suppressed: false,
      headcount: rows.length,
      mean_gap_pct: isReference ? 0 : gapPct(referenceMean, mean(rows.map((row) => row.salary))),
      median_gap_pct: isReference ? 0 : gapPct(referenceMedian, median(rows.map((row) => row.salary)))
    };
  });

  const shownCells = [...groupBy(employees, (row) => row.group).values()].map((members) => {
    if (members.length < minSize) return new Map();
    return new Map(groupCells(members, minSize).filter((cell) => !cell.hidden).map((cell) => [cell.category, cell.rows]));
  });

  const adjusted = [...categories.keys()].filter((category) => category !== reference).sort(byText).map((category) => {
    const usable = shownCells.filter((cells) => cells.has(category) && cells.has(reference));
    if (!usable.length) return { category, suppressed: true, groups_used: 0 };
    let weight = 0;
    let meanGap = 0;
    let medianGap = 0;
    for (const cells of usable) {
      const rows = cells.get(category).map((row) => row.salary);
      const refs = cells.get(reference).map((row) => row.salary);
      meanGap += gapPct(mean(refs), mean(rows)) * rows.length;
      medianGap += gapPct(median(refs), median(rows)) * rows.length;
      weight += rows.length;
    }
    return {
      category,
      suppressed: false,
      groups_used: usable.length,
      headcount: weight,
      mean_gap_pct: round(meanGap / weight),
      median_gap_pct: round(medianGap / weight)
    };
  });

  return { reference, raw, adjusted };
}

// The full audit: per-employee compa-ratio and flags, per-group figures, raw and adjusted gaps
function auditEquity(employees, options = {}) {
  const minSize = minGroupSizeOf(options.minGroupSize);
  const outlierPct = outlierPctOf(options.outlierPct);
  const reference = referenceOf(employees, options.reference);
  const groups = groupBy(employees, (row) => row.group);

  const groupMedian = new Map();
  const groupRows = [...groups.entries()].sort((a, b) => byText(a[0], b[0])).map(([key, members]) => {
    if (members.length < minSize) return { key, suppressed: true };
    const salaries = members.map((row) => row.salary);
    groupMedian.set(key, median(salaries));
    const compas = members.map((row) => compaOf(row)).filter((value) => value !== null);
    return {
      key,
      suppressed: false,
      headcount: members.length,
      mean: round(mean(salaries)),
      median: round(median(salaries)),
      average_compa_ratio: compas.length ? round(mean(compas), 3) : null,
      categories: groupCells(members, minSize).map(describeCell)
    };
  });

  const rows = [...employees].sort(byId).map((employee) => {
    const position = bandPosition(employee);
    const flags = [];
    if (position === 'below_min' || position === 'above_max') flags.push(position);
    const typical = groupMedian.get(employee.group);
    if (typical !== undefined && employee.salary < typical * (1 - outlierPct / 100)) flags.push('below_group_median');
    return {
      id: employee.id,
      group: employee.group,
      salary: employee.salary,
      compa_ratio: compaOf(employee),
      band_position: position,
      flags
    };
  });

  const gaps = equityGaps(employees, { reference, minSize });
  return {
    currency: employees[0].currency,
    headcount: employees.length,
    without_attribute: employees.filter((row) => row.attribute === null).length,
    missing_band: rows.filter((row) => row.band_position === 'no_band').length,
    min_group_size: minSize,
    outlier_pct: outlierPct,
    reference: gaps.reference,
    raw_gap: gaps.raw,
    adjusted_gap: gaps.adjusted,
    groups: groupRows,
    employees: rows,
    outliers: rows.filter((row) => row.flags.length > 0)
  };
}

// ---------------------------------------------------------------- scenarios

const budgetOf = (value, required) => {
  if (value === undefined || value === null || value === '') {
    if (required) throw badRequest('Enter the raise budget');
    return null;
  }
  const budget = Number(value);
  if (!Number.isFinite(budget) || budget < 0 || budget >= MAX_AMOUNT) throw badRequest('Enter a valid raise budget');
  return round(budget);
};

const pctOf = (value) => {
  const pct = Number(value);
  if (value === '' || value === null || value === undefined || !Number.isFinite(pct) || pct < 0 || pct > MAX_RAISE_PCT) {
    throw badRequest(`Enter a raise % from 0 to ${MAX_RAISE_PCT}`);
  }
  return pct;
};

const matrixOf = (value) => {
  if (value === undefined || value === null) return DEFAULT_MATRIX;
  const matrix = {};
  for (let rating = 1; rating <= 5; rating += 1) {
    const row = value[rating] ?? value[String(rating)];
    if (!Array.isArray(row) || row.length !== 4) throw badRequest('The merit matrix needs 4 zone % for each rating 1 to 5');
    matrix[rating] = row.map((cell) => {
      const pct = Number(cell);
      if (cell === null || cell === '' || !Number.isFinite(pct) || pct < 0 || pct > MAX_RAISE_PCT) {
        throw badRequest(`Each merit matrix % must be from 0 to ${MAX_RAISE_PCT}`);
      }
      return pct;
    });
  }
  return matrix;
};

// Zone 1 below 0.9, 2 below 1.0, 3 up to 1.1, 4 above 1.1 (as comp.zone). No band counts as at the midpoint.
const zoneIndex = (compa) => {
  if (compa === null) return 2;
  if (compa < 0.9) return 0;
  if (compa < 1) return 1;
  if (compa <= 1.1) return 2;
  return 3;
};

// Shares capCents in proportion to wanted cents, never more than wanted. Leftover cents go by largest remainder, then id.
const allocate = (items, capCents) => {
  const total = sum(items.map((item) => item.cents));
  if (capCents === null || total <= capCents) return new Map(items.map((item) => [item.id, item.cents]));
  if (total === 0 || capCents === 0) return new Map(items.map((item) => [item.id, 0]));
  const bigTotal = BigInt(total);
  const shares = items.map((item) => {
    const product = BigInt(item.cents) * BigInt(capCents);
    return { id: item.id, cents: Number(product / bigTotal), remainder: product % bigTotal };
  });
  let left = capCents - sum(shares.map((share) => share.cents));
  const order = [...shares].sort((a, b) => (b.remainder > a.remainder ? 1 : b.remainder < a.remainder ? -1 : byId(a, b)));
  for (const share of order) {
    if (left <= 0) break;
    share.cents += 1;
    left -= 1;
  }
  return new Map(shares.map((share) => [share.id, share.cents]));
};

const meritCents = (employees, matrix, salaryOf = (row) => row.salary) => employees.map((row) => {
  const rating = row.rating ?? DEFAULT_RATING;
  const pct = matrix[rating][zoneIndex(compaOf(row, salaryOf(row)))];
  return { id: row.id, cents: toCents(salaryOf(row) * pct / 100), pct, rating };
});

// What each person needs: up to band minimum, and up to the reference category's median in their group
const gapNeeds = (employees, reference) => {
  const referenceMedian = new Map();
  for (const [group, members] of groupBy(employees, (row) => row.group)) {
    const refs = members.filter((row) => row.attribute === reference).map((row) => row.salary);
    if (reference && refs.length) referenceMedian.set(group, median(refs));
  }
  return employees.map((row) => {
    const targets = [row.salary];
    if (row.band) targets.push(row.band.min);
    if (row.attribute !== null && row.attribute !== reference && referenceMedian.has(row.group)) {
      targets.push(referenceMedian.get(row.group));
    }
    return { id: row.id, cents: Math.max(0, toCents(Math.max(...targets)) - toCents(row.salary)) };
  });
};

const centsMap = (items) => new Map(items.map((item) => [item.id, item.cents]));

function planRaises(employees, method, options, budget) {
  const capCents = budget === null ? null : toCents(budget);
  if (method === 'fixed_pct') {
    const pct = pctOf(options.pct);
    const wanted = employees.map((row) => ({ id: row.id, cents: toCents(row.salary * pct / 100) }));
    return { raises: allocate(wanted, capCents), wanted: centsMap(wanted), info: new Map(), settings: { pct } };
  }
  if (method === 'merit_matrix') {
    const matrix = matrixOf(options.matrix);
    const wanted = meritCents(employees, matrix);
    return {
      raises: allocate(wanted, capCents),
      wanted: centsMap(wanted),
      info: new Map(wanted.map((item) => [item.id, { rating_used: item.rating, matrix_pct: item.pct }])),
      settings: { matrix }
    };
  }

  // close_gap_first: needs first, then the rest of the budget by the chosen rule on the lifted salaries
  const then = options.then === undefined || options.then === null || options.then === '' ? 'pro_rata' : options.then;
  if (!REMAINDER_RULES.includes(then)) throw badRequest(`Choose how to spread the rest of the budget: ${REMAINDER_RULES.join(', ')}`);
  const reference = referenceOf(employees, options.reference);
  const needs = gapNeeds(employees, reference);
  const first = allocate(needs, capCents);
  let left = capCents - sum([...first.values()]);
  const lifted = (row) => row.salary + fromCents(first.get(row.id));
  const extra = new Map(employees.map((row) => [row.id, 0]));
  let matrix = null;
  if (left > 0 && then !== 'none') {
    let wanted;
    if (then === 'merit_matrix') {
      matrix = matrixOf(options.matrix);
      wanted = meritCents(employees, matrix, lifted);
      left = Math.min(left, sum(wanted.map((item) => item.cents)));
    } else {
      wanted = employees.map((row) => ({ id: row.id, cents: toCents(lifted(row)) }));
    }
    for (const [id, cents] of allocate(wanted, left)) extra.set(id, cents);
  }
  const raises = new Map(employees.map((row) => [row.id, first.get(row.id) + extra.get(row.id)]));
  return {
    raises,
    wanted: centsMap(needs),
    info: new Map(employees.map((row) => [row.id, { gap_need: fromCents(centsMap(needs).get(row.id)), gap_raise: fromCents(first.get(row.id)) }])),
    settings: { then, reference, ...(matrix ? { matrix } : {}) }
  };
}

// Applies a raise budget by rule. Returns each person's proposed pay, cost against budget, and the gap before and after.
function runScenario(employees, options = {}) {
  const method = options.method;
  if (!METHODS.includes(method)) throw badRequest(`Choose a method: ${METHODS.join(', ')}`);
  const budget = budgetOf(options.budget, method !== 'fixed_pct');
  const minSize = minGroupSizeOf(options.minGroupSize);
  const { raises, wanted, info, settings } = planRaises(employees, method, options, budget);

  const rows = [...employees].sort(byId).map((row) => {
    const raise = fromCents(raises.get(row.id));
    const proposed = round(row.salary + raise);
    return {
      id: row.id,
      group: row.group,
      current_salary: row.salary,
      raise,
      raise_pct: round((raise / row.salary) * 100),
      proposed_salary: proposed,
      compa_before: compaOf(row),
      compa_after: compaOf(row, proposed),
      band_position_after: bandPosition(row, proposed),
      ...(info.get(row.id) || {})
    };
  });

  const totalCents = sum([...raises.values()]);
  const wantedCents = sum([...wanted.values()]);
  const reference = referenceOf(employees, options.reference ?? settings.reference);
  const proposedById = new Map(rows.map((row) => [row.id, row.proposed_salary]));
  const after = employees.map((row) => ({ ...row, salary: proposedById.get(row.id) }));
  const before = equityGaps(employees, { reference, minSize });
  const afterGaps = equityGaps(after, { reference, minSize });

  return {
    method,
    settings,
    currency: employees[0].currency,
    headcount: employees.length,
    budget,
    total_cost: fromCents(totalCents),
    unspent: budget === null ? null : fromCents(toCents(budget) - totalCents),
    over_budget: budget !== null && totalCents > toCents(budget),
    scaled_to_budget: budget !== null && totalCents < wantedCents,
    payroll_before: round(sum(employees.map((row) => row.salary))),
    payroll_after: round(sum(rows.map((row) => row.proposed_salary))),
    gap_before: { reference: before.reference, raw: before.raw, adjusted: before.adjusted },
    gap_after: { reference: afterGaps.reference, raw: afterGaps.raw, adjusted: afterGaps.adjusted },
    employees: rows
  };
}

// Largest shown adjusted mean gap (in absolute terms) across categories, or null when none is shown
const worstAdjustedGap = (gap) => {
  const shown = (gap?.adjusted || []).filter((row) => !row.suppressed);
  return shown.length ? Math.max(...shown.map((row) => Math.abs(row.mean_gap_pct))) : null;
};

// Side by side: totals, gaps, and each person's proposed pay per scenario
function compareScenarios(scenarios) {
  if (!Array.isArray(scenarios) || scenarios.length < 2) throw badRequest('Choose at least two scenarios to compare');
  const currencies = [...new Set(scenarios.map((row) => row.result?.currency))];
  if (currencies.length > 1) throw badRequest('These scenarios are in different currencies, so they cannot be compared');

  const summary = scenarios.map(({ id, name, result }) => ({
    id,
    name,
    method: result.method,
    budget: result.budget,
    total_cost: result.total_cost,
    unspent: result.unspent,
    headcount: result.headcount,
    worst_adjusted_gap_before: worstAdjustedGap(result.gap_before),
    worst_adjusted_gap_after: worstAdjustedGap(result.gap_after),
    gap_after: result.gap_after
  }));

  const ranked = summary
    .filter((row) => row.worst_adjusted_gap_after !== null)
    .sort((a, b) => a.worst_adjusted_gap_after - b.worst_adjusted_gap_after || a.total_cost - b.total_cost || byText(String(a.id), String(b.id)));

  const people = new Map();
  for (const { id, result } of scenarios) {
    for (const row of result.employees || []) {
      const entry = people.get(row.id) || { id: row.id, current_salary: row.current_salary, proposed: {} };
      entry.proposed[id] = row.proposed_salary;
      people.set(row.id, entry);
    }
  }

  return {
    currency: currencies[0],
    scenarios: summary,
    lowest_adjusted_gap: ranked.length ? ranked[0].id : null,
    lowest_cost: [...summary].sort((a, b) => a.total_cost - b.total_cost || byText(String(a.id), String(b.id)))[0].id,
    employees: [...people.values()].sort(byId)
  };
}

module.exports = {
  MIN_GROUP_SIZE,
  DEFAULT_OUTLIER_PCT,
  DEFAULT_MATRIX,
  METHODS,
  REMAINDER_RULES,
  normalizeEmployees,
  auditEquity,
  equityGaps,
  runScenario,
  compareScenarios
};
