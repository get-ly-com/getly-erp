// Talent marketplace: pure validation functions only, no model calls, no matching algorithm.
// This is a deterministic list-and-express-interest feature: managers post an internal opportunity
// (a stretch project, an open role, a temporary assignment), staff see the open ones and express or
// withdraw interest. Nothing here ranks or recommends a candidate.

const KIND = ['project', 'role', 'cover', 'mentoring'];
const STATUS = ['open', 'filled', 'closed'];
// hr.opportunity_interest has no 'withdrawn' value live; withdrawing means deleting the row.
const INTEREST_STATUS = ['interested', 'accepted', 'declined'];
const MAX_HOURS_PER_WEEK = 60;
const MAX_SKILLS = 20;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const oneOf = (value, list, message) => {
  if (!list.includes(value)) throw badRequest(message);
  return value;
};

const validateKind = (value) => oneOf(value, KIND, `Choose a kind: ${KIND.join(', ')}`);
const validateStatus = (value) => oneOf(value, STATUS, `Status is one of: ${STATUS.join(', ')}`);
const validateInterestStatus = (value) => oneOf(value, INTEREST_STATUS, `Interest status is one of: ${INTEREST_STATUS.join(', ')}`);

const validateHoursPerWeek = (value) => {
  if (value === null || value === undefined || value === '') return null;
  const hours = Number(value);
  if (!Number.isFinite(hours) || hours < 0 || hours > MAX_HOURS_PER_WEEK) {
    throw badRequest(`Hours a week must be 0 to ${MAX_HOURS_PER_WEEK}`);
  }
  return hours;
};

// A date already as a string (YYYY-MM-DD) or null; no parsing beyond the shape, the database checks the rest
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const validateDate = (value, message) => {
  if (value === null || value === undefined || value === '') return null;
  if (typeof value !== 'string' || !DATE.test(value)) throw badRequest(message);
  return value;
};

const validateSkillIds = (value) => {
  if (value === null || value === undefined) return [];
  if (!Array.isArray(value) || value.length > MAX_SKILLS) throw badRequest(`Choose up to ${MAX_SKILLS} skills`);
  const ids = value.map((skillId) => {
    if (typeof skillId !== 'string' || !UUID.test(skillId)) throw badRequest('Choose skills from your company');
    return skillId;
  });
  return [...new Set(ids)];
};

const validateTitle = (value) => {
  if (typeof value !== 'string' || value.trim() === '' || value.trim().length > 120) {
    throw badRequest('Name the opportunity (up to 120 characters)');
  }
  return value.trim();
};

const validateDescription = (value) => {
  if (value === null || value === undefined || value === '') return null;
  if (typeof value !== 'string' || value.length > 2000) throw badRequest('Keep the description under 2000 characters');
  return value;
};

const validateNote = (value) => {
  if (value === null || value === undefined || value === '') return null;
  if (typeof value !== 'string' || value.length > 500) throw badRequest('Keep the note under 500 characters');
  return value;
};

module.exports = {
  KIND,
  STATUS,
  INTEREST_STATUS,
  MAX_HOURS_PER_WEEK,
  MAX_SKILLS,
  validateKind,
  validateStatus,
  validateInterestStatus,
  validateHoursPerWeek,
  validateDate,
  validateSkillIds,
  validateTitle,
  validateDescription,
  validateNote
};
