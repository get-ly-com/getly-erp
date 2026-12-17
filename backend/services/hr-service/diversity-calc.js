// Diversity analytics: pipeline representation by funnel stage, broken down by a voluntary
// self-identified demographic category. Pure functions, no I/O.
//
// A row here is { applicant_id, stage, gender, age_band, disability, ethnic_group } as returned by
// hr.diversity_source (6367). stage is one of hr.applicants' stage values: applied, screening,
// interview, offer, hired, rejected. A dimension value of null/empty means the applicant did not
// share it; those are grouped as 'not_shared' and never compared against the others.
//
// Privacy: same small-group suppression as pay-equity (migration 6290, pay-equity-calc.js). A group
// under MIN_GROUP_SIZE is hidden entirely (no counts, no rates). When exactly one group in a
// dimension is hidden, the next-smallest shown group is hidden too, because its count could
// otherwise be worked out from the total.
//
// The four-fifths rule (EEOC guideline): a group's rate at a stage is flagged when it is below 80%
// of the best rate among the groups being compared. It is a prompt to look closer, not proof of bias.

const MIN_GROUP_SIZE = 5;
const MAX_GROUP_SIZE_SETTING = 50;
const FOUR_FIFTHS = 0.8;

const DIMENSIONS = ['gender', 'age_band', 'disability', 'ethnic_group'];
const NOT_SHARED = 'not_shared';
const PREFER_NOT = 'prefer_not';
// Groups never used as the "best" rate or flagged, because they are not a real demographic group
const EXCLUDED_FROM_COMPARISON = new Set([NOT_SHARED, PREFER_NOT]);

const INTERVIEWED_STAGES = new Set(['interview', 'offer', 'hired']);
const OFFERED_STAGES = new Set(['offer', 'hired']);

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const round = (value, places = 3) => {
  if (value === null || value === undefined) return null;
  const factor = 10 ** places;
  return Math.round((value + Number.EPSILON) * factor) / factor;
};

const byText = (a, b) => (a < b ? -1 : a > b ? 1 : 0);

const groupBy = (items, keyOf) => {
  const groups = new Map();
  for (const item of items) {
    const key = keyOf(item);
    groups.set(key, [...(groups.get(key) || []), item]);
  }
  return groups;
};

function dimensionOf(value) {
  if (!DIMENSIONS.includes(value)) throw badRequest(`Pick a dimension: ${DIMENSIONS.join(', ')}`);
  return value;
}

function minGroupSizeOf(value) {
  if (value === undefined || value === null || value === '') return MIN_GROUP_SIZE;
  const size = Number(value);
  if (!Number.isInteger(size) || size < MIN_GROUP_SIZE || size > MAX_GROUP_SIZE_SETTING) {
    throw badRequest(`The smallest group shown must be between ${MIN_GROUP_SIZE} and ${MAX_GROUP_SIZE_SETTING} people`);
  }
  return size;
}

function normalizeRows(rows, dimension) {
  if (!Array.isArray(rows)) throw badRequest('Expected a list of applicants');
  return rows.map((row) => {
    const raw = row?.[dimension];
    const value = raw === null || raw === undefined || String(raw).trim() === '' ? NOT_SHARED : String(raw).trim();
    const stage = String(row?.stage || '').trim();
    return { group: value, shared: value !== NOT_SHARED, stage };
  });
}

// Counts for one group, plus whether it is hidden for being too small
function groupCounts(rows, minSize) {
  const applied = rows.length;
  const interviewed = rows.filter((row) => INTERVIEWED_STAGES.has(row.stage)).length;
  const offered = rows.filter((row) => OFFERED_STAGES.has(row.stage)).length;
  const hired = rows.filter((row) => row.stage === 'hired').length;
  return { applied, interviewed, offered, hired, hidden: applied < minSize };
}

// Small-group suppression: hide groups under minSize; when exactly one is hidden, hide the
// next-smallest shown group too (reuses pay-equity-calc's groupCells rule).
function withSuppression(cells) {
  if (cells.filter((cell) => cell.hidden).length === 1) {
    const nextSmallest = cells
      .filter((cell) => !cell.hidden)
      .sort((a, b) => a.counts.applied - b.counts.applied || byText(a.group, b.group))[0];
    if (nextSmallest) nextSmallest.hidden = true;
  }
  return cells;
}

const rate = (numerator, denominator) => (denominator > 0 ? round(numerator / denominator) : null);

function describeCell(cell, best) {
  if (cell.hidden) {
    return { group: cell.group, visible: false, why: `Fewer than ${cell.minSize} people, so hidden to protect privacy.` };
  }
  const { applied, interviewed, offered, hired } = cell.counts;
  const interviewRate = rate(interviewed, applied);
  const hireRate = rate(hired, applied);
  const comparable = !EXCLUDED_FROM_COMPARISON.has(cell.group);

  let flag = false;
  let why = 'Within 80% of the best group at every stage.';
  if (!comparable) {
    why = 'Not compared: these people did not share this detail.';
  } else {
    const belowHire = best.hireRate !== null && best.hireRate > 0 && hireRate !== null && hireRate < FOUR_FIFTHS * best.hireRate;
    const belowInterview = best.interviewRate !== null && best.interviewRate > 0 && interviewRate !== null && interviewRate < FOUR_FIFTHS * best.interviewRate;
    if (belowHire) {
      flag = true;
      why = `Hire rate ${Math.round(hireRate * 100)}% is below 80% of the best group's ${Math.round(best.hireRate * 100)}%.`;
    } else if (belowInterview) {
      flag = true;
      why = `Interview rate ${Math.round(interviewRate * 100)}% is below 80% of the best group's ${Math.round(best.interviewRate * 100)}%.`;
    }
  }

  return {
    group: cell.group,
    visible: true,
    applied,
    interviewed,
    offered,
    hired,
    interview_rate: interviewRate,
    hire_rate: hireRate,
    flag,
    why
  };
}

// Builds the funnel report for one dimension: totals, per-group counts/rates with suppression, and
// four-fifths-rule flags. `rows` are as returned by hr.diversity_source.
function buildReport(rows, rawDimension, options = {}) {
  const dimension = dimensionOf(rawDimension);
  const minSize = minGroupSizeOf(options.minGroupSize);
  const normalized = normalizeRows(rows, dimension);

  const byGroup = groupBy(normalized, (row) => row.group);
  const cells = [...byGroup.entries()]
    .sort((a, b) => byText(a[0], b[0]))
    .map(([group, members]) => ({ group, counts: groupCounts(members, minSize), minSize, hidden: groupCounts(members, minSize).hidden }));
  withSuppression(cells);

  const comparableVisible = cells.filter((cell) => !cell.hidden && !EXCLUDED_FROM_COMPARISON.has(cell.group));
  const best = {
    interviewRate: comparableVisible.length ? Math.max(...comparableVisible.map((cell) => rate(cell.counts.interviewed, cell.counts.applied) ?? 0)) : null,
    hireRate: comparableVisible.length ? Math.max(...comparableVisible.map((cell) => rate(cell.counts.hired, cell.counts.applied) ?? 0)) : null
  };

  const groups = cells
    .map((cell) => describeCell(cell, best))
    .sort((a, b) => (b.applied || 0) - (a.applied || 0) || byText(a.group, b.group));

  return {
    dimension,
    min_group_size: minSize,
    total: normalized.length,
    shared: normalized.filter((row) => row.shared).length,
    hidden_groups: cells.filter((cell) => cell.hidden).length,
    flagged_groups: groups.filter((group) => group.flag).length,
    groups
  };
}

module.exports = {
  DIMENSIONS,
  MIN_GROUP_SIZE,
  NOT_SHARED,
  PREFER_NOT,
  buildReport
};
