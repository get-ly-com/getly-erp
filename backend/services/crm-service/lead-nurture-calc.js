// Lead scoring and nurture due-step calc. Pure logic: no database, no network, no sending.
// Score = fit (max 50) + engagement (max 50), 0-100. Every rule that moves the score is returned as a reason.

const DAY_MS = 24 * 60 * 60 * 1000;
const COMPONENT_MAX = 50;
const DECISION_TITLE = /\b(owner|founder|ceo|cfo|coo|director|head|vp|manager)\b/i;
const TARGET_SIZE = { min: 10, max: 500 };
const RECENT_ACTIVITY_DAYS = 14;
const QUIET_DAYS = 90;

const isCount = (value, label) => {
  if (value === undefined || value === null) return 0;
  if (!Number.isFinite(Number(value)) || Number(value) < 0) throw new Error(`${label} must be a count of 0 or more`);
  return Number(value);
};

const present = (value) => typeof value === 'string' && value.trim() !== '';

// Fit: who the lead is. Each rule returns points (0 when it does not apply) and a label.
const FIT_RULES = [
  { id: 'has_email', points: 8, label: 'Has an email address', test: (lead) => present(lead.email) },
  { id: 'has_phone', points: 4, label: 'Has a phone number', test: (lead) => present(lead.phone) },
  { id: 'has_company', points: 5, label: 'Company named', test: (lead) => present(lead.company_name) },
  { id: 'decision_maker', points: 10, label: 'Job title suggests a decision maker', test: (lead) => DECISION_TITLE.test(lead.job_title || '') },
  {
    id: 'target_size', points: 6, label: `Company between ${TARGET_SIZE.min} and ${TARGET_SIZE.max} staff`,
    test: (lead) => Number(lead.employees) >= TARGET_SIZE.min && Number(lead.employees) <= TARGET_SIZE.max
  },
  {
    id: 'target_industry', points: 10, label: 'Industry is one you target',
    test: (lead, options) => (options.target_industries || []).includes(lead.industry)
  },
  {
    id: 'target_country', points: 5, label: 'Country is one you target',
    test: (lead, options) => (options.target_countries || []).includes(lead.country)
  }
];

// Engagement: what the lead has done. Count rules scale with the count up to a limit.
const countRule = (id, perUnit, limit, label) => (signals) => {
  const count = isCount(signals[id], id);
  if (count === 0) return null;
  return { points: Math.min(count, limit) * perUnit, label: label(count) };
};

const ENGAGEMENT_RULES = [
  { id: 'replies', compute: (s) => (isCount(s.replies, 'replies') > 0 ? { points: 20, label: 'Replied to an email' } : null) },
  { id: 'meetings_booked', compute: (s) => (isCount(s.meetings_booked, 'meetings_booked') > 0 ? { points: 15, label: 'Booked a meeting' } : null) },
  { id: 'email_clicks', compute: countRule('email_clicks', 4, 3, (n) => `Clicked ${n} links`) },
  { id: 'email_opens', compute: countRule('email_opens', 1, 5, (n) => `Opened ${n} emails`) },
  { id: 'site_visits_30d', compute: countRule('site_visits_30d', 2, 5, (n) => `Visited the site ${n} times in 30 days`) },
  { id: 'form_submissions', compute: (s) => (isCount(s.form_submissions, 'form_submissions') > 0 ? { points: 8, label: 'Filled in a form' } : null) },
  {
    id: 'recent_activity', compute: (s, now) => {
      const last = activityTime(s.last_activity_at);
      if (last === null) return null;
      const ageDays = (now - last) / DAY_MS;
      if (ageDays <= RECENT_ACTIVITY_DAYS) return { points: 5, label: `Active in the last ${RECENT_ACTIVITY_DAYS} days` };
      if (ageDays >= QUIET_DAYS) return { id: 'gone_quiet', points: -10, label: `No activity for ${QUIET_DAYS} days or more` };
      return null;
    }
  }
];

function activityTime(value) {
  if (value === undefined || value === null || value === '') return null;
  const time = Date.parse(value);
  if (!Number.isFinite(time)) throw new Error('last_activity_at must be a date');
  return time;
}

const clamp = (value, max) => Math.max(0, Math.min(max, value));

const sumComponent = (component, reasons) => {
  const raw = reasons.reduce((total, reason) => total + reason.points, 0);
  return { points: clamp(raw, COMPONENT_MAX), raw };
};

function scoreFit(lead, options) {
  const reasons = FIT_RULES
    .filter((rule) => rule.test(lead, options))
    .map((rule) => ({ component: 'fit', id: rule.id, label: rule.label, points: rule.points }));
  return { ...sumComponent('fit', reasons), reasons };
}

function scoreEngagement(signals, now) {
  const reasons = ENGAGEMENT_RULES
    .map((rule) => {
      const result = rule.compute(signals, now);
      return result && { component: 'engagement', id: result.id || rule.id, ...result };
    })
    .filter(Boolean);
  return { ...sumComponent('engagement', reasons), reasons };
}

// Returns { score, fit, engagement, reasons } where reasons lists every rule that moved the score.
function scoreLead(lead, signals = {}, options = {}) {
  if (!lead || typeof lead !== 'object' || Array.isArray(lead)) throw new Error('lead must be an object');
  const now = options.now ?? Date.now();
  const fit = scoreFit(lead, options);
  const engagement = scoreEngagement(signals, now);
  return {
    score: fit.points + engagement.points,
    fit: { points: fit.points, reasons: fit.reasons },
    engagement: { points: engagement.points, reasons: engagement.reasons },
    reasons: [...fit.reasons, ...engagement.reasons]
  };
}

const validDelay = (step, index) => {
  const delay = Number(step?.delay_days);
  if (step?.delay_days === undefined || step?.delay_days === null || step?.delay_days === '' || !Number.isFinite(delay) || delay < 0) {
    throw new Error(`Step ${index + 1} needs a delay_days of 0 or more`);
  }
  return delay;
};

// A step's delay counts from the step before it, so step n is due at enrolled_at + the sum of delays 0..n.
function stepDueTimes(steps, enrolledAt) {
  let offsetMs = 0;
  return steps.map((step, index) => {
    offsetMs += validDelay(step, index) * DAY_MS;
    return enrolledAt + offsetMs;
  });
}

function stopReason(enrollment) {
  if (enrollment.replied_at) return 'replied';
  if (enrollment.converted_at) return 'converted';
  if (enrollment.status !== 'active') return 'inactive';
  return null;
}

// Returns the steps due now that this lead has not had yet. Each step appears at most once per lead,
// so the caller records sent steps and passes them back as enrollment.sent_step_indexes.
function dueNurtureSteps(steps, enrollment, options = {}) {
  if (!Array.isArray(steps)) throw new Error('steps must be a list');
  const enrolledAt = Date.parse(enrollment?.enrolled_at);
  if (!Number.isFinite(enrolledAt)) throw new Error('enrollment needs enrolled_at');
  const now = options.now ?? Date.now();
  const sent = new Set(enrollment.sent_step_indexes || []);
  const reason = stopReason(enrollment);
  const dueAt = stepDueTimes(steps, enrolledAt);
  const pending = dueAt.map((time, index) => ({ step_index: index, due_at: new Date(time).toISOString(), time }))
    .filter((step) => !sent.has(step.step_index));
  const completed = steps.length > 0 && pending.length === 0 && reason === null;
  if (reason) return { due: [], next: null, stopped_reason: reason, completed: false };
  const due = pending.filter((step) => step.time <= now).map(({ time, ...step }) => step);
  const next = pending.find((step) => step.time > now) || null;
  return { due, next: next && { step_index: next.step_index, due_at: next.due_at }, stopped_reason: null, completed };
}

module.exports = { scoreLead, dueNurtureSteps };
