// Compliance gap analysis (Compliance Tracking gap register, MEDIUM priority).
//
// Deterministic rules only -- no AI/ML. The requirement/control/evidence model this reads
// already lives end to end in the database: grc.frameworks, grc.requirements,
// grc.requirement_controls (requirement -> control mapping), grc.controls, grc.control_tests
// and grc.control_evidence (same "kind / issued / expires" shape as grc.vendor_evidence).
// What is missing is a gap report over that data: which requirements have no control mapped,
// which controls have never been tested or last failed, which evidence has expired or is
// missing, and the overall compliance percentage. This file holds that pure, testable logic;
// ./compliance-gap.js loads the rows and calls it.

const EXCLUDED_REQUIREMENT_STATUSES = new Set(['not_applicable']);
const EXCLUDED_CONTROL_STATUSES = new Set(['retired']);

const GAP_REASON_MESSAGES = {
  no_control_mapped: 'No control is mapped to this requirement',
  control_never_tested: 'A mapped control has never been tested',
  control_failed: 'A mapped control last failed testing',
  evidence_expired: 'A mapped control has evidence past its review date',
  no_evidence: 'A mapped control has no evidence on file',
};

function reason(code) {
  return { code, message: GAP_REASON_MESSAGES[code] };
}

function toDay(value) {
  if (!value) return null;
  const parsed = new Date(`${String(value).slice(0, 10)}T00:00:00Z`);
  return Number.isNaN(parsed.getTime()) ? null : parsed;
}

// Summarizes one control's testing and evidence state. `today` defaults to now so callers
// can pass a fixed date in tests.
function summarizeControl(control, tests, evidenceList, today = new Date()) {
  const todayDay = toDay(today.toISOString()) || today;
  const controlTests = tests
    .filter((row) => row.control_id === control.id)
    .slice()
    .sort((a, b) => String(b.tested_on).localeCompare(String(a.tested_on)));
  const evidence = evidenceList.filter((row) => row.control_id === control.id);
  const expiredEvidence = evidence.filter((row) => {
    const reviewBy = toDay(row.review_by);
    return reviewBy !== null && reviewBy < todayDay;
  });

  const everTested = controlTests.length > 0 || Boolean(control.last_tested_on);
  const latestTest = controlTests[0] || null;
  const lastResult = latestTest ? latestTest.result : (control.last_result || null);
  const lastTestedOn = latestTest ? latestTest.tested_on : (control.last_tested_on || null);
  const failed = lastResult === 'fail';
  const excluded = EXCLUDED_CONTROL_STATUSES.has(control.status);

  const gapReasons = [];
  if (!excluded && !everTested) gapReasons.push(reason('control_never_tested'));
  if (!excluded && failed) gapReasons.push(reason('control_failed'));
  if (!excluded && evidence.length === 0) gapReasons.push(reason('no_evidence'));
  if (!excluded && expiredEvidence.length > 0) gapReasons.push(reason('evidence_expired'));

  return {
    id: control.id,
    ref: control.ref,
    title: control.title,
    status: control.status,
    excluded,
    everTested,
    lastResult,
    lastTestedOn,
    evidenceCount: evidence.length,
    expiredEvidenceCount: expiredEvidence.length,
    hasGap: gapReasons.length > 0,
    gapReasons,
  };
}

// Summarizes one requirement against the controls mapped to it (already-summarized via
// summarizeControl). A requirement with zero mapped controls is always a gap.
function summarizeRequirement(requirement, mappedControlSummaries) {
  const inScope = !EXCLUDED_REQUIREMENT_STATUSES.has(requirement.status);
  const gapReasons = [];

  if (inScope) {
    if (mappedControlSummaries.length === 0) {
      gapReasons.push(reason('no_control_mapped'));
    } else {
      const codes = new Set();
      for (const control of mappedControlSummaries) {
        for (const controlReason of control.gapReasons) codes.add(controlReason.code);
      }
      for (const code of codes) gapReasons.push(reason(code));
    }
  }

  return {
    id: requirement.id,
    ref: requirement.ref,
    title: requirement.title,
    status: requirement.status,
    frameworkId: requirement.framework_id,
    inScope,
    controls: mappedControlSummaries.map((control) => ({
      id: control.id,
      ref: control.ref,
      title: control.title,
      status: control.status,
      everTested: control.everTested,
      lastResult: control.lastResult,
      lastTestedOn: control.lastTestedOn,
      evidenceCount: control.evidenceCount,
      expiredEvidenceCount: control.expiredEvidenceCount,
    })),
    compliant: inScope && gapReasons.length === 0,
    hasGap: gapReasons.length > 0,
    gapReasons,
  };
}

// Builds the full gap-analysis report for one tenant from already-tenant-scoped rows.
// Rows are plain arrays as PostgREST would return them; `today` is injectable for tests.
function buildGapReport({
  requirements = [],
  requirementControls = [],
  controls = [],
  controlTests = [],
  controlEvidence = [],
} = {}, { today = new Date() } = {}) {
  const controlSummaryById = new Map(
    controls.map((control) => [control.id, summarizeControl(control, controlTests, controlEvidence, today)])
  );

  const controlIdsByRequirement = new Map();
  for (const link of requirementControls) {
    const list = controlIdsByRequirement.get(link.requirement_id) || [];
    list.push(link.control_id);
    controlIdsByRequirement.set(link.requirement_id, list);
  }

  const requirementSummaries = requirements.map((requirement) => {
    const controlIds = controlIdsByRequirement.get(requirement.id) || [];
    const mapped = controlIds
      .map((id) => controlSummaryById.get(id))
      .filter(Boolean);
    return summarizeRequirement(requirement, mapped);
  });

  const controlSummaries = Array.from(controlSummaryById.values());

  const inScopeRequirements = requirementSummaries.filter((entry) => entry.inScope);
  const compliantRequirements = inScopeRequirements.filter((entry) => entry.compliant).length;
  const compliancePct = inScopeRequirements.length === 0
    ? null
    : Math.round((compliantRequirements / inScopeRequirements.length) * 1000) / 10;

  const inScopeControls = controlSummaries.filter((entry) => !entry.excluded);

  return {
    generatedAt: today.toISOString(),
    requirements: requirementSummaries,
    controls: controlSummaries,
    summary: {
      totalRequirements: requirementSummaries.length,
      requirementsInScope: inScopeRequirements.length,
      requirementsCompliant: compliantRequirements,
      requirementsWithGap: inScopeRequirements.length - compliantRequirements,
      compliancePct,
      totalControls: controlSummaries.length,
      controlsInScope: inScopeControls.length,
      controlsNeverTested: inScopeControls.filter((entry) => !entry.everTested).length,
      controlsFailed: inScopeControls.filter((entry) => entry.lastResult === 'fail').length,
      controlsWithNoEvidence: inScopeControls.filter((entry) => entry.evidenceCount === 0).length,
      controlsWithExpiredEvidence: inScopeControls.filter((entry) => entry.expiredEvidenceCount > 0).length,
    },
  };
}

module.exports = {
  buildGapReport,
  summarizeControl,
  summarizeRequirement,
  GAP_REASON_MESSAGES,
};
