// Person-level resource matching and portfolio allocation. Pure functions, rules only, no model calls.
// This is a person-aware layer on top of project-schedule.js's resource LEVELLING, which only knows
// anonymous capacity numbers (e.g. { "crane": 1 }). This file answers two different questions:
//   1. For one task, which real people are the best fit, by skill match (hr.competencies /
//      hr.competency_assessments) and by how booked up they already are across all open tasks.
//   2. Across the whole portfolio, who is over-allocated and who has spare capacity.
// Skills and levels reuse the same 1-5 scale as competency-certs-calc.js. Workload is read from
// projects.tasks (estimated_hours, assignees, done_at) — this file never touches project-schedule's
// own tables (schedule_task_plans, schedule_links) and never duplicates its capacity-based levelling.

const MIN_LEVEL = 1;
const MAX_LEVEL = 5;
const DEFAULT_WEEKLY_CAPACITY_HOURS = 40;
const MIN_WEEKLY_CAPACITY_HOURS = 1;
const MAX_WEEKLY_CAPACITY_HOURS = 168;
const OVER_ALLOCATION_PCT = 100;
const UNDER_UTILIZATION_PCT = 50;
const SKILL_WEIGHT = 0.7;
const AVAILABILITY_WEIGHT = 0.3;
const AVAILABILITY_FLOOR_PCT = 150; // utilization at or past this counts as zero availability, never negative
const DEFAULT_CANDIDATE_LIMIT = 10;
const MAX_CANDIDATE_LIMIT = 50;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const round1 = (value) => Math.round(value * 10) / 10;

// ---------------------------------------------------------------- validation

const validateLevel = (value, message = 'Levels go from 1 to 5') => {
  const level = typeof value === 'string' && value.trim() !== '' ? Number(value) : value;
  if (!Number.isInteger(level) || level < MIN_LEVEL || level > MAX_LEVEL) throw badRequest(message);
  return level;
};

const validateWeeklyCapacity = (value) => {
  if (value === undefined || value === null || value === '') return DEFAULT_WEEKLY_CAPACITY_HOURS;
  const hours = typeof value === 'string' ? Number(value) : value;
  if (!Number.isFinite(hours) || hours < MIN_WEEKLY_CAPACITY_HOURS || hours > MAX_WEEKLY_CAPACITY_HOURS) {
    throw badRequest(`weekly_capacity_hours must be between ${MIN_WEEKLY_CAPACITY_HOURS} and ${MAX_WEEKLY_CAPACITY_HOURS}`);
  }
  return hours;
};

const clampLimit = (value) => {
  if (value === undefined || value === null || value === '') return DEFAULT_CANDIDATE_LIMIT;
  const limit = typeof value === 'string' ? Number(value) : value;
  if (!Number.isInteger(limit) || limit < 1) throw badRequest(`limit must be a whole number from 1 to ${MAX_CANDIDATE_LIMIT}`);
  return Math.min(limit, MAX_CANDIDATE_LIMIT);
};

// ---------------------------------------------------------------- skill levels

// Newest assessment per person and competency (later date wins, then later created_at) -- same rule as
// the skills-gap report in competency-certs-calc.js, kept here so this file has no cross-service require.
const latestLevelsByEmployee = (assessments) => {
  const newest = new Map();
  (assessments || []).forEach((row) => {
    const key = `${row.employee_id}|${row.competency_id}`;
    const current = newest.get(key);
    const stamp = `${row.assessed_on || ''}|${row.created_at || ''}`;
    if (!current || stamp > current.stamp) newest.set(key, { row, stamp });
  });
  const levels = new Map();
  newest.forEach(({ row }) => {
    if (!levels.has(row.employee_id)) levels.set(row.employee_id, new Map());
    levels.get(row.employee_id).set(row.competency_id, row.level);
  });
  return levels;
};

// requirements: [{ competency_id, min_level, competency_name? }], personLevels: Map competency_id -> level
// No requirements at all means the task has no declared skill need, so everyone is a full match.
const skillMatch = (requirements, personLevels) => {
  const reqs = requirements || [];
  if (!reqs.length) return { score_pct: 100, meets_all: true, gaps: [] };
  let requiredPoints = 0;
  let heldPoints = 0;
  const gaps = [];
  reqs.forEach((req) => {
    const level = personLevels instanceof Map ? (personLevels.get(req.competency_id) || 0) : 0;
    requiredPoints += req.min_level;
    heldPoints += Math.min(level, req.min_level);
    if (level < req.min_level) {
      gaps.push({
        competency_id: req.competency_id,
        competency_name: req.competency_name || null,
        required_level: req.min_level,
        person_level: level,
        gap: req.min_level - level
      });
    }
  });
  gaps.sort((a, b) => b.gap - a.gap || String(a.competency_name).localeCompare(String(b.competency_name)));
  return { score_pct: requiredPoints === 0 ? 100 : round1((heldPoints / requiredPoints) * 100), meets_all: gaps.length === 0, gaps };
};

// ---------------------------------------------------------------- workload / utilization

// openTasks: [{ id, project_id, assignees: uuid[], estimated_hours }], already filtered to done_at IS NULL.
// A task's hours are split evenly across its own assignees: one task with two assignees books 0.5 of its
// hours onto each, so a person's total never double counts work they share with someone else.
const workloadByPerson = (openTasks) => {
  const totals = new Map();
  (openTasks || []).forEach((task) => {
    const assignees = Array.isArray(task.assignees) ? task.assignees.filter(Boolean) : [];
    if (!assignees.length) return;
    const hours = Number(task.estimated_hours) > 0 ? Number(task.estimated_hours) : 0;
    const share = hours / assignees.length;
    assignees.forEach((personId) => {
      const row = totals.get(personId) || { open_hours: 0, open_tasks: 0 };
      row.open_hours += share;
      row.open_tasks += 1;
      totals.set(personId, row);
    });
  });
  return totals;
};

const STATUS_IDLE = 'idle';
const STATUS_UNDER = 'under_utilized';
const STATUS_BALANCED = 'balanced';
const STATUS_OVER = 'over_allocated';

const utilizationStatus = (pct, openHours) => {
  if (openHours === 0) return STATUS_IDLE;
  if (pct > OVER_ALLOCATION_PCT) return STATUS_OVER;
  if (pct < UNDER_UTILIZATION_PCT) return STATUS_UNDER;
  return STATUS_BALANCED;
};

const utilizationOf = (openHours, weeklyCapacityHours) => {
  const hours = Number(openHours) || 0;
  const pct = round1((hours / weeklyCapacityHours) * 100);
  return { open_hours: round1(hours), utilization_pct: pct, status: utilizationStatus(pct, hours) };
};

// ---------------------------------------------------------------- candidate ranking for one task

// How free someone is, as a 0-100 score: fully idle scores 100, at or past AVAILABILITY_FLOOR_PCT scores 0.
const availabilityScore = (utilizationPct) => round1(Math.max(0, 100 - Math.min(utilizationPct, AVAILABILITY_FLOOR_PCT)));

// people: [{ user_id, employee_id, name, job_title }]; levelsByEmployee: Map from latestLevelsByEmployee;
// workload: Map from workloadByPerson (keyed by user_id, the id tasks.assignees actually holds).
const rankCandidates = ({ requirements, people, levelsByEmployee, workload, weeklyCapacityHours, limit }) => {
  const max = clampLimit(limit);
  const capacity = validateWeeklyCapacity(weeklyCapacityHours);
  const ranked = (people || []).map((person) => {
    const levels = levelsByEmployee instanceof Map ? levelsByEmployee.get(person.employee_id) : null;
    const match = skillMatch(requirements, levels || new Map());
    const row = workload instanceof Map ? workload.get(person.user_id) : null;
    const availability = utilizationOf(row ? row.open_hours : 0, capacity);
    const score = round1(match.score_pct * SKILL_WEIGHT + availabilityScore(availability.utilization_pct) * AVAILABILITY_WEIGHT);
    return {
      user_id: person.user_id,
      employee_id: person.employee_id,
      name: person.name || null,
      job_title: person.job_title || null,
      skill_match_pct: match.score_pct,
      meets_all_requirements: match.meets_all,
      gaps: match.gaps,
      open_hours: availability.open_hours,
      utilization_pct: availability.utilization_pct,
      availability_status: availability.status,
      score
    };
  });
  ranked.sort((a, b) => b.score - a.score || b.skill_match_pct - a.skill_match_pct
    || a.utilization_pct - b.utilization_pct || String(a.name).localeCompare(String(b.name)));
  return ranked.slice(0, max).map((row, index) => ({ rank: index + 1, ...row }));
};

// ---------------------------------------------------------------- portfolio allocation report

// people: [{ user_id, name, job_title }], openTasks across every active project in the tenant.
const portfolioReport = ({ people, openTasks, weeklyCapacityHours }) => {
  const capacity = validateWeeklyCapacity(weeklyCapacityHours);
  const workload = workloadByPerson(openTasks);
  const rows = (people || []).map((person) => {
    const row = workload.get(person.user_id);
    const availability = utilizationOf(row ? row.open_hours : 0, capacity);
    return {
      user_id: person.user_id,
      name: person.name || null,
      job_title: person.job_title || null,
      open_tasks: row ? row.open_tasks : 0,
      ...availability
    };
  });
  rows.sort((a, b) => b.utilization_pct - a.utilization_pct || String(a.name).localeCompare(String(b.name)));
  const counts = { [STATUS_OVER]: 0, [STATUS_BALANCED]: 0, [STATUS_UNDER]: 0, [STATUS_IDLE]: 0 };
  rows.forEach((row) => { counts[row.status] += 1; });
  const withHours = rows.filter((row) => row.open_hours > 0);
  return {
    weekly_capacity_hours: capacity,
    people: rows.length,
    counts,
    average_utilization_pct: withHours.length ? round1(withHours.reduce((sum, row) => sum + row.utilization_pct, 0) / withHours.length) : 0,
    over_allocated: rows.filter((row) => row.status === STATUS_OVER),
    under_utilized: rows.filter((row) => row.status === STATUS_UNDER || row.status === STATUS_IDLE),
    rows
  };
};

module.exports = {
  MIN_LEVEL,
  MAX_LEVEL,
  DEFAULT_WEEKLY_CAPACITY_HOURS,
  STATUS_IDLE,
  STATUS_UNDER,
  STATUS_BALANCED,
  STATUS_OVER,
  validateLevel,
  validateWeeklyCapacity,
  clampLimit,
  latestLevelsByEmployee,
  skillMatch,
  workloadByPerson,
  utilizationOf,
  availabilityScore,
  rankCandidates,
  portfolioReport
};
