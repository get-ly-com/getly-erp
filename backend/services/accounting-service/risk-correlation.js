// Risk "correlation" route (Risk Management gap register, "Risk correlation analysis", LOW
// priority). Built as the deterministic, honest version: a shared-category / shared-control
// grouping, not a statistical correlation -- see risk-correlation-calc.js for why. Thin route
// layer over the already-live grc.risk_register(p_tenant) RPC, same shape as risk-heatmap.js.
//
// RLS roles: tenant_members.role is one of owner, admin, accountant, viewer for this tenant
// (enforced by the database, not here) -- grc.must_read allows any member to read.
const { buildCorrelation } = require('./risk-correlation-calc');

module.exports = function riskCorrelation(app, { sendError }) {
  const grc = (req) => req.db.schema('grc');

  app.get('/risk-correlation', async (req, res) => {
    try {
      const { data, error } = await grc(req).rpc('risk_register', { p_tenant: req.tenantId });
      if (error) throw error;
      res.json(buildCorrelation(data?.risks || []));
    } catch (error) {
      sendError(res, error);
    }
  });
};
