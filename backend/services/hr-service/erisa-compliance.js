// ERISA benefits-compliance deadline routes. Rules live in ./erisa-compliance-calc.js; this file
// validates input, calls the compliance.erisa_* functions (migration 6413) and shapes the response.
// Mirrors accounting-service/sox-controls.js's overdue-automation routes (GET .../overdue,
// POST .../overdue/alerts/run), plus one route the SOX version does not need: marking a notice sent,
// because an ERISA notice has no "test run" to insert that would otherwise clear its due date.
const { NOTICE_TYPES, rankOverdue } = require('./erisa-compliance-calc');

const todayIso = () => new Date().toISOString().slice(0, 10);

module.exports = function registerErisaCompliance(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('compliance');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  // compliance.erisa_* raise plain messages on a role refusal (P0001), same convention as
  // compliance.sox_control_alerts_run -- see sox-controls.js's fromRpcError for the precedent.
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

  // Read side: SPD and COBRA notices past their due date right now, ranked most-overdue-first.
  app.get('/benefits/erisa-compliance/overdue', async (req, res) => {
    try {
      const rows = await callRpc(req, 'erisa_notices_overdue');
      res.json(rankOverdue(rows || [], todayIso()));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Runs the overdue-notice sweep for this tenant right now, instead of waiting for the nightly cron
  // job (compliance.erisa_alerts_all(), migration 6413). Gated to owner/admin inside
  // compliance.erisa_alerts_run() -- this route does not duplicate that check.
  app.post('/benefits/erisa-compliance/overdue/alerts/run', async (req, res) => {
    try {
      const summary = await callRpc(req, 'erisa_alerts_run');
      res.json(summary);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Marks one notice as actually distributed, so it stops showing up as overdue. notice_type is
  // 'spd' or 'cobra'; source_id is the enrollment id (spd) or offboarding id (cobra) the GET route
  // returned as source_id.
  app.post('/benefits/erisa-compliance/notices/mark-sent', async (req, res) => {
    try {
      const noticeType = String(req.body?.notice_type || '');
      const sourceId = String(req.body?.source_id || '');
      if (!NOTICE_TYPES.includes(noticeType)) throw badRequest('notice_type must be spd or cobra');
      if (!UUID.test(sourceId)) throw badRequest('Invalid source_id');
      const row = await callRpc(req, 'erisa_notice_mark_sent', { p_notice_type: noticeType, p_source_id: sourceId });
      res.status(201).json(row);
    } catch (error) {
      sendError(res, error);
    }
  });
};
