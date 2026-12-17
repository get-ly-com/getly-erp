const test = require('node:test');
const assert = require('node:assert/strict');

const { buildAnalytics, buildFrameworkSlice } = require('./compliance-analytics-calc');

const TODAY = new Date('2026-12-17T00:00:00Z');

test('buildAnalytics with no rows reports a null compliance percentage and empty breakdowns', () => {
  const report = buildAnalytics({}, { today: TODAY });
  assert.equal(report.overall.totalRequirements, 0);
  assert.equal(report.overall.compliancePct, null);
  assert.deepEqual(report.byFramework, []);
  assert.deepEqual(report.byRequirementStatus, []);
});

test('buildAnalytics overall matches a hand-computed compliance percentage', () => {
  const rows = {
    requirements: [
      { id: 'r1', ref: 1, title: 'Mapped and clean', status: 'in_progress', framework_id: 'f1' },
      { id: 'r2', ref: 2, title: 'Unmapped', status: 'in_progress', framework_id: 'f1' },
      { id: 'r3', ref: 3, title: 'Out of scope', status: 'not_applicable', framework_id: 'f2' },
    ],
    requirementControls: [{ requirement_id: 'r1', control_id: 'c1' }],
    controls: [{ id: 'c1', ref: 1, title: 'Control 1', status: 'active', last_tested_on: '2026-09-01', last_result: 'pass' }],
    controlTests: [],
    controlEvidence: [{ control_id: 'c1', review_by: '2027-06-01' }],
    frameworks: [{ id: 'f1', name: 'SOC 2' }, { id: 'f2', name: 'ISO 27001' }],
  };
  const report = buildAnalytics(rows, { today: TODAY });
  // in-scope requirements: r1 (compliant), r2 (gap) -> 1/2 = 50%
  assert.equal(report.overall.requirementsInScope, 2);
  assert.equal(report.overall.compliancePct, 50);
});

test('buildAnalytics breaks down by framework using grc.frameworks for the name', () => {
  const rows = {
    requirements: [
      { id: 'r1', ref: 1, title: 'SOC 2 item', status: 'in_progress', framework_id: 'f1' },
      { id: 'r2', ref: 2, title: 'ISO item', status: 'in_progress', framework_id: 'f2' },
    ],
    requirementControls: [{ requirement_id: 'r1', control_id: 'c1' }],
    controls: [{ id: 'c1', ref: 1, title: 'Control 1', status: 'active', last_tested_on: '2026-09-01', last_result: 'pass' }],
    controlTests: [],
    controlEvidence: [{ control_id: 'c1', review_by: '2027-06-01' }],
    frameworks: [{ id: 'f1', name: 'SOC 2' }, { id: 'f2', name: 'ISO 27001' }],
  };
  const report = buildAnalytics(rows, { today: TODAY });
  assert.equal(report.byFramework.length, 2);
  const soc2 = report.byFramework.find((entry) => entry.frameworkId === 'f1');
  assert.equal(soc2.frameworkName, 'SOC 2');
  assert.equal(soc2.summary.requirementsInScope, 1);
  assert.equal(soc2.summary.compliancePct, 100);
  const iso = report.byFramework.find((entry) => entry.frameworkId === 'f2');
  assert.equal(iso.frameworkName, 'ISO 27001');
  assert.equal(iso.summary.compliancePct, 0);
});

test('buildAnalytics byFramework sorts alphabetically by name and tolerates a missing framework row', () => {
  const rows = {
    requirements: [
      { id: 'r1', ref: 1, title: 'Zeta item', status: 'in_progress', framework_id: 'f-zeta' },
      { id: 'r2', ref: 2, title: 'Orphan item', status: 'in_progress', framework_id: 'f-missing' },
    ],
    requirementControls: [],
    controls: [],
    controlTests: [],
    controlEvidence: [],
    frameworks: [{ id: 'f-zeta', name: 'Zeta Framework' }],
  };
  const report = buildAnalytics(rows, { today: TODAY });
  assert.equal(report.byFramework[0].frameworkId, 'f-missing');
  assert.equal(report.byFramework[0].frameworkName, null);
  assert.equal(report.byFramework[1].frameworkName, 'Zeta Framework');
});

test('buildAnalytics breaks down by requirement status', () => {
  const rows = {
    requirements: [
      { id: 'r1', ref: 1, title: 'A', status: 'in_progress', framework_id: 'f1' },
      { id: 'r2', ref: 2, title: 'B', status: 'in_progress', framework_id: 'f1' },
      { id: 'r3', ref: 3, title: 'C', status: 'complete', framework_id: 'f1' },
    ],
    requirementControls: [{ requirement_id: 'r3', control_id: 'c1' }],
    controls: [{ id: 'c1', ref: 1, title: 'Control 1', status: 'active', last_tested_on: '2026-09-01', last_result: 'pass' }],
    controlTests: [],
    controlEvidence: [{ control_id: 'c1', review_by: '2027-06-01' }],
    frameworks: [],
  };
  const report = buildAnalytics(rows, { today: TODAY });
  const inProgress = report.byRequirementStatus.find((entry) => entry.status === 'in_progress');
  assert.equal(inProgress.totalRequirements, 2);
  assert.equal(inProgress.withGap, 2);
  const complete = report.byRequirementStatus.find((entry) => entry.status === 'complete');
  assert.equal(complete.totalRequirements, 1);
  assert.equal(complete.compliant, 1);
});

test('buildFrameworkSlice excludes controls mapped only to other frameworks', () => {
  const rows = {
    requirements: [
      { id: 'r1', ref: 1, title: 'In scope', status: 'in_progress', framework_id: 'f1' },
      { id: 'r2', ref: 2, title: 'Other framework', status: 'in_progress', framework_id: 'f2' },
    ],
    requirementControls: [
      { requirement_id: 'r1', control_id: 'c1' },
      { requirement_id: 'r2', control_id: 'c2' },
    ],
    controls: [
      { id: 'c1', ref: 1, title: 'Control 1', status: 'active', last_tested_on: '2026-09-01', last_result: 'pass' },
      { id: 'c2', ref: 2, title: 'Control 2', status: 'active', last_tested_on: '2026-09-01', last_result: 'pass' },
    ],
    controlTests: [],
    controlEvidence: [{ control_id: 'c1', review_by: '2027-06-01' }, { control_id: 'c2', review_by: '2027-06-01' }],
  };
  const slice = buildFrameworkSlice(rows, 'f1', TODAY);
  assert.equal(slice.requirements.length, 1);
  assert.equal(slice.controls.length, 1);
  assert.equal(slice.controls[0].id, 'c1');
});
