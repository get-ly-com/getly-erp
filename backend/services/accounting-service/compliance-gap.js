// Compliance gap analysis routes (Compliance Tracking gap register, MEDIUM priority).
//
// Reads the requirement/control/evidence model that already lives in grc.requirements,
// grc.requirement_controls, grc.controls, grc.control_tests and grc.control_evidence and
// reports where it is incomplete: requirements with no control, controls never tested or
// last failed, and evidence that is missing or past its review date. The gap rules are pure
// functions in ./compliance-gap-calc.js; this file only loads tenant-scoped rows and shapes
// the response. No new table: the report is computed live from existing, already-RLS-guarded
// data, so there is nothing of its own to store or protect.
const { buildGapReport } = require('./compliance-gap-calc');

module.exports = function registerComplianceGap(app, { sendError, UUID }) {
  const schema = (req) => req.db.schema('grc');

  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const loadAll = async (req) => {
    const tenant = (table) => schema(req).from(table).select('*').eq('tenant_id', req.tenantId);

    const [requirements, requirementControls, controls, controlTests, controlEvidence] = await Promise.all([
      tenant('requirements').order('ref'),
      tenant('requirement_controls'),
      tenant('controls').order('ref'),
      tenant('control_tests'),
      tenant('control_evidence'),
    ]);

    for (const result of [requirements, requirementControls, controls, controlTests, controlEvidence]) {
      if (result.error) throw result.error;
    }

    return {
      requirements: requirements.data || [],
      requirementControls: requirementControls.data || [],
      controls: controls.data || [],
      controlTests: controlTests.data || [],
      controlEvidence: controlEvidence.data || [],
    };
  };

  // Full gap-analysis report for the tenant: every requirement and every control, whether or
  // not a requirement maps to it, plus the overall compliance percentage.
  app.get('/governance/compliance/gap-analysis', async (req, res) => {
    try {
      const rows = await loadAll(req);
      res.json(buildGapReport(rows));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Same report, filtered down to one framework's requirements (and only the controls those
  // requirements map to). Controls not mapped to any requirement in this framework are left
  // out, since they belong to a different framework's scope.
  app.get('/governance/compliance/gap-analysis/frameworks/:frameworkId', async (req, res) => {
    try {
      if (!UUID.test(req.params.frameworkId || '')) throw badRequest('Invalid framework id');
      const rows = await loadAll(req);
      const requirements = rows.requirements.filter((row) => row.framework_id === req.params.frameworkId);
      const requirementIds = new Set(requirements.map((row) => row.id));
      const requirementControls = rows.requirementControls.filter((row) => requirementIds.has(row.requirement_id));
      const controlIds = new Set(requirementControls.map((row) => row.control_id));
      const controls = rows.controls.filter((row) => controlIds.has(row.id));

      res.json(buildGapReport({
        requirements,
        requirementControls,
        controls,
        controlTests: rows.controlTests,
        controlEvidence: rows.controlEvidence,
      }));
    } catch (error) {
      sendError(res, error);
    }
  });
};
