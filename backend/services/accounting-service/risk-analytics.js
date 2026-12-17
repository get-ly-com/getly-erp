// Risk analytics rollup route (Risk Management gap register, "Risk analytics AI", MEDIUM
// priority). Thin route layer over the already-live grc.risks schema and its already-live
// grc.risk_register(p_tenant) RPC -- same shape as risk-heatmap.js. grc.must_read (called
// inside risk_register) already enforces that only a tenant member may read it.
//
// RLS roles: tenant_members.role is one of owner, admin, accountant, viewer for this tenant
// (enforced by the database, not here) -- grc.must_read allows any member to read.
const { buildAnalytics } = require('./risk-analytics-calc');

module.exports = function riskAnalytics(app, { sendError }) {
  const grc = (req) => req.db.schema('grc');

  // Cross-cutting, point-in-time rollup of the risk register: counts and average residual
  // score by category, by treatment, by appetite status, plus open/closed and a severity-band
  // breakdown. Deliberately not a trend -- see /risk-trend (risk-snapshot.js) for that.
  app.get('/risk-analytics', async (req, res) => {
    try {
      const { data, error } = await grc(req).rpc('risk_register', { p_tenant: req.tenantId });
      if (error) throw error;
      res.json(buildAnalytics(data?.risks || []));
    } catch (error) {
      sendError(res, error);
    }
  });
};
