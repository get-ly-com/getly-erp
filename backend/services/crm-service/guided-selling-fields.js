// Pure validation/shaping helpers for the guided-selling engine (crm.guide_questions /
// crm.guide_rules -- found live already, with full CRUD RPCs (guide_question_save/delete,
// guide_rule_save/delete) and a scoring RPC (guide_recommend), but zero backend wiring and zero
// rows. These mirror the DB functions' own checks (guide_question_save, guide_rule_save) so the
// route can give a friendly 400 before the database would raise a less readable exception:
//   - question: 1-200 chars, non-blank
//   - answers: 2-12 distinct, non-blank, each trimmed to 100 chars
//   - position: optional whole number (defaults to 100 in the database)
//   - rule answer/item/points/reason: answer non-blank, item is an id, points is a non-zero
//     whole number from -100 to 100, reason is 1-200 chars
//   - walk answers: a plain object whose keys are question ids and values are chosen answers

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const requireUuid = (value, label) => {
  if (typeof value !== 'string' || !UUID.test(value)) throw new Error(`${label} must be an id`);
  return value;
};

const requireText = (value, label, max) => {
  if (typeof value !== 'string' || value.trim() === '' || value.trim().length > max) {
    throw new Error(`${label} must be 1-${max} characters`);
  }
  return value.trim();
};

const optionalInt = (value, label, min, max) => {
  if (value === undefined || value === null) return undefined;
  const parsed = Number(value);
  if (!Number.isInteger(parsed) || parsed < min || parsed > max) throw new Error(`${label} must be a whole number from ${min} to ${max}`);
  return parsed;
};

// Trims, drops blanks, and de-duplicates (case-sensitive, same as the database's DISTINCT), but
// does not cap at 12 here -- the database enforces the 2-12 range itself with its own message.
const cleanAnswers = (value) => {
  if (!Array.isArray(value)) throw new Error('answers must be a list of 2-12 choices');
  const cleaned = [...new Set(value.map((a) => (typeof a === 'string' ? a.trim() : '')).filter((a) => a !== ''))];
  if (cleaned.length < 2 || cleaned.length > 12) throw new Error('Give between 2 and 12 different answers');
  return cleaned.map((a) => a.slice(0, 100));
};

// POST /guided-selling/questions body -> params for crm.guide_question_save
const questionFields = (body) => ({
  p_id: body.id === undefined || body.id === null ? null : requireUuid(body.id, 'id'),
  p_question: requireText(body.question, 'question', 200),
  p_answers: cleanAnswers(body.answers),
  p_position: optionalInt(body.position, 'position', 0, 100000) ?? 100
});

// POST /guided-selling/rules body -> params for crm.guide_rule_save
const ruleFields = (body) => {
  const points = optionalInt(body.points, 'points', -100, 100);
  if (points === undefined || points === 0) throw new Error('points must be a non-zero whole number from -100 to 100');
  return {
    p_question: requireUuid(body.question_id, 'question_id'),
    p_answer: requireText(body.answer, 'answer', 100),
    p_item: requireUuid(body.item_id, 'item_id'),
    p_points: points,
    p_reason: requireText(body.reason, 'reason', 200)
  };
};

// POST /guided-selling/walk body -> { questionId: answerText, ... }
const walkAnswers = (value) => {
  if (value === undefined || value === null) return {};
  if (typeof value !== 'object' || Array.isArray(value)) throw new Error('answers must be an object of questionId -> chosen answer');
  const out = {};
  for (const [key, answer] of Object.entries(value)) {
    if (!UUID.test(key)) throw new Error('Each answer key must be a question id');
    if (typeof answer !== 'string' || answer.trim() === '') throw new Error('Each answer must be non-empty text');
    out[key] = answer.trim();
  }
  return out;
};

module.exports = { questionFields, ruleFields, walkAnswers, cleanAnswers };
