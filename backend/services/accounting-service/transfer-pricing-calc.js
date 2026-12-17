// Transfer pricing compliance: pure rule functions, no database and no AI.
//
// Builds on the multi-entity consolidation already live in this service (accounting.legal_entities,
// accounting.intercompany_relationships, accounting.intercompany_entries, accounting.intercompany_invoices,
// consolidation.js). intercompany_relationships already carries a single transfer_price_type and
// transfer_price_markup per entity pair, but that is one point value, not an approved RANGE, has no
// currency, no documentation fields, and nothing ever checks a real invoice against it. This module is
// the arm's-length check on top: a policy per (from_tenant, to_tenant) pair with a method, an approved
// markup RANGE and currency, master/local-file style documentation fields, and a pure function that
// flags an intercompany invoice priced outside its pair's approved range.
//
// Nothing in accounting.intercompany_invoices or the underlying accounting.invoices/bills stores the
// transaction's cost basis (what it cost the selling entity to provide), so the implied markup cannot be
// derived from the ledger alone. A check run therefore takes the invoice's own amount together with a
// cost basis supplied by the person running the check (e.g. from their costing/COGS records) and computes
// the implied markup from the two - the same figure a transfer-pricing file would show by hand.

const METHODS = ['cup', 'cost_plus', 'resale_minus', 'markup_pct'];

const round2 = (value) => Math.round((Number(value) + Number.EPSILON) * 100) / 100;

/**
 * Validate a policy's approved markup range.
 * Both bounds are percentages (e.g. 5 for 5%), min may be negative (a resale-minus discount),
 * max must be greater than min.
 */
const validMarkupRange = (min, max) => {
  if (!Number.isFinite(min) || !Number.isFinite(max)) return false;
  return max > min;
};

/**
 * The implied markup (%) of an invoice amount over its cost basis.
 * costBasis must be a positive number - a markup percentage is meaningless against zero or negative cost.
 * Returns null when costBasis is not usable.
 */
const impliedMarkupPct = (invoiceAmount, costBasis) => {
  const invoice = Number(invoiceAmount);
  const cost = Number(costBasis);
  if (!Number.isFinite(invoice) || !Number.isFinite(cost) || cost <= 0) return null;
  return round2(((invoice - cost) / cost) * 100);
};

/**
 * Check one invoice's implied markup against its pair's approved range.
 * Returns { markupPct, inRange, flagged } - flagged is the negation of inRange, kept as its own
 * field so a caller never has to remember which way the boolean reads.
 */
const checkMarkup = (markupPct, policy) => {
  if (markupPct === null || markupPct === undefined || !Number.isFinite(Number(markupPct))) {
    return { markupPct: null, inRange: false, flagged: true };
  }
  const value = Number(markupPct);
  const inRange = value >= Number(policy.approvedMarkupMin) && value <= Number(policy.approvedMarkupMax);
  return { markupPct: value, inRange, flagged: !inRange };
};

/**
 * Run a batch of intercompany-invoice entries { intercompanyInvoiceId, invoiceAmount, costBasis,
 * fromTenant, toTenant } against a list of active policies { id, fromTenant, toTenant,
 * approvedMarkupMin, approvedMarkupMax }, matching each entry to the policy for its exact
 * (fromTenant, toTenant) pair. Entries with no matching policy are returned separately as
 * "unpoliced" rather than silently skipped, so nothing priced between related entities goes
 * unreviewed just because nobody set up a policy for that pair yet.
 */
const runCheckBatch = (entries = [], policies = []) => {
  const byPair = new Map(policies.map((policy) => [`${policy.fromTenant}:${policy.toTenant}`, policy]));
  const results = [];
  const unpoliced = [];

  entries.forEach((entry) => {
    const policy = byPair.get(`${entry.fromTenant}:${entry.toTenant}`);
    if (!policy) {
      unpoliced.push({ intercompanyInvoiceId: entry.intercompanyInvoiceId, fromTenant: entry.fromTenant, toTenant: entry.toTenant });
      return;
    }
    const markupPct = impliedMarkupPct(entry.invoiceAmount, entry.costBasis);
    const { inRange, flagged } = checkMarkup(markupPct, policy);
    results.push({
      intercompanyInvoiceId: entry.intercompanyInvoiceId,
      policyId: policy.id,
      invoiceAmount: round2(entry.invoiceAmount),
      costBasis: round2(entry.costBasis),
      markupPct,
      inRange,
      flagged,
    });
  });

  return {
    checked: results.length,
    flagged: results.filter((row) => row.flagged).length,
    unpoliced: unpoliced.length,
    results,
    unpolicedEntries: unpoliced,
  };
};

module.exports = { METHODS, validMarkupRange, impliedMarkupPct, checkMarkup, runCheckBatch, round2 };
