const test = require('node:test');
const assert = require('node:assert/strict');
const { severityRank, summarizeSodReport } = require('./sod-access-calc');

test('severityRank orders critical above high above medium above low above unknown', () => {
  assert.ok(severityRank('critical') > severityRank('high'));
  assert.ok(severityRank('high') > severityRank('medium'));
  assert.ok(severityRank('medium') > severityRank('low'));
  assert.ok(severityRank('low') > severityRank('made_up'));
  assert.equal(severityRank(undefined), 0);
});

test('summarizeSodReport returns zeroed totals for an empty overview', () => {
  const result = summarizeSodReport({});
  assert.equal(result.can_manage, false);
  assert.equal(result.duty_count, 0);
  assert.equal(result.rule_count, 0);
  assert.equal(result.conflict_count, 0);
  assert.equal(result.violation_count, 0);
  assert.deepEqual(result.conflicts_by_severity, { critical: 0, high: 0, medium: 0, low: 0 });
  assert.deepEqual(result.members_with_flags, []);
});

test('summarizeSodReport ranks the member with the worst severity first', () => {
  const overview = {
    can_manage: true,
    duties: [{ code: 'create_vendor' }, { code: 'approve_vendor_payment' }],
    rules: [{ code: 'r1' }],
    conflicts: [
      { user_id: 'u-low', email: 'low@x.com', role: 'accountant', rule_code: 'r1', severity: 'medium' },
      { user_id: 'u-high', email: 'high@x.com', role: 'admin', rule_code: 'r2', severity: 'critical' },
    ],
    violations: [],
  };
  const result = summarizeSodReport(overview);
  assert.equal(result.can_manage, true);
  assert.equal(result.conflict_count, 2);
  assert.equal(result.members_with_flags.length, 2);
  assert.equal(result.members_with_flags[0].user_id, 'u-high');
  assert.equal(result.members_with_flags[0].worst_severity, 'critical');
  assert.equal(result.members_with_flags[1].user_id, 'u-low');
  assert.deepEqual(result.conflicts_by_severity, { critical: 1, high: 0, medium: 1, low: 0 });
});

test('summarizeSodReport merges a member\'s conflicts and violations into one row', () => {
  const overview = {
    conflicts: [{ user_id: 'u1', email: 'a@x.com', role: 'owner', rule_code: 'r1', severity: 'high' }],
    violations: [
      { user_id: 'u1', email: 'a@x.com', rule_code: 'r1', severity: 'high' },
      { user_id: 'u1', email: 'a@x.com', rule_code: 'r2', severity: 'critical' },
    ],
  };
  const result = summarizeSodReport(overview);
  assert.equal(result.members_with_flags.length, 1);
  const row = result.members_with_flags[0];
  assert.equal(row.conflict_count, 1);
  assert.equal(row.violation_count, 2);
  assert.equal(row.worst_severity, 'critical');
  assert.deepEqual(row.rule_codes, ['r1', 'r2']);
});

test('summarizeSodReport ignores malformed conflict/violation rows without a user_id', () => {
  const overview = { conflicts: [{ rule_code: 'r1', severity: 'high' }], violations: [null, {}] };
  const result = summarizeSodReport(overview);
  assert.equal(result.members_with_flags.length, 0);
  assert.equal(result.conflict_count, 1);
  assert.equal(result.violation_count, 2);
});
