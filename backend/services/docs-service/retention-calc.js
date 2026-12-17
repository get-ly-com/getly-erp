// Document retention: pure helpers, no I/O. Same input, same output.
//
// The database (docs.retention_due / docs.retention_apply, migration 6378) is the source of
// truth for which documents are actually past their keep period and whether one is on legal
// hold -- this file only validates what a person types before it reaches an RPC, and buckets
// an already-fetched "due" list into eligible-for-review vs held, so a screen can show "N ready
// to confirm, M on hold" without a second query. It never deletes anything itself.

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

const trimmed = (value, max) => {
  if (value === null || value === undefined) return '';
  return String(value).trim().slice(0, max);
};

// A rule needs a name and a keep period of 1-100 years, and must cover something: a tag,
// a workspace, or both. (Database also enforces this; this lets a form fail fast.)
const validateRetentionRule = (input = {}) => {
  const name = trimmed(input.name, 80);
  if (!name) throw badRequest('Give the rule a name');

  const matchTag = trimmed(input.match_tag, 60) || null;
  const workspaceId = input.workspace_id || null;
  if (!matchTag && !workspaceId) throw badRequest('Pick a tag or a workspace for the rule to cover');

  const keepYears = Number(input.keep_years);
  if (!Number.isInteger(keepYears) || keepYears < 1 || keepYears > 100) {
    throw badRequest('Keep for must be a whole number of years between 1 and 100');
  }

  const active = input.active === undefined ? true : Boolean(input.active);
  return { name, match_tag: matchTag, workspace_id: workspaceId, keep_years: keepYears, active };
};

// A legal hold needs a reason -- "because we said so" is not acceptable for something that
// blocks a retention rule from ever touching the document.
const validateHoldReason = (value) => {
  const reason = trimmed(value, 300);
  if (!reason) throw badRequest('Say why this document is on hold');
  return reason;
};

// Split a docs.retention_due() result into documents that are genuinely eligible for a
// person to review and confirm for deletion, and ones a hold/checkout/approval is blocking.
// Never auto-deletes: this is a read-only summary for the screen that shows retention_due.
const summarizeDue = (dueList) => {
  const list = Array.isArray(dueList) ? dueList : [];
  const held = list.filter((item) => item && item.held);
  const eligible = list.filter((item) => item && !item.held);
  return {
    total: list.length,
    eligible_count: eligible.length,
    held_count: held.length,
    eligible,
    held
  };
};

module.exports = { validateRetentionRule, validateHoldReason, summarizeDue };
