// E-signature: pure helpers, no I/O. Same input, same output.
//
// The database (docs.sign_create / sign_send / sign_get / sign_cancel / sign_remind /
// sign_set_verification / sign_verification_list / sign_record_signature, migration 6412)
// is the source of truth for who can do what to a signing request -- this file only
// validates shape before a call reaches an RPC, same convention as retention-calc.js.
// It never signs anything itself and never talks to the database.

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const trimmed = (value, max) => {
  if (value === null || value === undefined) return '';
  return String(value).trim().slice(0, max);
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const SHA256 = /^[0-9a-f]{64}$/i;

// A request is built either from a template (template_id) or an ad-hoc document
// (document_id) -- never neither, never both left ambiguous about which signers to use.
const validateSignRequest = (input = {}) => {
  const templateId = trimmed(input.template_id, 36) || null;
  const documentId = trimmed(input.document_id, 36) || null;
  if (templateId && !UUID.test(templateId)) throw badRequest('That template was not found');
  if (documentId && !UUID.test(documentId)) throw badRequest('That document was not found');
  if (!templateId && !documentId) throw badRequest('Pick a template or a document to sign');

  const signers = Array.isArray(input.signers) ? input.signers : [];
  if (!templateId && signers.length === 0) throw badRequest('Add at least one signer');
  if (signers.length > 10) throw badRequest('Add up to 10 signers');
  for (const signer of signers) {
    const name = trimmed(signer?.name, 120);
    if (!name) throw badRequest('Give every signer a name');
    if (signer?.email && !EMAIL.test(trimmed(signer.email, 200))) {
      throw badRequest(`Check the email address for ${name}`);
    }
  }

  const fields = Array.isArray(input.fields) ? input.fields : [];
  if (fields.length > 300) throw badRequest('Add up to 300 fields');

  return {
    template_id: templateId,
    document_id: documentId,
    title: trimmed(input.title, 200) || undefined,
    message: trimmed(input.message, 2000) || undefined,
    sequential: input.sequential === undefined ? undefined : Boolean(input.sequential),
    signers: signers.map((signer) => ({
      name: trimmed(signer.name, 120),
      email: trimmed(signer.email, 200),
      phone: trimmed(signer.phone, 40)
    })),
    fields,
    record_type: trimmed(input.record_type, 40) || undefined,
    record_id: trimmed(input.record_id, 36) || undefined,
    send: Boolean(input.send)
  };
};

const validateCancelReason = (value) => {
  const reason = trimmed(value, 1000);
  return reason || undefined;
};

const validateVerificationMethod = (position, method) => {
  const pos = Number(position);
  if (!Number.isInteger(pos) || pos < 1 || pos > 10) throw badRequest('Pick a signer');
  if (method !== 'none' && method !== 'email') throw badRequest('Choose no check or an emailed code');
  return { position: pos, method };
};

// A manually-recorded signature needs to say how it was captured (wet-ink scan, a phone
// call, a notarised copy, ...) and, if a hash is given, it must look like a real SHA-256.
const validateRecordedSignature = (input = {}) => {
  const reference = trimmed(input.reference, 300);
  if (!reference) throw badRequest('Say how this signature was captured (for example, a scanned wet-ink copy or a verbal confirmation)');

  const hash = trimmed(input.hash, 64) || null;
  if (hash && !SHA256.test(hash)) throw badRequest('The hash must be a 64-character SHA-256 in hex');

  return { reference, hash };
};

module.exports = {
  validateSignRequest,
  validateCancelReason,
  validateVerificationMethod,
  validateRecordedSignature
};
