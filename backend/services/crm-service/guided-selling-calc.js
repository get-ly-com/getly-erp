// Deterministic logic for walking a guided-selling flow to a recommendation. No AI/ML: this is
// a rule-based decision tree the tenant defines through crm.guide_questions/crm.guide_rules
// (already live) plus the existing crm.product_rules (requires/excludes/min_qty/max_qty/
// bundle_with, also already live), combined here so a recommendation is never an invalid
// combination.
//
// Division of labour: the database's crm.guide_recommend(p_tenant, p_answers) already scores
// items by summed rule points from the answers given so far -- that part is not duplicated here.
// What is missing, and what this file adds:
//   1. nextQuestion -- given the tenant's question list and the answers collected so far, which
//      question (if any) the flow should ask next, so a caller can walk the flow one step at a
//      time instead of answering everything blind.
//   2. buildRecommendation -- given guide_recommend's scored items and the tenant's
//      product_rules, a final validated set of quote line items: never two items that exclude
//      each other, never an item without something it requires, quantities widened/capped to
//      min_qty/max_qty, and bundle_with partners appended as low-priority extras (never
//      mandatory, matching quote_rules_eval's own "suggestion" treatment of bundle_with).

// Picks the first question (in the order the database already returns them: position, then
// created_at) whose id has no answer yet. Returns null once every question has one.
const nextQuestion = (questions, answers) => {
  const given = answers || {};
  for (const question of questions || []) {
    if (given[question.id] === undefined) return question;
  }
  return null;
};

const byKind = (rules, kind) => rules.filter((r) => r.kind === kind);

// One tenant's product_rules rows, indexed for O(1) lookup by the item they are attached to.
const indexRules = (productRules) => {
  const byItem = new Map();
  for (const rule of productRules || []) {
    if (!byItem.has(rule.item_id)) byItem.set(rule.item_id, []);
    byItem.get(rule.item_id).push(rule);
  }
  return byItem;
};

// True when `a` and `b` exclude each other, checked from either side since an `excludes` rule
// is only stored on one of the two items.
const areExcluded = (rulesByItem, a, b) => {
  const fromA = (rulesByItem.get(a) || []).some((r) => r.kind === 'excludes' && r.other_item_id === b);
  const fromB = (rulesByItem.get(b) || []).some((r) => r.kind === 'excludes' && r.other_item_id === a);
  return fromA || fromB;
};

const conflictsWithChosen = (rulesByItem, chosen, itemId) => [...chosen].some((picked) => areExcluded(rulesByItem, picked, itemId));

// Quantity implied by this item's own min_qty/max_qty rules: at least min_qty (default 1),
// capped at max_qty when one is set and is not smaller than the minimum itself.
const impliedQty = (rules) => {
  const min = byKind(rules, 'min_qty')[0];
  const max = byKind(rules, 'max_qty')[0];
  let qty = min ? Number(min.qty) : 1;
  if (max && Number(max.qty) >= 1) qty = Math.min(qty, Math.max(Number(max.qty), 1));
  return qty || 1;
};

const catalogLookup = (items) => new Map((items || []).map((i) => [i.item_id ?? i.id, i]));

// scoredItems: crm.guide_recommend's `items` array, already sorted best-first.
// productRules: every crm.product_rules row for the tenant (kind, item_id, other_item_id, qty, message).
// catalogItems: id/name/price lookup for a `requires` partner that was not itself scored (e.g. guide_get's `items`).
const buildRecommendation = (scoredItems, productRules, catalogItems = []) => {
  const rulesByItem = indexRules(productRules || []);
  const catalog = catalogLookup(catalogItems);
  const byId = new Map((scoredItems || []).map((i) => [i.item_id, i]));
  const chosen = new Set();
  const lines = [];
  const rejected = [];

  const addLine = (itemId, source) => {
    const scored = byId.get(itemId);
    const fromCatalog = catalog.get(itemId);
    const base = scored || (fromCatalog ? { item_id: itemId, name: fromCatalog.name, price: fromCatalog.price, score: 0, why: [] } : null);
    if (!base) return false; // required/bundled item isn't in this tenant's catalog -- nothing to add
    chosen.add(itemId);
    lines.push({ ...base, qty: impliedQty(rulesByItem.get(itemId) || []), source });
    return true;
  };

  // Resolves every `requires` chain for a candidate before it is accepted, so a requirement is
  // never half-satisfied and never silently violates an exclusion of its own.
  const canSatisfyRequires = (itemId, seen = new Set()) => {
    if (seen.has(itemId)) return true; // cycle guard
    seen.add(itemId);
    const requires = byKind(rulesByItem.get(itemId) || [], 'requires');
    for (const rule of requires) {
      const other = rule.other_item_id;
      if (chosen.has(other)) continue;
      if (conflictsWithChosen(rulesByItem, chosen, other)) return false;
      if (!canSatisfyRequires(other, seen)) return false;
    }
    return true;
  };

  const satisfyRequires = (itemId, seen = new Set()) => {
    if (seen.has(itemId)) return;
    seen.add(itemId);
    for (const rule of byKind(rulesByItem.get(itemId) || [], 'requires')) {
      if (!chosen.has(rule.other_item_id)) {
        addLine(rule.other_item_id, 'requires');
        satisfyRequires(rule.other_item_id, seen);
      }
    }
  };

  for (const candidate of scoredItems || []) {
    const itemId = candidate.item_id;
    if (chosen.has(itemId)) continue;
    if (conflictsWithChosen(rulesByItem, chosen, itemId)) {
      rejected.push({ item_id: itemId, name: candidate.name, reason: 'Excluded by an already-chosen item' });
      continue;
    }
    if (!canSatisfyRequires(itemId)) {
      rejected.push({ item_id: itemId, name: candidate.name, reason: 'Needs an item that conflicts with an already-chosen item' });
      continue;
    }
    satisfyRequires(itemId);
    addLine(itemId, 'recommended');
  }

  // bundle_with: a soft, non-mandatory extra for anything already chosen, same treatment as
  // quote_rules_eval's own suggestions -- never added over an exclusion, never required.
  const bundleSuggestions = [];
  for (const itemId of [...chosen]) {
    for (const rule of byKind(rulesByItem.get(itemId) || [], 'bundle_with')) {
      const other = rule.other_item_id;
      if (chosen.has(other) || conflictsWithChosen(rulesByItem, chosen, other)) continue;
      if (bundleSuggestions.some((s) => s.item_id === other)) continue;
      const fromCatalog = catalog.get(other) || byId.get(other);
      bundleSuggestions.push({
        item_id: other,
        name: fromCatalog?.name ?? null,
        price: fromCatalog?.price ?? null,
        reason: rule.message || 'Often sold with your recommended items'
      });
    }
  }

  return { lines, rejected, bundle_suggestions: bundleSuggestions };
};

module.exports = { nextQuestion, buildRecommendation };
