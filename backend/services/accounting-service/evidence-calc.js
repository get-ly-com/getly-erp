// Pure rules for the generic evidence-attachment layer (migration 6395, compliance.evidence_attachments).
// Evidence attaches to either an audit engagement step or a SOX control test sample; this module
// holds the allowed subject types and the checks that do not need the database.
const SUBJECT_TYPES = ['audit_engagement_step', 'sox_control_sample'];

const MAX_FILE_PATH = 1000;
const MAX_FILE_NAME = 300;
const MAX_DESCRIPTION = 2000;

// This table stores a reference to a file that already lives somewhere else, not an upload, so the
// one thing worth guarding here is a path that climbs out of its own folder with a ".." segment.
const hasPathTraversal = (value) => String(value).split(/[\\/]+/).some((part) => part === '..');

// Returns a list of error messages; an empty list means the input is valid.
const validateEvidence = ({ subjectType, filePath, fileName, description } = {}) => {
  const errors = [];

  if (!SUBJECT_TYPES.includes(subjectType)) {
    errors.push(`subject_type must be one of: ${SUBJECT_TYPES.join(', ')}`);
  }

  const trimmedPath = filePath === undefined || filePath === null ? '' : String(filePath).trim();
  if (!trimmedPath) {
    errors.push('file_path is required');
  } else if (trimmedPath.length > MAX_FILE_PATH) {
    errors.push(`file_path must be at most ${MAX_FILE_PATH} characters`);
  } else if (hasPathTraversal(trimmedPath)) {
    errors.push('file_path must not contain ".." segments');
  }

  const trimmedName = fileName === undefined || fileName === null ? '' : String(fileName).trim();
  if (!trimmedName) {
    errors.push('file_name is required');
  } else if (trimmedName.length > MAX_FILE_NAME) {
    errors.push(`file_name must be at most ${MAX_FILE_NAME} characters`);
  }

  if (description !== undefined && description !== null && String(description).length > MAX_DESCRIPTION) {
    errors.push(`description must be at most ${MAX_DESCRIPTION} characters`);
  }

  return errors;
};

module.exports = { SUBJECT_TYPES, MAX_FILE_PATH, MAX_FILE_NAME, MAX_DESCRIPTION, validateEvidence, hasPathTraversal };
