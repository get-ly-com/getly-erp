// Rule-based helpers for interview scorecards and hiring decisions.
// Pure functions only: no database, no model calls, no AI scoring of interview performance.
// Interviewers rate competencies by hand; this file only validates that input and rolls it up.

const MAX_COMPETENCIES = 20;
const MAX_COMPETENCY_NAME_CHARS = 60;
const MAX_NOTES_CHARS = 4000;
const MAX_REASON_CHARS = 1000;
const MAX_STAGE_CHARS = 60;
const MIN_RATING = 1;
const MAX_RATING = 5;

const RECOMMENDATIONS = ['strong_yes', 'yes', 'no', 'strong_no'];
const DECISIONS = ['advance', 'hold', 'decline'];

// recommendation -> numeric weight, used only to order/summarize, never to grade a person
const RECOMMENDATION_WEIGHT = { strong_no: 1, no: 2, yes: 4, strong_yes: 5 };

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const isPlainObject = (value) => typeof value === 'object' && value !== null && !Array.isArray(value);

// A rating is a whole number from 1 to 5, same scale as the "overall" column
const isValidRating = (value) => Number.isInteger(value) && value >= MIN_RATING && value <= MAX_RATING;

// { "Communication": 4, "Team fit": 5, ... } -- at least one competency, at most MAX_COMPETENCIES
function validateRatings(ratings) {
  if (!isPlainObject(ratings)) throw badRequest('Rate at least one competency');
  const entries = Object.entries(ratings);
  if (entries.length < 1) throw badRequest('Rate at least one competency');
  if (entries.length > MAX_COMPETENCIES) throw badRequest(`Rate up to ${MAX_COMPETENCIES} competencies`);
  const clean = {};
  for (const [name, value] of entries) {
    const label = String(name).trim();
    if (!label || label.length > MAX_COMPETENCY_NAME_CHARS) {
      throw badRequest(`Competency names must be 1-${MAX_COMPETENCY_NAME_CHARS} characters`);
    }
    if (!isValidRating(value)) throw badRequest(`Rate "${label}" from ${MIN_RATING} to ${MAX_RATING}`);
    if (clean[label] !== undefined) throw badRequest(`"${label}" was rated twice`);
    clean[label] = value;
  }
  return clean;
}

function validateOverall(value) {
  const parsed = Number(value);
  if (!isValidRating(parsed)) throw badRequest(`Give an overall rating from ${MIN_RATING} to ${MAX_RATING}`);
  return parsed;
}

function validateRecommendation(value) {
  if (!RECOMMENDATIONS.includes(value)) throw badRequest('Choose strong_yes, yes, no or strong_no');
  return value;
}

function validateNotes(value) {
  if (value === undefined || value === null || value === '') return null;
  const text = String(value);
  if (text.length > MAX_NOTES_CHARS) throw badRequest(`Notes must be ${MAX_NOTES_CHARS} characters or fewer`);
  return text;
}

function validateStage(value) {
  const stage = typeof value === 'string' ? value.trim() : '';
  if (!stage || stage.length > MAX_STAGE_CHARS) throw badRequest(`Name the stage (1-${MAX_STAGE_CHARS} characters)`);
  return stage;
}

function validateDecision(value) {
  if (!DECISIONS.includes(value)) throw badRequest('Choose advance, hold or decline');
  return value;
}

function validateReason(value) {
  if (value === undefined || value === null || value === '') return null;
  const text = String(value);
  if (text.length > MAX_REASON_CHARS) throw badRequest(`Give a reason of ${MAX_REASON_CHARS} characters or fewer`);
  return text;
}

// Average per-competency score and overall score across every interviewer who scored this candidate.
// Deterministic arithmetic only -- no model, no weighting beyond a plain mean.
function rollupScorecards(scorecards) {
  const list = Array.isArray(scorecards) ? scorecards : [];
  const result = {
    count: list.length,
    average_overall: null,
    average_ratings: {},
    recommendation_counts: { strong_yes: 0, yes: 0, no: 0, strong_no: 0 },
    average_recommendation_weight: null
  };
  if (list.length === 0) return result;

  const ratingTotals = new Map();
  let overallTotal = 0;
  let weightTotal = 0;

  for (const card of list) {
    overallTotal += Number(card.overall) || 0;
    if (RECOMMENDATION_WEIGHT[card.recommendation] !== undefined) {
      result.recommendation_counts[card.recommendation] += 1;
      weightTotal += RECOMMENDATION_WEIGHT[card.recommendation];
    }
    const ratings = isPlainObject(card.ratings) ? card.ratings : {};
    for (const [competency, value] of Object.entries(ratings)) {
      const entry = ratingTotals.get(competency) || { sum: 0, count: 0 };
      entry.sum += Number(value) || 0;
      entry.count += 1;
      ratingTotals.set(competency, entry);
    }
  }

  const round2 = (value) => Math.round(value * 100) / 100;
  result.average_overall = round2(overallTotal / list.length);
  result.average_recommendation_weight = round2(weightTotal / list.length);
  for (const [competency, { sum, count }] of ratingTotals) {
    result.average_ratings[competency] = round2(sum / count);
  }
  return result;
}

module.exports = {
  MAX_COMPETENCIES,
  MAX_NOTES_CHARS,
  MAX_REASON_CHARS,
  MAX_STAGE_CHARS,
  RECOMMENDATIONS,
  DECISIONS,
  validateRatings,
  validateOverall,
  validateRecommendation,
  validateNotes,
  validateStage,
  validateDecision,
  validateReason,
  rollupScorecards
};
