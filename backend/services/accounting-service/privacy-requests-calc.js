// Pure rules for the data-subject privacy-request tracker (grc.privacy_requests, wired for the
// first time by migration 6432 -- see its header for why this table, and not the richer, also-
// unwired grc.dsar_requests, is the one this build covers).
const KINDS = ['access', 'delete', 'correct'];
const STATUSES = ['open', 'in_progress', 'completed', 'rejected'];
const MAX_NAME = 200;
const MAX_EMAIL = 200;
const MAX_PHONE = 50;
const MAX_NOTES = 4000;
const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

const trimmed = (value) => (value === undefined || value === null ? '' : String(value).trim());

const isValidDate = (value) => value === undefined || value === null || value === '' || (DATE_RE.test(value) && !Number.isNaN(Date.parse(value)));

// Returns a list of error messages for a log/edit submission; an empty list means it is valid.
const validateRequest = ({ kind, subjectName, subjectEmail, subjectPhone, receivedOn, dueOn, notes } = {}) => {
  const errors = [];
  if (kind !== undefined && kind !== null && kind !== '' && !KINDS.includes(kind)) {
    errors.push(`kind must be one of: ${KINDS.join(', ')}`);
  }
  const name = trimmed(subjectName);
  if (!name) errors.push('subject_name is required');
  else if (name.length > MAX_NAME) errors.push(`subject_name must be at most ${MAX_NAME} characters`);

  if (trimmed(subjectEmail).length > MAX_EMAIL) errors.push(`subject_email must be at most ${MAX_EMAIL} characters`);
  if (trimmed(subjectPhone).length > MAX_PHONE) errors.push(`subject_phone must be at most ${MAX_PHONE} characters`);
  if (trimmed(notes).length > MAX_NOTES) errors.push(`notes must be at most ${MAX_NOTES} characters`);

  if (!isValidDate(receivedOn)) errors.push('received_on must be a valid date (YYYY-MM-DD)');
  if (!isValidDate(dueOn)) errors.push('due_on must be a valid date (YYYY-MM-DD)');
  if (isValidDate(receivedOn) && isValidDate(dueOn) && receivedOn && dueOn && dueOn < receivedOn) {
    errors.push('due_on cannot be before received_on');
  }
  return errors;
};

// Returns a list of error messages for a status change; an empty list means it is valid.
const validateStatus = ({ status } = {}) => (STATUSES.includes(status) ? [] : [`status must be one of: ${STATUSES.join(', ')}`]);

// A request is overdue once its due date has passed and it has not been closed out -- mirrors
// grc.privacy_request_overdue's own definition, for any client-side display that wants it without
// a second round trip to that RPC.
const isOverdue = (request, todayIso) => Boolean(request && request.due_on && request.due_on <= todayIso && !['completed', 'rejected'].includes(request.status));

module.exports = { KINDS, STATUSES, MAX_NAME, MAX_EMAIL, MAX_PHONE, MAX_NOTES, validateRequest, validateStatus, isOverdue };
