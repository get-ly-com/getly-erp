// Routes for electronic signature requests (docs schema, migration 6411 adds
// docs.sign_record_signature; everything else -- docs.sign_create, sign_send, sign_list,
// sign_get, sign_cancel, sign_remind, sign_set_verification, sign_verification_list,
// sign_template_save, sign_template_delete -- already existed live but had no route).
//
// Same convention as retention.js: the database is the real gate on who can do what.
// docs.require_editor (owner/admin/accountant) guards every one of these functions; this
// file only validates shape and forwards the call, it never widens access the database
// would refuse.
//
// Scope note: this is a data-recording action, not a live signature pad or a crypto
// e-signature provider. "Signing" here means POST /sign-requests/:id/signers/:signerId/record
// -- a tenant user recording that a signature happened outside this app (a scanned
// wet-ink copy, a verbal confirmation, a notarised copy, ...) and its reference/hash.
// The real signer-facing portal (docs.sign_open / sign_submit / sign_decline / the
// token-based identity-check flow) is unauthenticated by design and is out of scope for
// this wave -- it would need its own public routes outside the tenant/auth middleware.
const calc = require('./sign-calc');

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

  // Create a signing request, either from a template (which supplies its own signer
  // roles and field layout) or ad-hoc against a document with signers given here.
  app.post('/sign-requests', async (req, res) => {
    try {
      const request = calc.validateSignRequest(req.body);
      const id = await call(req, 'sign_create', { p_data: request });
      res.status(201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/sign-requests', async (req, res) => {
    try {
      res.json(await call(req, 'sign_list', {}));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Full detail: signers and their status, fields, and the event history.
  app.get('/sign-requests/:requestId', async (req, res) => {
    try {
      const requestId = uuid(req.params.requestId, 'That signing request was not found');
      res.json(await call(req, 'sign_get', { p_request: requestId }));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/sign-requests/:requestId/send', async (req, res) => {
    try {
      const requestId = uuid(req.params.requestId, 'That signing request was not found');
      await call(req, 'sign_send', { p_request: requestId });
      res.json({ status: 'sent' });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/sign-requests/:requestId/cancel', async (req, res) => {
    try {
      const requestId = uuid(req.params.requestId, 'That signing request was not found');
      const reason = calc.validateCancelReason(req.body?.reason);
      await call(req, 'sign_cancel', { p_request: requestId, p_reason: reason ?? null });
      res.json({ status: 'cancelled' });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/sign-requests/:requestId/signers/:signerId/remind', async (req, res) => {
    try {
      const requestId = uuid(req.params.requestId, 'That signing request was not found');
      const signerId = uuid(req.params.signerId, 'That signer was not found');
      res.json(await call(req, 'sign_remind', { p_request: requestId, p_signer: signerId }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Record that a signer's signature happened outside this app -- a scanned wet-ink
  // copy, a notarised document, a verbal confirmation taken down by staff. Advances the
  // sequential order and completes the request the same way a real portal signature
  // would, but never implies cryptographic proof: it only records who, when, and how.
  app.post('/sign-requests/:requestId/signers/:signerId/record', async (req, res) => {
    try {
      const requestId = uuid(req.params.requestId, 'That signing request was not found');
      const signerId = uuid(req.params.signerId, 'That signer was not found');
      const recorded = calc.validateRecordedSignature(req.body);
      const result = await call(req, 'sign_record_signature', {
        p_request: requestId,
        p_signer: signerId,
        p_reference: recorded.reference,
        p_hash: recorded.hash
      });
      res.status(201).json(result);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Identity-check settings per signer position (none, or an emailed code) and the
  // verification status lookup for a request.
  app.put('/sign-requests/:requestId/signers/:position/verification', async (req, res) => {
    try {
      const requestId = uuid(req.params.requestId, 'That signing request was not found');
      const { position, method } = calc.validateVerificationMethod(req.params.position, req.body?.method);
      await call(req, 'sign_set_verification', { p_request: requestId, p_position: position, p_method: method });
      res.json({ status: 'saved' });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/sign-requests/:requestId/verification', async (req, res) => {
    try {
      const requestId = uuid(req.params.requestId, 'That signing request was not found');
      res.json(await call(req, 'sign_verification_list', { p_request: requestId }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Templates: save the current request's signer roles and field layout for reuse,
  // or remove a saved template.
  app.post('/sign-requests/:requestId/save-as-template', async (req, res) => {
    try {
      const requestId = uuid(req.params.requestId, 'That signing request was not found');
      const name = (req.body?.name || '').toString().trim().slice(0, 120);
      if (!name) return sendError(res, Object.assign(new Error('Give the template a name'), { status: 400 }));
      const id = await call(req, 'sign_template_save', { p_request: requestId, p_data: { name, roles: req.body?.roles } });
      res.status(201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/sign-templates/:templateId', async (req, res) => {
    try {
      const templateId = uuid(req.params.templateId, 'That template was not found');
      await call(req, 'sign_template_delete', { p_template: templateId });
      res.json({ status: 'deleted' });
    } catch (error) {
      sendError(res, error);
    }
  });
};
