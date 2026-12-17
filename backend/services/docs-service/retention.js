// Routes for document retention policies and legal holds (docs schema, migration 6378).
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client),
// same convention as hr-service. The database is the real gate on who can do what --
// docs.retention_save/retention_delete allow owner/admin/accountant, docs.retention_apply
// and the legal-hold functions are owner/admin only -- this file only validates shape and
// forwards the call, it never widens access the database would refuse.
const calc = require('./retention-calc');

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

  // Retention rules: define/list/remove a "keep for N years" policy per tag or workspace.
  app.post('/retention-rules', async (req, res) => {
    try {
      const rule = calc.validateRetentionRule(req.body);
      const id = await call(req, 'retention_save', { p_rule: req.body?.id || null, p_data: rule });
      res.status(201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/retention-rules/:ruleId', async (req, res) => {
    try {
      const ruleId = uuid(req.params.ruleId, 'That rule was not found');
      res.json({ status: await call(req, 'retention_delete', { p_rule: ruleId }) });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Eligible-for-review preview: never deletes. Returns everything a rule would match,
  // split into what is actually ready to confirm and what a hold/checkout/approval blocks.
  app.get('/retention-rules/:ruleId/due', async (req, res) => {
    try {
      const ruleId = uuid(req.params.ruleId, 'That rule was not found');
      const due = await call(req, 'retention_due', { p_rule: ruleId });
      res.json(calc.summarizeDue(due));
    } catch (error) {
      sendError(res, error);
    }
  });

  // The only step that deletes anything, and only after a person calls it explicitly
  // (nothing in this service runs it on a schedule). Soft-delete: docs.document_restore
  // can undo it.
  app.post('/retention-rules/:ruleId/apply', async (req, res) => {
    try {
      const ruleId = uuid(req.params.ruleId, 'That rule was not found');
      const count = await call(req, 'retention_apply', { p_rule: ruleId });
      res.json({ deleted_count: count });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Legal holds: pause the retention clock for a document under litigation or audit.
  app.get('/legal-holds', async (req, res) => {
    try {
      res.json(await call(req, 'legal_hold_list', {}));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/documents/:documentId/legal-hold', async (req, res) => {
    try {
      const documentId = uuid(req.params.documentId, 'That document was not found');
      const reason = calc.validateHoldReason(req.body?.reason);
      const id = await call(req, 'legal_hold_set', { p_document: documentId, p_reason: reason });
      res.status(201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/documents/:documentId/legal-hold', async (req, res) => {
    try {
      const documentId = uuid(req.params.documentId, 'That document was not found');
      res.json({ status: await call(req, 'legal_hold_release', { p_document: documentId }) });
    } catch (error) {
      sendError(res, error);
    }
  });
};
