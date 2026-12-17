// Pure validation and view-building helpers for calibration sessions. No database or HTTP here,
// so this is tested directly with plain objects (see calibration-calc.test.js). Deterministic only:
// no ranking, no forced distribution, no model call.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_EMPLOYEES_PER_SESSION = 200;
const MAX_MEMBERS_PER_SESSION = 50;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

function validateName(value) {
  if (typeof value !== 'string' || value.trim() === '') throw badRequest('Name the calibration session');
  const trimmed = value.trim();
  if (trimmed.length > 200) throw badRequest('Keep the name under 200 characters');
  return trimmed;
}

function validateReason(value) {
  if (typeof value !== 'string' || value.trim() === '') throw badRequest('Say why the rating changed');
  const trimmed = value.trim();
  if (trimmed.length > 500) throw badRequest('Keep the reason under 500 characters');
  return trimmed;
}

function validateRating(value) {
  const rating = Number(value);
  if (!Number.isInteger(rating) || rating < 1 || rating > 5) throw badRequest('Rating must be a whole number from 1 to 5');
  return rating;
}

function validatePotential(value) {
  if (value === undefined || value === null || value === '') return null;
  const potential = Number(value);
  if (!Number.isInteger(potential) || potential < 1 || potential > 3) throw badRequest('Potential must be a whole number from 1 to 3');
  return potential;
}

// Dedupes and validates a list of UUIDs (employee ids or participant user ids). Throws on anything
// that is not a non-empty array of valid UUIDs, or that exceeds the given cap.
function uniqueIds(list, label, max = MAX_EMPLOYEES_PER_SESSION) {
  if (!Array.isArray(list) || list.length === 0) throw badRequest(`Choose at least one ${label}`);
  const unique = [...new Set(list.map((value) => String(value)))];
  if (unique.length > max) throw badRequest(`Choose up to ${max} ${label}s`);
  unique.forEach((value) => {
    if (!UUID.test(value)) throw badRequest(`One of the ${label}s is not valid`);
  });
  return unique;
}

// Builds the read view of one session: its employees, each one's current calibrated rating
// (falling back to the cycle's manager rating from hr.appraisals when nobody has calibrated them
// yet), and every adjustment made to them inside this session, newest first.
function buildSessionView({ session, members, employeeRows, appraisalRows, ratingRows, adjustmentRows }) {
  const appraisalByEmployee = new Map((appraisalRows || []).map((row) => [row.employee_id, row]));
  const ratingByEmployee = new Map((ratingRows || []).map((row) => [row.employee_id, row]));
  const adjustmentsByEmployee = new Map();
  (adjustmentRows || []).forEach((row) => {
    const list = adjustmentsByEmployee.get(row.employee_id) || [];
    list.push(row);
    adjustmentsByEmployee.set(row.employee_id, list);
  });

  const employees = (employeeRows || []).map((employee) => {
    const appraisal = appraisalByEmployee.get(employee.id) || null;
    const calibrated = ratingByEmployee.get(employee.id) || null;
    const adjustments = (adjustmentsByEmployee.get(employee.id) || [])
      .slice()
      .sort((a, b) => String(b.created_at).localeCompare(String(a.created_at)));
    return {
      employee,
      manager_rating: appraisal?.manager_rating ?? null,
      calibrated_rating: calibrated?.rating ?? appraisal?.manager_rating ?? null,
      calibrated_potential: calibrated?.potential ?? null,
      note: calibrated?.note ?? null,
      adjustments
    };
  });

  return { session, members: members || [], employees };
}

module.exports = {
  UUID,
  MAX_EMPLOYEES_PER_SESSION,
  MAX_MEMBERS_PER_SESSION,
  badRequest,
  validateName,
  validateReason,
  validateRating,
  validatePotential,
  uniqueIds,
  buildSessionView
};
