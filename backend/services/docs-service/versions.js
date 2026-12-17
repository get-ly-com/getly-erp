// Routes for document versioning (docs schema). docs.upload_start / docs.upload_finish
// and docs.version_approval_start / version_approval_decide / version_approval_cancel /
// version_approval_get already existed live but had no route; docs.version_list is new
// in migration 6412 (a thin read, same style as docs.legal_hold_list).
//
// Same convention as retention.js: the database is the real gate on who can do what.
// docs.upload_finish lets owner/admin/accountant add a version (viewers get a clear
// error from the database); docs.version_approval_start/decide/cancel enforce their own
// rules (an uploader can't approve their own version, decisions must be in order, ...).
// This file only validates shape and forwards the call.
//
// Uploading the file's bytes themselves goes straight from the browser to Supabase
// Storage (bucket docs-files) at the path docs.upload_start returns -- this service
// never sees the file content, only the two RPCs that bracket that upload.
const calc = require('./versions-calc');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

module.exports = function register(app, { sendError }) {
  const docs = (req) => req.db.schema('docs');

  const notFound = (message) => Object.assign(new Error(message), { status: 404 });
  const uuid = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw notFound(message);
    return value;
  };

  const call = async (req, name, params) => {
    const { data, error } = await docs(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw error;
    return data ?? { success: true };
  };

  // Step 1 of adding a version: reserve a storage path for the file the client is about
  // to upload directly to Supabase Storage.
  app.post('/uploads', async (req, res) => {
    try {
      const upload = calc.validateUploadStart(req.body);
      const result = await call(req, 'upload_start', {
        p_name: upload.name,
        p_size: upload.size,
        p_request: upload.request_id ?? null
      });
      res.status(201).json(result);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Step 2: once the file is in Storage, finish it. Giving document_id turns this into
  // a new version of that document (version + 1, a row in docs.versions); leaving it out
  // creates a brand new document instead.
  app.post('/uploads/:uploadId/finish', async (req, res) => {
    try {
      const uploadId = uuid(req.params.uploadId, 'That upload was not found');
      const data = calc.validateUploadFinish(req.body);
      const result = await call(req, 'upload_finish', { p_upload: uploadId, p_data: data });
      res.status(201).json(result);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Version history for a document, newest first.
  app.get('/documents/:documentId/versions', async (req, res) => {
    try {
      const documentId = uuid(req.params.documentId, 'That document was not found');
      res.json(await call(req, 'version_list', { p_document: documentId }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Approval workflow for the document's current version.
  app.get('/documents/:documentId/version-approvals', async (req, res) => {
    try {
      const documentId = uuid(req.params.documentId, 'That document was not found');
      res.json(await call(req, 'version_approval_get', { p_document: documentId }));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/documents/:documentId/version-approvals', async (req, res) => {
    try {
      const documentId = uuid(req.params.documentId, 'That document was not found');
      const approvers = calc.validateApprovers(req.body?.approver_ids);
      const round = await call(req, 'version_approval_start', { p_document: documentId, p_approvers: approvers });
      res.status(201).json({ round });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/documents/:documentId/version-approvals/decide', async (req, res) => {
    try {
      const documentId = uuid(req.params.documentId, 'That document was not found');
      const decision = calc.validateApprovalDecision(req.body);
      const status = await call(req, 'version_approval_decide', {
        p_document: documentId,
        p_approve: decision.approve,
        p_note: decision.note ?? null
      });
      res.json({ status });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/documents/:documentId/version-approvals', async (req, res) => {
    try {
      const documentId = uuid(req.params.documentId, 'That document was not found');
      await call(req, 'version_approval_cancel', { p_document: documentId });
      res.json({ status: 'cancelled' });
    } catch (error) {
      sendError(res, error);
    }
  });
};
