// Pure validation for data-sync quality rules (gap register category 52, "Data quality checks").
// Rule storage and the actual per-record checking both live in Postgres (migration
// 6405_sync_data_quality_checks.sql: planning.sync_quality_rules / sync_quality_issues /
// sync_quality_rule_save / sync_quality_summary); this module only validates what a caller is about
// to send to planning.sync_quality_rule_save, the same role sox-control-calc.js's validateControl
// plays for POST /sox-controls.

const RULE_TYPES = ['required', 'format', 'max_length'];

// 'required' needs no rule_value (the field is simply present/non-blank). 'format' needs a non-empty
// regex-looking string. 'max_length' needs a positive integer string.
function validateRule({ field, rule_type: ruleType, rule_value: ruleValue } = {}) {
  const errors = [];
  if (!String(field || '').trim()) errors.push('field is required');
  if (!RULE_TYPES.includes(ruleType)) {
    errors.push(`rule_type must be one of: ${RULE_TYPES.join(', ')}`);
    return errors;
  }
  if (ruleType === 'format' && !String(ruleValue || '').trim()) {
    errors.push('rule_value (a regular expression) is required for a format rule');
  }
  if (ruleType === 'max_length') {
    const n = Number(ruleValue);
    if (!Number.isInteger(n) || n <= 0) errors.push('rule_value must be a positive whole number for a max_length rule');
  }
  return errors;
}

// Ranks the summary's counts_by_rule_type into a sorted array for display, worst (most issues) first.
// Pure presentation helper; the counting itself happens in planning.sync_quality_summary.
function rankRuleTypeCounts(countsByRuleType = {}) {
  return Object.entries(countsByRuleType)
    .map(([ruleType, count]) => ({ rule_type: ruleType, count }))
    .sort((a, b) => b.count - a.count);
}

module.exports = { RULE_TYPES, validateRule, rankRuleTypeCounts };
