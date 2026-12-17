// Pure rules for the audit-collaboration layer (migration 6401, compliance.audit_comments).
// A comment attaches to either a whole audit engagement or one of its steps; this module holds the
// allowed subject types and the checks that do not need the database.
const SUBJECT_TYPES = ['audit_engagement', 'audit_engagement_step'];

const MAX_BODY = 4000;

// Returns a list of error messages; an empty list means the input is valid.
const validateComment = ({ subjectType, body } = {}) => {
  const errors = [];

  if (!SUBJECT_TYPES.includes(subjectType)) {
    errors.push(`subject_type must be one of: ${SUBJECT_TYPES.join(', ')}`);
  }

  const trimmedBody = body === undefined || body === null ? '' : String(body).trim();
  if (!trimmedBody) {
    errors.push('body is required');
  } else if (trimmedBody.length > MAX_BODY) {
    errors.push(`body must be at most ${MAX_BODY} characters`);
  }

  return errors;
};

module.exports = { SUBJECT_TYPES, MAX_BODY, validateComment };
