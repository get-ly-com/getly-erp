// Risk-based access / segregation-of-duties (SoD) conflict report (Role-Based Access gap
// register, category 56, MEDIUM priority).
//
// There is no new detection logic here, by design: accounting.sod_duties, accounting.sod_rules
// (30 active duty-pair conflict rules, all mode = 'report' i.e. detective, never blocking),
// accounting.sod_assignments, accounting.sod_member_duties and accounting.sod_overview(p_tenant)
// already exist live in the database with real data (14 duties, 30 rules, 6 member overrides,
// 6 completed access reviews) and already compute, per tenant member, both:
//   - "conflicts": duty pairs a member is currently ALLOWED to perform (role default or an
//     explicit override) that an active rule says should never be held by the same person
//     (e.g. create-vendor + approve-vendor-payment), and
//   - "violations": duty pairs a member actually DID perform, found in the real audit trail
//     (accounting.sod_violations), e.g. the same person changed a vendor's bank details and
///    that vendor was then paid.
// accounting.sod_overview also enforces tenant membership itself (accounting.require_member)
// and reports whether the caller may manage rules (owner/admin), so none of that is duplicated
// here. What was missing was a way to see, at a glance, which members hold the riskiest
// combinations -- that ranking is what this file does, in pure JS, from the RPC's own JSON.
// No new table, no new column, no new database function, no AI/ML: a deterministic, read-only
// re-ranking of a report the database already serves.

const SEVERITY_RANK = { critical: 4, high: 3, medium: 2, low: 1 };

function severityRank(severity) {
  return SEVERITY_RANK[severity] || 0;
}

// A user's single worst flag (conflict or violation) decides their row's severity; counts add up.
function summarizeSodReport(overview = {}) {
  const conflicts = Array.isArray(overview.conflicts) ? overview.conflicts : [];
  const violations = Array.isArray(overview.violations) ? overview.violations : [];

  const byUser = new Map();
  const forUser = (userId, email, role) => {
    if (!byUser.has(userId)) {
      byUser.set(userId, {
        user_id: userId, email: email || null, role: role || null,
        conflict_count: 0, violation_count: 0, worst_severity: null, rule_codes: new Set(),
      });
    }
    const row = byUser.get(userId);
    if (!row.email && email) row.email = email;
    if (!row.role && role) row.role = role;
    return row;
  };

  conflicts.forEach((c) => {
    if (!c || !c.user_id) return;
    const row = forUser(c.user_id, c.email, c.role);
    row.conflict_count += 1;
    row.rule_codes.add(c.rule_code);
    if (severityRank(c.severity) > severityRank(row.worst_severity)) row.worst_severity = c.severity;
  });

  violations.forEach((v) => {
    if (!v || !v.user_id) return;
    const row = forUser(v.user_id, v.email, null);
    row.violation_count += 1;
    row.rule_codes.add(v.rule_code);
    if (severityRank(v.severity) > severityRank(row.worst_severity)) row.worst_severity = v.severity;
  });

  const members = [...byUser.values()]
    .map((row) => ({
      user_id: row.user_id,
      email: row.email,
      role: row.role,
      conflict_count: row.conflict_count,
      violation_count: row.violation_count,
      worst_severity: row.worst_severity,
      rule_codes: [...row.rule_codes].sort(),
    }))
    .sort((a, b) => severityRank(b.worst_severity) - severityRank(a.worst_severity)
      || (b.conflict_count + b.violation_count) - (a.conflict_count + a.violation_count)
      || (a.email || '').localeCompare(b.email || ''));

  const bySeverity = { critical: 0, high: 0, medium: 0, low: 0 };
  conflicts.forEach((c) => { if (c && bySeverity[c.severity] !== undefined) bySeverity[c.severity] += 1; });

  return {
    can_manage: overview.can_manage === true,
    duty_count: Array.isArray(overview.duties) ? overview.duties.length : 0,
    rule_count: Array.isArray(overview.rules) ? overview.rules.length : 0,
    conflict_count: conflicts.length,
    violation_count: violations.length,
    conflicts_by_severity: bySeverity,
    members_with_flags: members,
  };
}

module.exports = { SEVERITY_RANK, severityRank, summarizeSodReport };
