// Access certification automation routes. Rules live in ./access-cert-calc.js; this file validates
// input and calls the compliance.* RPCs from migration 6400 (NOT yet applied live).
//
// GET  /access-certification/overdue                -- owner, admin, accountant, viewer (read-only)
// POST /access-certification/:userId/certify        -- owner, admin only (enforced in the RPC)
// POST /access-certification/overdue/alerts/run      -- owner, admin only (enforced in the RPC)
const { rankOverdue } = require('./access-cert-calc');

const todayIso = () => new Date().toISOString().slice(0, 10);

module.exports = function registerAccessCertification(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('compliance');

  // compliance.*'s SECURITY DEFINER functions raise plain messages (see migration 6393/6400): a
  // role refusal and a missing row both come back as Postgres error P0001. Treat "not found" as 404
  // and anything else (role refusals) as 400, mirroring sox-controls.js's fromRpcError.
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

  const requireUserId = (value) => {
    if (!UUID.test(value || '')) throw Object.assign(new Error('Invalid member id'), { status: 400 });
    return value;
  };

  // Who is overdue for certification right now, most-overdue-first.
  app.get('/access-certification/overdue', async (req, res) => {
    try {
      const rows = await callRpc(req, 'access_certification_overdue');
      res.json(rankOverdue(rows || [], todayIso()));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Certifies one member's current access. The RPC itself enforces owner/admin-only and
  // not-self -- this route does not duplicate that check.
  app.post('/access-certification/:userId/certify', async (req, res) => {
    try {
      const userId = requireUserId(req.params.userId);
      const data = await callRpc(req, 'access_certify', { p_user: userId });
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Runs the overdue-certification notification sweep for this tenant right now, instead of
  // waiting for the nightly cron job (compliance.access_cert_alerts(), migration 6400). Gated to
  // owner/admin inside compliance.access_cert_alerts_run() -- this route does not duplicate it.
  app.post('/access-certification/overdue/alerts/run', async (req, res) => {
    try {
      const summary = await callRpc(req, 'access_cert_alerts_run');
      res.json(summary);
    } catch (error) {
      sendError(res, error);
    }
  });
};
