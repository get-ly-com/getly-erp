// Career pathing: given an employee's current role, work out which roles they could move into next
// (a promotion one grade up, or a sideways move at the same grade) and rank them. Pure functions, rules
// only, no model calls. The competency gap left to close for each candidate is worked out by the caller
// with competency-certs-calc.employeeGaps, passing the candidate role's title in place of the employee's
// current one: the maths is identical to the skills-gap report, just run against a different job title.

const normTitle = (value) => (typeof value === 'string' ? value.trim().toLowerCase() : '');

// A role profile "matches" an employee when its title equals theirs, ignoring case and edge whitespace.
// Several role profiles can share a title (e.g. in different departments); the one in the employee's own
// department wins, else the first by title.
const matchRoleProfile = (roleProfiles, employee) => {
  const title = normTitle(employee?.job_title);
  if (!title) return null;
  const candidates = roleProfiles.filter((role) => normTitle(role.title) === title);
  if (!candidates.length) return null;
  return candidates.find((role) => role.department_id && role.department_id === employee.department_id) || candidates[0];
};

const rankOf = (gradesById, gradeId) => {
  const grade = gradeId ? gradesById.get(gradeId) : null;
  return Number.isInteger(grade?.rank) ? grade.rank : null;
};

// Same department, one grade rank up (promotion) or the same grade rank in a different role (sideways).
// Used only when hr.career_steps has no explicit edge for this role: a plausible path is better than none.
const deriveCandidates = ({ currentProfile, roleProfiles, gradesById }) => {
  const currentRank = rankOf(gradesById, currentProfile.grade_id);
  if (currentRank === null || !currentProfile.department_id) return [];
  const peers = roleProfiles.filter((role) => role.id !== currentProfile.id
    && role.department_id === currentProfile.department_id
    && role.status === 'active');
  const withRank = peers.map((role) => ({ role, rank: rankOf(gradesById, role.grade_id) })).filter((row) => row.rank !== null);
  const up = withRank.filter((row) => row.rank === currentRank + 1).map((row) => ({ role: row.role, kind: 'promotion' }));
  const sideways = withRank.filter((row) => row.rank === currentRank).map((row) => ({ role: row.role, kind: 'sideways' }));
  return [...up, ...sideways];
};

// Explicit edges (hr.career_steps) win over the derived guess; each `step` already carries its `to` role.
const buildOptions = ({ currentProfile, steps, derived }) => {
  const seen = new Set();
  const options = [];
  steps.forEach((step) => {
    if (!step.to || seen.has(step.to.id)) return;
    seen.add(step.to.id);
    options.push({
      to_role_id: step.to.id,
      to_title: step.to.title,
      to_department_id: step.to.department_id || null,
      kind: step.kind,
      typical_months: step.typical_months ?? null,
      notes: step.notes || null,
      source: 'explicit'
    });
  });
  derived.forEach(({ role, kind }) => {
    if (seen.has(role.id)) return;
    seen.add(role.id);
    options.push({
      to_role_id: role.id,
      to_title: role.title,
      to_department_id: role.department_id || null,
      kind,
      typical_months: null,
      notes: null,
      source: 'derived'
    });
  });
  const order = { promotion: 0, sideways: 1 };
  options.sort((a, b) => (order[a.kind] ?? 2) - (order[b.kind] ?? 2) || a.to_title.localeCompare(b.to_title));
  return options;
};

module.exports = {
  normTitle,
  matchRoleProfile,
  rankOf,
  deriveCandidates,
  buildOptions
};
