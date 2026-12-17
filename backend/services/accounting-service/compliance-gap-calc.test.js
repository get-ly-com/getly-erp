const test = require('node:test');
const assert = require('node:assert/strict');
const { buildGapReport, summarizeControl, summarizeRequirement } = require('./compliance-gap-calc');

const TODAY = new Date('2026-12-17T00:00:00Z');

function control(overrides = {}) {
  return {
    id: 'c1', ref: 1, title: 'Access review', status: 'active',
    last_tested_on: null, last_result: null,
    ...overrides,
  };
}

function requirement(overrides = {}) {
  return {
    id: 'r1', ref: 1, title: 'Quarterly access review', status: 'in_progress', framework_id: 'f1',
    ...overrides,
  };
}

// ---------- summarizeControl ----------

test('summarizeControl flags a control that has never been tested', () => {
  const summary = summarizeControl(control(), [], [], TODAY);
  assert.equal(summary.everTested, false);
  assert.ok(summary.gapReasons.some((r) => r.code === 'control_never_tested'));
});

test('summarizeControl reads last test result and date from control_tests when present', () => {
  const tests = [
    { control_id: 'c1', tested_on: '2026-08-01', result: 'pass' },
    { control_id: 'c1', tested_on: '2026-11-01', result: 'fail' },
  ];
  const summary = summarizeControl(control(), tests, [], TODAY);
  assert.equal(summary.everTested, true);
  assert.equal(summary.lastResult, 'fail');
  assert.equal(summary.lastTestedOn, '2026-11-01');
  assert.ok(summary.gapReasons.some((r) => r.code === 'control_failed'));
});

test('summarizeControl falls back to the cached last_tested_on/last_result when no test rows exist', () => {
  const summary = summarizeControl(control({ last_tested_on: '2026-09-01', last_result: 'pass' }), [], [], TODAY);
  assert.equal(summary.everTested, true);
  assert.equal(summary.lastResult, 'pass');
  assert.equal(summary.gapReasons.length, 1); // no_evidence only
  assert.equal(summary.gapReasons[0].code, 'no_evidence');
});

test('summarizeControl flags a control with zero evidence rows', () => {
  const summary = summarizeControl(control({ last_tested_on: '2026-09-01', last_result: 'pass' }), [], [], TODAY);
  assert.ok(summary.gapReasons.some((r) => r.code === 'no_evidence'));
});

test('summarizeControl flags expired evidence (review_by in the past)', () => {
  const evidence = [{ control_id: 'c1', review_by: '2026-01-01' }];
  const summary = summarizeControl(control({ last_tested_on: '2026-09-01', last_result: 'pass' }), [], evidence, TODAY);
  assert.equal(summary.expiredEvidenceCount, 1);
  assert.ok(summary.gapReasons.some((r) => r.code === 'evidence_expired'));
});

test('summarizeControl does not flag evidence that is still within its review date', () => {
  const evidence = [{ control_id: 'c1', review_by: '2027-06-01' }];
  const summary = summarizeControl(control({ last_tested_on: '2026-09-01', last_result: 'pass' }), [], evidence, TODAY);
  assert.equal(summary.expiredEvidenceCount, 0);
  assert.equal(summary.hasGap, false);
});

test('summarizeControl excludes a retired control from gap reasons', () => {
  const summary = summarizeControl(control({ status: 'retired' }), [], [], TODAY);
  assert.equal(summary.gapReasons.length, 0);
  assert.equal(summary.excluded, true);
});

// ---------- summarizeRequirement ----------

test('summarizeRequirement flags a requirement with no mapped control', () => {
  const summary = summarizeRequirement(requirement(), []);
  assert.equal(summary.compliant, false);
  assert.ok(summary.gapReasons.some((r) => r.code === 'no_control_mapped'));
});

test('summarizeRequirement is compliant when its only mapped control has no gaps', () => {
  const clean = summarizeControl(control({ last_tested_on: '2026-09-01', last_result: 'pass' }), [], [
    { control_id: 'c1', review_by: '2027-06-01' },
  ], TODAY);
  const summary = summarizeRequirement(requirement(), [clean]);
  assert.equal(summary.compliant, true);
  assert.equal(summary.gapReasons.length, 0);
});

test('summarizeRequirement inherits gap reasons from a mapped control', () => {
  const untested = summarizeControl(control(), [], [], TODAY);
  const summary = summarizeRequirement(requirement(), [untested]);
  assert.equal(summary.compliant, false);
  assert.ok(summary.gapReasons.some((r) => r.code === 'control_never_tested'));
});

test('summarizeRequirement marked not_applicable is out of scope and never a gap', () => {
  const summary = summarizeRequirement(requirement({ status: 'not_applicable' }), []);
  assert.equal(summary.inScope, false);
  assert.equal(summary.hasGap, false);
  assert.equal(summary.gapReasons.length, 0);
});

// ---------- buildGapReport ----------

test('buildGapReport computes 100% compliance when every in-scope requirement is clean', () => {
  const report = buildGapReport({
    requirements: [requirement()],
    requirementControls: [{ requirement_id: 'r1', control_id: 'c1' }],
    controls: [control({ last_tested_on: '2026-09-01', last_result: 'pass' })],
    controlTests: [],
    controlEvidence: [{ control_id: 'c1', review_by: '2027-06-01' }],
  }, { today: TODAY });

  assert.equal(report.summary.totalRequirements, 1);
  assert.equal(report.summary.requirementsCompliant, 1);
  assert.equal(report.summary.requirementsWithGap, 0);
  assert.equal(report.summary.compliancePct, 100);
});

test('buildGapReport computes a partial compliance percentage across several requirements', () => {
  const report = buildGapReport({
    requirements: [requirement({ id: 'r1' }), requirement({ id: 'r2', ref: 2 })],
    requirementControls: [
      { requirement_id: 'r1', control_id: 'c1' },
      // r2 has no mapped control -- a gap.
    ],
    controls: [control({ id: 'c1', last_tested_on: '2026-09-01', last_result: 'pass' })],
    controlTests: [],
    controlEvidence: [{ control_id: 'c1', review_by: '2027-06-01' }],
  }, { today: TODAY });

  assert.equal(report.summary.totalRequirements, 2);
  assert.equal(report.summary.requirementsCompliant, 1);
  assert.equal(report.summary.requirementsWithGap, 1);
  assert.equal(report.summary.compliancePct, 50);
  const r2 = report.requirements.find((r) => r.id === 'r2');
  assert.ok(r2.gapReasons.some((r) => r.code === 'no_control_mapped'));
});

test('buildGapReport excludes not_applicable requirements from the compliance percentage', () => {
  const report = buildGapReport({
    requirements: [requirement({ id: 'r1', status: 'not_applicable' })],
    requirementControls: [],
    controls: [],
    controlTests: [],
    controlEvidence: [],
  }, { today: TODAY });

  assert.equal(report.summary.requirementsInScope, 0);
  assert.equal(report.summary.compliancePct, null);
});

test('buildGapReport includes controls not mapped to any requirement in the control-level summary', () => {
  const report = buildGapReport({
    requirements: [],
    requirementControls: [],
    controls: [control({ id: 'orphan' })],
    controlTests: [],
    controlEvidence: [],
  }, { today: TODAY });

  assert.equal(report.summary.totalControls, 1);
  assert.equal(report.summary.controlsNeverTested, 1);
  assert.equal(report.controls[0].id, 'orphan');
});

test('buildGapReport counts a control tested but failed under controlsFailed', () => {
  const report = buildGapReport({
    requirements: [],
    requirementControls: [],
    controls: [control({ id: 'c1' })],
    controlTests: [{ control_id: 'c1', tested_on: '2026-11-01', result: 'fail' }],
    controlEvidence: [{ control_id: 'c1', review_by: '2027-01-01' }],
  }, { today: TODAY });

  assert.equal(report.summary.controlsFailed, 1);
  assert.equal(report.summary.controlsNeverTested, 0);
});

test('buildGapReport leaves retired controls out of the control-level gap counts', () => {
  const report = buildGapReport({
    requirements: [],
    requirementControls: [],
    controls: [control({ id: 'c1', status: 'retired' })],
    controlTests: [],
    controlEvidence: [],
  }, { today: TODAY });

  assert.equal(report.summary.totalControls, 1);
  assert.equal(report.summary.controlsInScope, 0);
  assert.equal(report.summary.controlsNeverTested, 0);
});
