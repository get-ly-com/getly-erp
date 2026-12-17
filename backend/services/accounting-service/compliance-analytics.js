// Compliance analytics routes (Compliance Tracking gap register, MEDIUM priority: "Compliance
// analytics").
//
// Reads the same requirement/control/evidence model as ./compliance-gap.js -- grc.requirements,
// grc.requirement_controls, grc.controls, grc.control_tests, grc.control_evidence -- plus
// grc.frameworks for framework names, and rolls it up into an overall compliance posture and a
// breakdown by framework and by requirement status. The rollup math is pure functions in
// ./compliance-analytics-calc.js; this file only loads tenant-scoped rows and shapes the
// response. No new table: read-only over existing, already-RLS-guarded data.
const { buildAnalytics } = require('./compliance-analytics-calc');

module.exports = function registerComplianceAnalytics(app, { sendError }) {
  const schema = (req) => req.db.schema('grc');

  const loadAll = async (req) => {
    const tenant = (table) => schema(req).from(table).select('*').eq('tenant_id', req.tenantId);

    const [requirements, requirementControls, controls, controlTests, controlEvidence, frameworks] = await Promise.all([
      tenant('requirements').order('ref'),
      tenant('requirement_controls'),
      tenant('controls').order('ref'),
      tenant('control_tests'),
      tenant('control_evidence'),
      tenant('frameworks'),
    ]);

    for (const result of [requirements, requirementControls, controls, controlTests, controlEvidence, frameworks]) {
      if (result.error) throw result.error;
    }

    return {
      requirements: requirements.data || [],
      requirementControls: requirementControls.data || [],
      controls: controls.data || [],
      controlTests: controlTests.data || [],
      controlEvidence: controlEvidence.data || [],
      frameworks: frameworks.data || [],
    };
  };

  // Compliance analytics rollup for the tenant: overall posture, plus a breakdown by framework
  // and by requirement status.
  app.get('/governance/compliance/analytics', async (req, res) => {
    try {
      const rows = await loadAll(req);
      res.json(buildAnalytics(rows));
    } catch (error) {
      sendError(res, error);
    }
  });
};
