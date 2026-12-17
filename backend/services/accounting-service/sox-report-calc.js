// SOX reporting package: pure assembly of a tenant's own reusable report template (which sections to
// include, filtered by process and/or control type) against already-loaded compliance.sox_controls and
// compliance.sox_test_runs rows for a date range. Nothing here is stored and nothing here is fetched —
// the route file (./sox-report-templates.js) loads the rows and calls buildReport with plain objects.
// Deterministic only: no narrative text is produced, only the structured counts, pass/fail results,
// and a deficiency log a human can write the Management Certification prose from.
//
// Distinct from ./sox-dashboard-calc.js: the dashboard is a rolling analytics rollup (overdue controls,
// trend vs the previous window) for day-to-day monitoring. This is a point-in-time reporting package for
// one fixed period, structured the way a template says a recurring SOX report should be structured
// (e.g. "Q3 Management Certification" with a Revenue section, an ITGC section, a deficiency log).

const REPORT_TYPES = ['quarterly_certification', 'annual_certification', 'control_testing_summary', 'deficiency_log'];
const CONTROL_TYPES = ['preventive', 'detective'];
const MAX_SECTIONS = 50;

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;
const isIsoDate = (value) => ISO_DATE.test(value || '') && !Number.isNaN(Date.parse(`${value}T00:00:00Z`));

const assertPeriod = (period = {}) => {
  if (!isIsoDate(period.start) || !isIsoDate(period.end)) throw new Error('period start and end must be YYYY-MM-DD');
  if (period.end < period.start) throw new Error('period end must be on or after period start');
};

const dateOnly = (value) => (value ? String(value).slice(0, 10) : null);

// A section is { title, process, control_type }: process and control_type are filters (null = any),
// not display labels — a control is included in a section when it matches every filter the section sets.
const validateSections = (value) => {
  if (!Array.isArray(value) || value.length === 0) throw new Error('sections must be a non-empty list');
  if (value.length > MAX_SECTIONS) throw new Error(`A template can have at most ${MAX_SECTIONS} sections`);
  return value.map((section, index) => {
    if (!section || typeof section !== 'object') throw new Error(`Section ${index + 1} must be an object`);
    const title = String(section.title || '').trim().slice(0, 200);
    if (!title) throw new Error(`Section ${index + 1} needs a title`);
    const process = section.process === undefined || section.process === null
      ? null
      : String(section.process).trim().slice(0, 100) || null;
    const controlType = section.control_type === undefined || section.control_type === null ? null : section.control_type;
    if (controlType !== null && !CONTROL_TYPES.includes(controlType)) {
      throw new Error(`Section ${index + 1}: control_type must be one of: ${CONTROL_TYPES.join(', ')}`);
    }
    return { title, process, control_type: controlType };
  });
};

const matchesSection = (control, section) => {
  if (section.process !== null && control.process !== section.process) return false;
  if (section.control_type !== null && control.control_type !== section.control_type) return false;
  return true;
};

// One row per control: every test run in the period, newest first, plus the latest of those.
const runsByControlInPeriod = (controls, runs, period) => {
  const byControl = new Map(controls.map((control) => [control.id, []]));
  const sorted = [...runs]
    .filter((run) => {
      const tested = dateOnly(run.tested_at);
      return tested && tested >= period.start && tested <= period.end;
    })
    .sort((a, b) => (a.tested_at < b.tested_at ? 1 : -1)); // newest first
  for (const run of sorted) {
    if (byControl.has(run.control_id)) byControl.get(run.control_id).push(run);
  }
  return byControl;
};

const passRate = (results) => {
  if (!results.length) return null;
  const passed = results.filter((result) => result === 'pass').length;
  return Math.round((passed / results.length) * 1000) / 10;
};

const summarizeControl = (control, periodRuns) => {
  const latest = periodRuns[0] || null;
  return {
    code: control.code,
    name: control.name,
    process: control.process,
    controlType: control.control_type,
    ownerRole: control.owner_role,
    ownerName: control.owner_name,
    tested: periodRuns.length > 0,
    result: latest ? latest.result : null,
    lastTestedAt: latest ? latest.tested_at : null,
    testRunsInPeriod: periodRuns.length,
    exceptionCount: periodRuns.reduce((sum, run) => sum + (run.exception_count || 0), 0),
  };
};

const buildSection = (section, controls, byControl) => {
  const matched = controls.filter((control) => matchesSection(control, section));
  const summaries = matched
    .map((control) => summarizeControl(control, byControl.get(control.id) || []))
    .sort((a, b) => a.code.localeCompare(b.code));
  const testedResults = summaries.filter((s) => s.tested).map((s) => s.result);
  return {
    title: section.title,
    process: section.process,
    controlType: section.control_type,
    totalControls: summaries.length,
    testedControls: testedResults.length,
    passCount: testedResults.filter((r) => r === 'pass').length,
    failCount: testedResults.filter((r) => r !== 'pass').length,
    passRate: passRate(testedResults),
    controls: summaries,
  };
};

// Deficiency log: one entry per control that had at least one failing run in the period. "status" is
// read off the data, not inferred narrative: a control whose last run in the period passed after an
// earlier failure is "remediated_in_period"; a control whose last run in the period still failed (or
// whose only runs failed) is "open".
const buildDeficiencyLog = (controls, byControl) => {
  const entries = [];
  for (const control of controls) {
    const periodRuns = byControl.get(control.id) || []; // newest first
    const failingRuns = periodRuns.filter((run) => run.result !== 'pass');
    if (failingRuns.length === 0) continue;
    const latest = periodRuns[0];
    entries.push({
      controlCode: control.code,
      controlName: control.name,
      process: control.process,
      status: latest.result === 'pass' ? 'remediated_in_period' : 'open',
      failingRunsInPeriod: failingRuns.length,
      lastResult: latest.result,
      lastTestedAt: latest.tested_at,
      exceptions: failingRuns.flatMap((run) => run.exceptions || []),
    });
  }
  return entries.sort((a, b) => a.controlCode.localeCompare(b.controlCode));
};

// controls: rows from compliance.sox_controls for the tenant (id, code, name, process, control_type,
//   owner_role, owner_name, status, ...).
// runs: rows from compliance.sox_test_runs for the tenant, any period (filtering to the report period
//   happens inside this function).
// template: { name, description, report_type, sections } — sections already validated.
// period: { start, end } ISO dates the report covers.
const buildReport = ({ template, controls = [], runs = [], period }) => {
  assertPeriod(period);
  if (!template || !Array.isArray(template.sections)) throw new Error('template.sections is required');

  const activeControls = controls.filter((control) => control.status !== 'inactive');
  const byControl = runsByControlInPeriod(activeControls, runs, period);
  const sections = template.sections.map((section) => buildSection(section, activeControls, byControl));

  const inScope = new Set();
  for (const section of template.sections) {
    for (const control of activeControls) {
      if (matchesSection(control, section)) inScope.add(control.id);
    }
  }
  const scopedControls = activeControls.filter((control) => inScope.has(control.id));
  const deficiencyLog = buildDeficiencyLog(scopedControls, byControl);

  const testedControls = scopedControls.filter((control) => (byControl.get(control.id) || []).length > 0);
  const allPeriodResults = testedControls.map((control) => byControl.get(control.id)[0].result);

  return {
    template: { name: template.name, reportType: template.report_type },
    period,
    certificationSummary: {
      totalControlsInScope: scopedControls.length,
      testedControls: testedControls.length,
      neverTestedInPeriod: scopedControls.length - testedControls.length,
      overallPassRate: passRate(allPeriodResults),
      openDeficiencies: deficiencyLog.filter((entry) => entry.status === 'open').length,
      remediatedDuringPeriod: deficiencyLog.filter((entry) => entry.status === 'remediated_in_period').length,
    },
    sections,
    deficiencyLog,
  };
};

module.exports = {
  REPORT_TYPES,
  CONTROL_TYPES,
  MAX_SECTIONS,
  assertPeriod,
  validateSections,
  buildReport,
};
