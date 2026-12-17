// Compliance analytics rollup (Compliance Tracking gap register, MEDIUM priority: "Compliance
// analytics").
//
// Deterministic only -- no AI/ML. Reuses the gap-analysis model already built and tested in
// ./compliance-gap-calc.js (grc.requirements, grc.requirement_controls, grc.controls,
// grc.control_tests, grc.control_evidence) and adds the rollup the gap register asked for:
// overall compliance posture, plus a breakdown by framework (grc.frameworks -- the tenant's own
// named/adopted framework instances that grc.requirements.framework_id points at, the same
// scoping grc.compliance-gap.js's /gap-analysis/frameworks/:id route already uses) and by
// requirement status (the closest thing to a "category" the existing requirement model has; a
// requirement carries no separate category column). No new table: this is a read-only view over
// data that already has RLS on every underlying table.
const { buildGapReport } = require('./compliance-gap-calc');

// One framework's slice of the full report: only its requirements, and only the controls those
// requirements map to. Mirrors the scoping already used by GET
// /governance/compliance/gap-analysis/frameworks/:frameworkId in compliance-gap.js, so the
// per-framework numbers here agree with that endpoint.
function buildFrameworkSlice(rows, frameworkId, today) {
  const requirements = rows.requirements.filter((row) => row.framework_id === frameworkId);
  const requirementIds = new Set(requirements.map((row) => row.id));
  const requirementControls = rows.requirementControls.filter((row) => requirementIds.has(row.requirement_id));
  const controlIds = new Set(requirementControls.map((row) => row.control_id));
  const controls = rows.controls.filter((row) => controlIds.has(row.id));

  return buildGapReport({
    requirements,
    requirementControls,
    controls,
    controlTests: rows.controlTests,
    controlEvidence: rows.controlEvidence,
  }, { today });
}

function buildByFramework(rows, today) {
  const frameworkIds = Array.from(new Set(
    (rows.requirements || []).map((row) => row.framework_id).filter(Boolean)
  ));
  const frameworksById = new Map((rows.frameworks || []).map((row) => [row.id, row]));

  return frameworkIds
    .map((frameworkId) => {
      const slice = buildFrameworkSlice(rows, frameworkId, today);
      const framework = frameworksById.get(frameworkId);
      return {
        frameworkId,
        frameworkName: framework ? framework.name : null,
        summary: slice.summary,
      };
    })
    .sort((a, b) => String(a.frameworkName || '').localeCompare(String(b.frameworkName || '')));
}

function buildByRequirementStatus(requirementSummaries) {
  const statuses = Array.from(new Set(requirementSummaries.map((row) => row.status).filter(Boolean))).sort();
  return statuses.map((status) => {
    const inStatus = requirementSummaries.filter((row) => row.status === status);
    return {
      status,
      totalRequirements: inStatus.length,
      compliant: inStatus.filter((row) => row.compliant).length,
      withGap: inStatus.filter((row) => row.hasGap).length,
    };
  });
}

// Builds the full analytics rollup for one tenant from already-tenant-scoped rows (same shape
// compliance-gap-calc.buildGapReport takes, plus `frameworks`: grc.frameworks rows for name
// lookup). `today` is injectable for tests.
function buildAnalytics(rows = {}, { today = new Date() } = {}) {
  const overall = buildGapReport(rows, { today });

  return {
    generatedAt: overall.generatedAt,
    overall: overall.summary,
    byFramework: buildByFramework(rows, today),
    byRequirementStatus: buildByRequirementStatus(overall.requirements),
  };
}

module.exports = {
  buildAnalytics,
  buildFrameworkSlice,
};
