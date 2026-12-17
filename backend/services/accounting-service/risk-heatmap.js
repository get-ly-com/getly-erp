// Risk heat map (Risk Management gap register, MEDIUM priority, migration: none -- see
// risk-heatmap-calc.js for why). Thin route layer over the already-live grc.risks schema and
// its already-live grc.risk_register(p_tenant) RPC. grc.must_read (called inside
// risk_register) already enforces that only a tenant member may read it, so this layer only
// buckets the result into a 5x5 heat map and keeps route shapes consistent with the rest of
// this service.
//
// RLS roles: tenant_members.role is one of owner, admin, accountant, viewer for this tenant
// (enforced by the database, not here) -- grc.must_read allows any member to read.
const { buildHeatmap } = require('./risk-heatmap-calc');

module.exports = function riskHeatmap(app, { sendError }) {
  const grc = (req) => req.db.schema('grc');

  // 5x5 likelihood x impact grid of the risk register, bucketed by inherent or residual score
  // (?basis=inherent|residual, default residual) and by status (?status=open|closed|all,
  // default open), with a count and the risks plotted in each cell.
  app.get('/risk-heatmap', async (req, res) => {
    try {
      const { data, error } = await grc(req).rpc('risk_register', { p_tenant: req.tenantId });
      if (error) throw error;
      res.json(buildHeatmap(data?.risks || [], req.query || {}));
    } catch (error) {
      sendError(res, error);
    }
  });
};
