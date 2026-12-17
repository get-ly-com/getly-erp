// E-invoicing compliance dashboard: every failed, overdue-for-retry or stuck document across
// every einvoice scheme (ZATCA, FBR, KSeF, MyInvois, GST-IRP, SDI, UAE, the generic direct and
// gateway providers) for this tenant, in one place. Read-only.
// The database function einvoice.compliance_dashboard (migration 6350) does the cross-scheme
// query and the per-row severity call; this file only validates the one input and turns the
// rows into the counts the UI needs, via ./einvoice-compliance-calc.js.
const { parseStuckAfterHours, summarize } = require('./einvoice-compliance-calc');

module.exports = function registerEinvoiceCompliance(app, { sendError }) {
  const schema = (req) => req.db.schema('einvoice');

  app.get('/einvoice/compliance-dashboard', async (req, res) => {
    try {
      const stuckAfterHours = parseStuckAfterHours(req.query?.stuck_after_hours);
      const { data, error } = await schema(req).rpc('compliance_dashboard', {
        p_tenant: req.tenantId,
        p_stuck_after_hours: stuckAfterHours,
      });
      if (error) throw error;
      res.json(summarize(data, stuckAfterHours));
    } catch (error) {
      sendError(res, error);
    }
  });
};
