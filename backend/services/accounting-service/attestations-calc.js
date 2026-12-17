// Pure rules for the generic compliance attestation workflow (grc.attestations /
// grc.attestation_responses). This is the first real CRUD/workflow layer for those two tables,
// and it closes three duplicate gap-register lines at once: "Compliance certification tracking"
// (category 41, MEDIUM), "Compliance certification" (category 44 SOX, MEDIUM), and the
// compliance-attestation half of what sits next to access-certification (migration 6400, wave
// 10) -- that migration certifies a tenant_members row's access; this one lets someone attest to
// a written statement ("our Q3 SOX controls were operating effectively", "this vendor's data
// handling meets our policy"), optionally tied to one grc.controls row.
//
// grc.attestations has no assignee/owner column: it is a tenant-wide request that any member who
// can read it (every tenant_members row, per the live attestations_member_read policy) may answer
// for themselves. grc.attestation_responses.user_id is the one unique thing per (attestation_id,
// user_id) -- the responder IS the assignee, the opposite of access-certification's
// not-self-certify rule, because this data is a first-person attestation, not someone else
// reviewing your access.
const MAX_TITLE = 300;
const MAX_STATEMENT = 4000;
const MAX_PERIOD = 100;
const MAX_COMMENT = 2000;

// Matches the live CHECK constraint on grc.attestation_responses.answer, minus the 'pending'
// default: a caller submits a decision, it never arrives already pending.
const ANSWERS = ['confirmed', 'exception'];

const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

const trimmed = (value) => (value === undefined || value === null ? '' : String(value).trim());

// Returns a list of error messages; an empty list means the input is valid.
const validateAttestation = ({ title, statement, period, dueOn } = {}) => {
  const errors = [];
  const t = trimmed(title);
  const s = trimmed(statement);
  const p = trimmed(period);

  if (!t) errors.push('title is required');
  else if (t.length > MAX_TITLE) errors.push(`title must be at most ${MAX_TITLE} characters`);

  if (!s) errors.push('statement is required');
  else if (s.length > MAX_STATEMENT) errors.push(`statement must be at most ${MAX_STATEMENT} characters`);

  if (p.length > MAX_PERIOD) errors.push(`period must be at most ${MAX_PERIOD} characters`);

  if (dueOn !== undefined && dueOn !== null && dueOn !== '') {
    if (!DATE_RE.test(dueOn) || Number.isNaN(Date.parse(dueOn))) errors.push('due_on must be a valid date (YYYY-MM-DD)');
  }

  return errors;
};

// Returns a list of error messages for a response submission; an empty list means it is valid.
// Declining (answer = exception) must carry a note -- the whole point of attesting to an
// exception is saying why, mirroring audit_comments' own non-empty-body requirement.
const validateResponse = ({ answer, comment } = {}) => {
  const errors = [];
  const a = trimmed(answer);
  const c = trimmed(comment);

  if (!ANSWERS.includes(a)) errors.push(`answer must be one of: ${ANSWERS.join(', ')}`);
  if (c.length > MAX_COMMENT) errors.push(`comment must be at most ${MAX_COMMENT} characters`);
  if (a === 'exception' && !c) errors.push('comment is required when declining (answer = exception)');

  return errors;
};

// An attestation itself is overdue once its due date has passed -- mirroring
// compliance.sox_control_overdue's control-level (not per-user) notion of overdue, the only shape
// these columns support: there is no assignee list to check off, only a due_on on the request.
const isOverdue = (attestation, todayIso) => Boolean(attestation && attestation.due_on && attestation.due_on < todayIso);

module.exports = {
  MAX_TITLE,
  MAX_STATEMENT,
  MAX_PERIOD,
  MAX_COMMENT,
  ANSWERS,
  validateAttestation,
  validateResponse,
  isOverdue,
};
