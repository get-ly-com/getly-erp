// Document versioning: pure helpers, no I/O. Same input, same output.
//
// Creating a new version reuses the upload flow that already existed live
// (docs.upload_start / docs.upload_finish, migration predates this one) -- passing an
// existing document_id to upload_finish bumps documents.version and inserts a row into
// docs.versions, exactly what "add a new version of this document" means here. This
// file only validates what a person/client types before it reaches those RPCs, or the
// new docs.version_list / docs.version_approval_* functions (the latter already existed
// live too).

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const trimmed = (value, max) => {
  if (value === null || value === undefined) return '';
  return String(value).trim().slice(0, max);
};

const MAX_UPLOAD_BYTES = 20 * 1024 * 1024;

// Starting an upload needs a name and a size the database would also accept -- this
// lets a form fail fast instead of round-tripping to find out the file is too large.
const validateUploadStart = (input = {}) => {
  const name = trimmed(input.name, 200);
  if (!name) throw badRequest('Give the file a name');

  const size = Number(input.size);
  if (!Number.isInteger(size) || size <= 0 || size > MAX_UPLOAD_BYTES) {
    throw badRequest('Files can be up to 20 MB');
  }

  return { name, size, request_id: trimmed(input.request_id, 36) || undefined };
};

// Finishing an upload against an existing document_id is what creates a new version;
// with no document_id it creates a brand new document instead -- both go through the
// same docs.upload_finish RPC, so this only shapes what a client may send.
const validateUploadFinish = (input = {}) => ({
  document_id: trimmed(input.document_id, 36) || undefined,
  workspace_id: trimmed(input.workspace_id, 36) || undefined,
  folder_id: trimmed(input.folder_id, 36) || undefined,
  name: trimmed(input.name, 200) || undefined,
  sha256: trimmed(input.sha256, 64) || undefined,
  note: trimmed(input.note, 300) || undefined,
  tags: Array.isArray(input.tags) ? input.tags.slice(0, 12).map((t) => trimmed(t, 30)) : undefined,
  request_id: trimmed(input.request_id, 36) || undefined,
  record_type: trimmed(input.record_type, 40) || undefined,
  record_id: trimmed(input.record_id, 36) || undefined
});

// Starting an approval round needs 1-10 distinct approvers -- the database enforces this
// too (and that the uploader can't approve their own version), this just fails fast.
const validateApprovers = (input) => {
  const approvers = Array.isArray(input) ? input : [];
  if (approvers.length < 1 || approvers.length > 10) throw badRequest('Pick 1 to 10 approvers');
  const unique = new Set(approvers);
  if (unique.size !== approvers.length) throw badRequest('Each approver can appear once');
  return approvers;
};

const validateApprovalDecision = (input = {}) => {
  const approve = Boolean(input.approve);
  const note = trimmed(input.note, 1000);
  if (!approve && !note) throw badRequest('Say what needs to change');
  return { approve, note: note || undefined };
};

module.exports = { validateUploadStart, validateUploadFinish, validateApprovers, validateApprovalDecision };
