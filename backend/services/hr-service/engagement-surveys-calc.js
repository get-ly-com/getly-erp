// Engagement surveys: pure functions only, no model calls.
// Gap register item "Employee engagement surveys" (Employee Management, MEDIUM). A plain,
// deterministic survey tool: owner/admin build a survey with questions, assign it to respondents,
// respondents answer, owner/admin get an aggregate summary (counts/averages per question). No
// sentiment AI, no scoring model -- every "score" is a plain 0-10 number the respondent typed in
// themselves; the eNPS split below (promoters/passives/detractors) is the standard fixed arithmetic
// formula for that number, not anything inferred or computed by a model.
//
// hr.survey_questions.kind is checked live (CHECK constraint) as one of enps, scale, choice, text;
// hr.survey_answers.score is checked live as 0-10 for both score-bearing kinds (enps and scale share
// one column and one range). Limits below (title 150, question body 300, options <= 12) mirror the
// live CHECK constraints so a bad request is rejected here with a clear message instead of a raw
// database error.

const QUESTION_KINDS = ['enps', 'scale', 'choice', 'text'];
const SCORE_KINDS = ['enps', 'scale'];
const AUDIENCES = ['everyone', 'department', 'location'];
const STATUSES = ['draft', 'open', 'closed'];
const MIN_SCORE = 0;
const MAX_SCORE = 10;
const MAX_TITLE = 150;
const MAX_QUESTION_BODY = 300;
const MAX_CHOICE_OPTIONS = 12;
const MAX_TEXT_ANSWER = 4000;

// Classic eNPS buckets: 0-6 detractor, 7-8 passive, 9-10 promoter.
const ENPS_DETRACTOR_MAX = 6;
const ENPS_PASSIVE_MAX = 8;

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const oneOf = (value, list, message) => {
  if (!list.includes(value)) throw badRequest(message);
  return value;
};

const validateQuestionKind = (value) => oneOf(value, QUESTION_KINDS, `Question type is one of: ${QUESTION_KINDS.join(', ')}`);
const validateAudience = (value) => oneOf(value, AUDIENCES, `Audience is one of: ${AUDIENCES.join(', ')}`);
const validateStatus = (value) => oneOf(value, STATUSES, `Status is one of: ${STATUSES.join(', ')}`);

const validateOptions = (value, kind) => {
  if (kind !== 'choice') return [];
  if (!Array.isArray(value) || !value.length) throw badRequest('A choice question needs at least one option');
  if (value.length > MAX_CHOICE_OPTIONS) throw badRequest(`A choice question allows at most ${MAX_CHOICE_OPTIONS} options`);
  const cleaned = value.map((option) => {
    if (typeof option !== 'string' || !option.trim() || option.trim().length > 200) throw badRequest('Each option needs text, up to 200 characters');
    return option.trim();
  });
  if (new Set(cleaned.map((option) => option.toLowerCase())).size !== cleaned.length) throw badRequest('Options must be unique');
  return cleaned;
};

// One answer, checked against its own question's kind and options. Returns the column values to store.
const validateAnswer = (question, rawAnswer) => {
  const body = rawAnswer && typeof rawAnswer === 'object' ? rawAnswer : {};
  if (SCORE_KINDS.includes(question.kind)) {
    const score = typeof body.score === 'string' && body.score.trim() !== '' ? Number(body.score) : body.score;
    if (!Number.isInteger(score) || score < MIN_SCORE || score > MAX_SCORE) {
      throw badRequest(`Rate "${question.body}" from ${MIN_SCORE} to ${MAX_SCORE}`);
    }
    return { score, choice: null, body: null };
  }
  if (question.kind === 'choice') {
    const choice = typeof body.choice === 'string' ? body.choice.trim() : '';
    if (!question.options.includes(choice)) throw badRequest(`Choose one option for "${question.body}"`);
    return { score: null, choice, body: null };
  }
  // text
  const text = typeof body.body === 'string' ? body.body.trim() : '';
  if (question.required && !text) throw badRequest(`"${question.body}" needs an answer`);
  if (text.length > MAX_TEXT_ANSWER) throw badRequest(`Keep the answer to "${question.body}" under ${MAX_TEXT_ANSWER} characters`);
  return { score: null, choice: null, body: text || null };
};

// Every required question must have a submitted answer; no answer may reference a question outside this survey.
const validateSubmission = (questions, answersByQuestionId) => {
  const byId = new Map(questions.map((question) => [question.id, question]));
  const rows = [];
  for (const [questionId, raw] of answersByQuestionId.entries()) {
    const question = byId.get(questionId);
    if (!question) throw badRequest('That question is not part of this survey');
    rows.push({ question_id: questionId, ...validateAnswer(question, raw) });
  }
  const answered = new Set(answersByQuestionId.keys());
  const missing = questions.filter((question) => question.required && !answered.has(question.id));
  if (missing.length) throw badRequest(`Answer every required question (missing: ${missing.map((question) => question.body).join(', ')})`);
  return rows;
};

// Standard eNPS: % promoters (9-10) minus % detractors (0-6), rounded to a whole number, -100..100.
const enpsBreakdown = (scores) => {
  if (!scores.length) return { promoters: 0, passives: 0, detractors: 0, enps: null };
  let promoters = 0;
  let passives = 0;
  let detractors = 0;
  scores.forEach((score) => {
    if (score <= ENPS_DETRACTOR_MAX) detractors += 1;
    else if (score <= ENPS_PASSIVE_MAX) passives += 1;
    else promoters += 1;
  });
  const total = scores.length;
  const enps = Math.round(((promoters - detractors) / total) * 100);
  return { promoters, passives, detractors, enps };
};

// Aggregate per question: response count, average + (for enps) the promoter/passive/detractor split
// and eNPS score, option counts for choice questions. No per-respondent identity is used or needed.
const summarize = (questions, answers) => {
  const byQuestion = new Map(questions.map((question) => [question.id, []]));
  answers.forEach((answer) => {
    const bucket = byQuestion.get(answer.question_id);
    if (bucket) bucket.push(answer);
  });

  const results = questions.map((question) => {
    const forQuestion = byQuestion.get(question.id) || [];
    const base = { question_id: question.id, body: question.body, kind: question.kind, response_count: forQuestion.length };
    if (SCORE_KINDS.includes(question.kind)) {
      const scores = forQuestion.map((answer) => answer.score).filter((score) => typeof score === 'number');
      const average = scores.length ? Math.round((scores.reduce((sum, score) => sum + score, 0) / scores.length) * 100) / 100 : null;
      const extra = question.kind === 'enps' ? enpsBreakdown(scores) : {};
      return { ...base, average, ...extra };
    }
    if (question.kind === 'choice') {
      const counts = {};
      question.options.forEach((option) => { counts[option] = 0; });
      forQuestion.forEach((answer) => { if (answer.choice && answer.choice in counts) counts[answer.choice] += 1; });
      return { ...base, counts };
    }
    return base; // text: count only, no aggregation of free text
  });

  return { questions: results, total_responses: new Set(answers.map((answer) => answer.response_id)).size };
};

module.exports = {
  QUESTION_KINDS,
  SCORE_KINDS,
  AUDIENCES,
  STATUSES,
  MIN_SCORE,
  MAX_SCORE,
  MAX_TITLE,
  MAX_QUESTION_BODY,
  MAX_CHOICE_OPTIONS,
  MAX_TEXT_ANSWER,
  validateQuestionKind,
  validateAudience,
  validateStatus,
  validateOptions,
  validateAnswer,
  validateSubmission,
  summarize
};
