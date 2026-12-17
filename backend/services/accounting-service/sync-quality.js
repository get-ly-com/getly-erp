// Data sync quality-check routes (gap register category 52, "Data quality checks"). The actual rule
// storage, per-record issue log and reporting rollup live in Postgres (migration
// 6405_sync_data_quality_checks.sql: planning.sync_quality_rules / sync_quality_issues /
// sync_quality_rule_save / sync_quality_rule_delete / sync_quality_summary); this file only validates
// input and calls those RPCs, the same shape sox-controls.js already uses for compliance.sox_controls.
const { validateRule } = require('./sync-quality-calc');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

module.exports = function registerSyncQuality(app, { sendError }) {
  const planning = (req) => req.db.schema('planning');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  // planning's own gate functions raise plain messages (sync_role: "Only the owner and admins can
  // manage data sync"; sync_quality_summary: "Not found" for a non-member). Both arrive as Postgres
  // error P0001; treat a message ending in "not found" as 404 and anything else as 403, mirroring
  // sox-controls.js's fromRpcError.
  const fromRpcError = (error) => {
    if (error?.code === 'P0001') {
      const status = /not found$/i.test(error.message || '') ? 404 : 403;
      return Object.assign(new Error(error.message), { status });
    }
    return error;
  };

  const callRpc = async (req, name, params = {}) => {
    const { data, error } = await planning(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw fromRpcError(error);
    return data;
  };

  const requireId = (value, label = 'id') => {
    if (!UUID.test(value || '')) throw badRequest(`Invalid ${label}`);
    return value;
  };

  // Read side: active rules for a job (or every job) plus issue counts and the 50 most recent issues.
  app.get('/sync/quality', async (req, res) => {
    try {
      const jobId = req.query && req.query.job_id ? requireId(req.query.job_id, 'job_id') : null;
      const data = await callRpc(req, 'sync_quality_summary', { p_job: jobId });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Create, replace or retire one quality rule for a job. Gated to owner/admin inside
  // planning.sync_role() -- this route does not duplicate that check, only input shape.
  app.post('/sync/quality/rules', async (req, res) => {
    try {
      const body = req.body || {};
      const jobId = requireId(body.job_id, 'job_id');
      const errors = validateRule(body);
      if (errors.length) throw badRequest(errors.join('; '));
      const data = await callRpc(req, 'sync_quality_rule_save', {
        p_job: jobId,
        p_field: String(body.field).trim(),
        p_rule_type: body.rule_type,
        p_rule_value: body.rule_value !== undefined && body.rule_value !== null ? String(body.rule_value) : null,
        p_active: body.active !== false,
      });
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/sync/quality/rules/:id', async (req, res) => {
    try {
      const id = requireId(req.params.id, 'rule id');
      await callRpc(req, 'sync_quality_rule_delete', { p_rule: id });
      res.status(204).end();
    } catch (error) {
      sendError(res, error);
    }
  });
};
