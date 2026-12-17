// Succession planning: pure functions only, no model calls.
// Bench strength report: for each key role, how ready the successor pipeline is to cover it if the
// incumbent leaves tomorrow, and which roles are exposed (no successor, or only early-stage ones,
// especially when the incumbent itself is flagged as a flight risk).

const CRITICALITY = ['high', 'medium', 'low'];
const FLIGHT_RISK = ['low', 'medium', 'high'];
const READINESS = ['now', '1_2_years', '3_plus_years'];
const RATING_1_3 = [1, 2, 3];

const READINESS_WEIGHT = { now: 3, '1_2_years': 2, '3_plus_years': 1 };

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const oneOf = (value, list, message) => {
  if (!list.includes(value)) throw badRequest(message);
  return value;
};

const validateCriticality = (value) => oneOf(value, CRITICALITY, `Criticality is one of: ${CRITICALITY.join(', ')}`);
const validateFlightRisk = (value) => oneOf(value, FLIGHT_RISK, `Flight risk is one of: ${FLIGHT_RISK.join(', ')}`);
const validateReadiness = (value) => oneOf(value, READINESS, `Readiness is one of: ${READINESS.join(', ')}`);

const validateRating1to3 = (value, message) => {
  const number = typeof value === 'string' && value.trim() !== '' ? Number(value) : value;
  if (!RATING_1_3.includes(number)) throw badRequest(message);
  return number;
};

// Best (highest-weight) readiness among a role's successors, or null when there are none
const bestReadiness = (successors) => successors.reduce((best, successor) => {
  const weight = READINESS_WEIGHT[successor.readiness] || 0;
  return weight > (READINESS_WEIGHT[best] || 0) ? successor.readiness : best;
}, null);

// A role is "covered" when at least one successor could step in now; "building" when the best it has
// is a later-stage successor; "exposed" when it has none at all. A high- or medium-criticality role
// with no ready-now successor, whose incumbent is itself a flight risk, is called out as urgent.
const roleStatus = (role, successors) => {
  const best = bestReadiness(successors);
  const status = best === 'now' ? 'covered' : successors.length ? 'building' : 'exposed';
  const urgent = status !== 'covered'
    && (role.criticality === 'high' || role.criticality === 'medium')
    && role.incumbent_flight_risk === 'high';
  return { status, best_readiness: best, successor_count: successors.length, urgent };
};

// keyRoles: hr.key_roles rows. successors: hr.successors rows (role_id references key_roles.id).
const benchStrengthReport = ({ keyRoles = [], successors = [] }) => {
  const byRole = new Map();
  successors.forEach((successor) => {
    const list = byRole.get(successor.role_id) || [];
    list.push(successor);
    byRole.set(successor.role_id, list);
  });

  const roles = keyRoles
    .filter((role) => role.is_active !== false)
    .map((role) => ({
      role_id: role.id,
      title: role.title,
      criticality: role.criticality,
      incumbent_id: role.incumbent_id ?? null,
      incumbent_flight_risk: role.incumbent_flight_risk ?? null,
      ...roleStatus(role, byRole.get(role.id) || [])
    }));

  const summary = roles.reduce((totals, role) => {
    totals[role.status] = (totals[role.status] || 0) + 1;
    if (role.urgent) totals.urgent = (totals.urgent || 0) + 1;
    return totals;
  }, { covered: 0, building: 0, exposed: 0, urgent: 0 });

  return {
    roles: roles.sort((a, b) => (a.urgent === b.urgent ? 0 : a.urgent ? -1 : 1)),
    summary: { total_roles: roles.length, ...summary }
  };
};

module.exports = {
  CRITICALITY,
  FLIGHT_RISK,
  READINESS,
  validateCriticality,
  validateFlightRisk,
  validateReadiness,
  validateRating1to3,
  benchStrengthReport
};
