// Data-subject privacy-request tracker routes (grc.privacy_requests). Migration 6432 gives the
// table its first write path (grc.save_privacy_request / grc.set_privacy_request_status) and
// overdue detection (grc.privacy_request_overdue / grc.privacy_request_alerts_run), all owner/
// admin only -- narrower than grc.dpias' processing_manager gate, because every row here carries
// one named individual's request details. This file only gives those RPCs a route.
//
// GET  /privacy/requests                       -- owner/admin only (grc.privacy_request_list)
// GET  /privacy/requests/overdue                -- owner/admin only (grc.privacy_request_overdue)
// POST /privacy/requests                        -- log a new request; owner/admin only
// PUT  /privacy/requests/:id                     -- edit a request; owner/admin only
// POST /privacy/requests/:id/status              -- move open -> in_progress -> completed/rejected
// POST /privacy/requests/overdue/alerts/run       -- run the overdue-notify sweep now
const { validateRequest, validateStatus } = require('./privacy-requests-calc');

module.exports = function registerPrivacyRequests(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('grc');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const requireId = (value, what) => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${what} id`);
    return value;
  };

  // grc.*'s SECURITY DEFINER functions here raise a plain message (Postgres error P0001) for both
  // a role refusal and a missing row -- the same split sox-controls.js/mobile-sync.js already use.
  const fromRpcError = (error) => {
    if (error?.code === 'P0001') {
      const status = /not found$/i.test(error.message || '') ? 404 : 400;
      return Object.assign(new Error(error.message), { status });
    }
    return error;
  };

  const callRpc = async (req, name, params = {}) => {
    const { data, error } = await schema(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw fromRpcError(error);
    return data;
  };

  const toRequestPayload = (body) => ({
    kind: body.kind, subject_name: body.subject_name, subject_email: body.subject_email,
    subject_phone: body.subject_phone, received_on: body.received_on, due_on: body.due_on, notes: body.notes,
  });

  app.get('/privacy/requests', async (req, res) => {
    try {
      res.json(await callRpc(req, 'privacy_request_list'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.get('/privacy/requests/overdue', async (req, res) => {
    try {
      res.json(await callRpc(req, 'privacy_request_overdue'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/privacy/requests', async (req, res) => {
    try {
      const body = req.body || {};
      const errors = validateRequest({
        kind: body.kind, subjectName: body.subject_name, subjectEmail: body.subject_email,
        subjectPhone: body.subject_phone, receivedOn: body.received_on, dueOn: body.due_on, notes: body.notes,
      });
      if (errors.length) throw badRequest(errors.join('; '));
      const id = await callRpc(req, 'save_privacy_request', { p_id: null, p_data: toRequestPayload(body) });
      res.status(201).json({ id });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/privacy/requests/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'privacy request');
      const body = req.body || {};
      const errors = validateRequest({
        kind: body.kind, subjectName: body.subject_name, subjectEmail: body.subject_email,
        subjectPhone: body.subject_phone, receivedOn: body.received_on, dueOn: body.due_on, notes: body.notes,
      });
      if (errors.length) throw badRequest(errors.join('; '));
      const savedId = await callRpc(req, 'save_privacy_request', { p_id: id, p_data: toRequestPayload(body) });
      res.json({ id: savedId });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/privacy/requests/:id/status', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'privacy request');
      const body = req.body || {};
      const errors = validateStatus({ status: body.status });
      if (errors.length) throw badRequest(errors.join('; '));
      const savedId = await callRpc(req, 'set_privacy_request_status', { p_id: id, p_status: body.status, p_findings: body.findings ?? null });
      res.json({ id: savedId });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/privacy/requests/overdue/alerts/run', async (req, res) => {
    try {
      res.json(await callRpc(req, 'privacy_request_alerts_run'));
    } catch (error) {
      sendError(res, error);
    }
  });
};
