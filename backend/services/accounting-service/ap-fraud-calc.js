// Accounts payable fraud signal scorer (pure functions, no database, no AI/LLM calls).
// Deterministic rules only, same approach as ap-checks-calc.js and audit-sampling-calc.js.
//
// Rules (each contributes points 0-100 and a reason when it fires; a bill's score is the highest
// single rule that fires, not a sum, so one strong signal is not diluted by several weak ones):
//   bank_change_before_payment   the vendor's bank details changed shortly before a large bill
//   near_approval_threshold      the bill is just under an approval rule's amount, so it skips review
//   new_vendor_large_first       a vendor's first invoice is unusually large next to other vendors' first invoices
//   split_invoices               several same-vendor bills in a short window, each under the threshold,
//                                 that would have needed approval if they had been one bill
//   sequential_or_round_numbers  same-vendor invoice numbers in a short window that are sequential or
//                                 suspiciously round, as if made up rather than received
// A person reviews every flagged bill and clears or escalates it; this module never blocks a payment.

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;
const DAY_MS = 86400000;

const REASON_TEXT = {
  bank_change_before_payment: (days, amount) => `Vendor's bank details changed ${days} day${days === 1 ? '' : 's'} before this bill of ${round2(amount)}`,
  near_approval_threshold: (threshold, pct) => `Amount is only ${pct}% under the ${round2(threshold)} approval threshold`,
  new_vendor_large_first: (multiple) => `First invoice from a new vendor, ${multiple}x the usual first invoice`,
  split_invoices: (count, threshold) => `${count} bills from this vendor in a short window add up past the ${round2(threshold)} threshold, though each is under it alone`,
  sequential_or_round_numbers: (detail) => `Invoice numbers from this vendor look made up (${detail}) rather than received`,
};

function round2(value) {
  return Math.round((Number(value) + Number.EPSILON) * 100) / 100;
}

function toDay(value) {
  if (!ISO_DATE.test(value || '')) return null;
  const ms = Date.parse(`${value}T00:00:00Z`);
  return Number.isNaN(ms) ? null : ms;
}

function daysBetween(fromIso, toIso) {
  const from = toDay(fromIso);
  const to = toDay(toIso);
  return from === null || to === null ? null : Math.round((to - from) / DAY_MS);
}

// ---------- shared cleanup ----------

// A bill the way this module needs it; anything missing or malformed is dropped rather than guessed at.
function cleanBill(row) {
  const id = row && row.id !== undefined && row.id !== null ? String(row.id) : '';
  const vendorId = row && row.vendorId !== undefined && row.vendorId !== null ? String(row.vendorId) : '';
  const amount = Number(row?.amount);
  const date = toDay(row?.date) === null ? null : row.date;
  if (!id || !vendorId || !Number.isFinite(amount) || amount <= 0 || !date) return null;
  return {
    id,
    vendorId,
    vendorName: row.vendorName || null,
    invoiceNumber: row.invoiceNumber === undefined || row.invoiceNumber === null ? null : String(row.invoiceNumber),
    amount,
    date,
  };
}

// ---------- rule (a): bank change shortly before a large payment ----------

// bankChanges: [{ vendorId, date }] from accounting.sod_activity (duty = 'change_vendor_bank')
function scoreBankChangeProximity(bill, bankChanges, options = {}) {
  const windowDays = options.windowDays ?? 30;
  const largeAmount = options.largeAmount ?? 0;
  if (bill.amount < largeAmount) return null;
  const changesForVendor = bankChanges.filter((change) => change.vendorId === bill.vendorId);
  let closest = null;
  changesForVendor.forEach((change) => {
    const days = daysBetween(change.date, bill.date);
    if (days === null || days < 0 || days > windowDays) return;
    if (closest === null || days < closest) closest = days;
  });
  if (closest === null) return null;
  // The shorter the gap, the higher the risk; at 0 days it is the top of the band, at the window edge the bottom.
  const score = Math.round(70 + (30 * (windowDays - closest)) / Math.max(windowDays, 1));
  return { rule: 'bank_change_before_payment', score: Math.min(score, 100), reason: REASON_TEXT.bank_change_before_payment(closest, bill.amount) };
}

// ---------- rule (b): invoice amount just under an approval threshold ----------

// thresholds: [{ vendorId: string|null, minAmount: number }] from accounting.ap_approval_rules;
// vendorId null means the rule applies to every vendor.
function scoreNearThreshold(bill, thresholds, options = {}) {
  const marginPct = options.marginPct ?? 10;
  const applicable = thresholds.filter((t) => t.vendorId === null || t.vendorId === bill.vendorId);
  let best = null;
  applicable.forEach((t) => {
    if (!(t.minAmount > 0) || bill.amount >= t.minAmount) return;
    const pctBelow = ((t.minAmount - bill.amount) / t.minAmount) * 100;
    if (pctBelow > marginPct) return;
    if (best === null || pctBelow < best.pctBelow) best = { minAmount: t.minAmount, pctBelow };
  });
  if (!best) return null;
  // Closer to the threshold = more suspicious: 0% below scores 85, right at the margin scores 55.
  const score = Math.round(85 - (30 * best.pctBelow) / Math.max(marginPct, 1));
  return {
    rule: 'near_approval_threshold',
    score: Math.max(Math.min(score, 100), 0),
    reason: REASON_TEXT.near_approval_threshold(best.minAmount, round2(best.pctBelow)),
  };
}

// ---------- rule (c): new vendor's first invoice unusually large ----------

// vendorStats: { firstBillDate, billCount } per vendor, so we know this is the vendor's very first bill.
// baselineFirstAmount: the typical first-invoice amount across other vendors, to compare against.
function scoreNewVendorLargeFirst(bill, vendorStats, baselineFirstAmount, options = {}) {
  const multiplier = options.multiplier ?? 3;
  const minBaseline = options.minBaseline ?? 1;
  const stats = vendorStats.get(bill.vendorId);
  if (!stats || stats.billCount !== 1 || stats.firstBillDate !== bill.date) return null;
  const baseline = Math.max(baselineFirstAmount, minBaseline);
  const ratio = bill.amount / baseline;
  if (ratio < multiplier) return null;
  const score = Math.round(Math.min(55 + 10 * (ratio - multiplier), 100));
  return { rule: 'new_vendor_large_first', score, reason: REASON_TEXT.new_vendor_large_first(round2(ratio)) };
}

// ---------- rule (d): split invoices to stay under the threshold ----------

// Same vendor, several bills inside a short window whose amounts are each under the lowest applicable
// threshold but which sum to more than it, as if one purchase was broken up to dodge approval.
function scoreSplitInvoices(bill, allBillsByVendor, thresholds, options = {}) {
  const windowDays = options.windowDays ?? 3;
  const minCount = options.minCount ?? 2;
  const applicable = thresholds.filter((t) => (t.vendorId === null || t.vendorId === bill.vendorId) && t.minAmount > 0);
  if (applicable.length === 0) return null;
  const lowestThreshold = Math.min(...applicable.map((t) => t.minAmount));
  if (bill.amount >= lowestThreshold) return null;

  const group = (allBillsByVendor.get(bill.vendorId) || [])
    .filter((other) => other.amount < lowestThreshold && Math.abs(daysBetween(other.date, bill.date) ?? Infinity) <= windowDays);
  if (group.length < minCount) return null;
  const total = group.reduce((sum, other) => sum + other.amount, 0);
  if (total < lowestThreshold) return null;

  const score = Math.round(Math.min(60 + 5 * group.length, 95));
  return { rule: 'split_invoices', score, reason: REASON_TEXT.split_invoices(group.length, lowestThreshold) };
}

// ---------- rule (e): sequential or round invoice numbers in a short window ----------

const DIGITS_ONLY = /^\d+$/;
const ROUND_NUMBER = /^[1-9]0{2,}$/; // 100, 2000, 50000, ...

function scoreSequentialOrRoundNumbers(bill, allBillsByVendor, options = {}) {
  const windowDays = options.windowDays ?? 14;
  const minCount = options.minCount ?? 3;
  const siblings = (allBillsByVendor.get(bill.vendorId) || [])
    .filter((other) => Math.abs(daysBetween(other.date, bill.date) ?? Infinity) <= windowDays)
    .filter((other) => DIGITS_ONLY.test(other.invoiceNumber || ''));
  if (siblings.length < minCount) return null;
  if (!siblings.some((other) => other.id === bill.id)) return null;

  const numbers = [...new Set(siblings.map((other) => Number(other.invoiceNumber)))].sort((x, y) => x - y);
  let longestRun = 1;
  let run = 1;
  for (let i = 1; i < numbers.length; i += 1) {
    run = numbers[i] === numbers[i - 1] + 1 ? run + 1 : 1;
    if (run > longestRun) longestRun = run;
  }
  const roundCount = siblings.filter((other) => ROUND_NUMBER.test(other.invoiceNumber)).length;

  if (longestRun >= minCount) {
    return { rule: 'sequential_or_round_numbers', score: Math.min(55 + 5 * longestRun, 95), reason: REASON_TEXT.sequential_or_round_numbers(`${longestRun} invoice numbers in a row`) };
  }
  if (roundCount >= minCount) {
    return { rule: 'sequential_or_round_numbers', score: Math.min(50 + 5 * roundCount, 90), reason: REASON_TEXT.sequential_or_round_numbers(`${roundCount} round invoice numbers`) };
  }
  return null;
}

// ---------- put it together ----------

// bills: raw rows (see cleanBill); bankChanges, thresholds as above.
// Returns { checked, skipped, flagged } where flagged is sorted by score, highest risk first.
function scanBills(bills, context = {}) {
  const bankChanges = (context.bankChanges || []).filter((c) => c && c.vendorId && toDay(c.date) !== null);
  const thresholds = (context.thresholds || []).filter((t) => t && Number.isFinite(Number(t.minAmount)));
  const options = context.options || {};

  const skipped = [];
  const cleaned = [];
  (Array.isArray(bills) ? bills : []).forEach((row, index) => {
    const bill = cleanBill(row);
    if (!bill) { skipped.push({ index, id: row?.id ?? null, reason: 'Needs id, vendor, a positive amount and a date' }); return; }
    cleaned.push(bill);
  });

  const byVendor = new Map();
  cleaned.forEach((bill) => {
    const group = byVendor.get(bill.vendorId) || [];
    byVendor.set(bill.vendorId, [...group, bill]);
  });

  const vendorStats = new Map();
  byVendor.forEach((group, vendorId) => {
    const sorted = [...group].sort((a, b) => toDay(a.date) - toDay(b.date));
    vendorStats.set(vendorId, { firstBillDate: sorted[0].date, billCount: sorted.length });
  });

  const firstBillAmounts = [...vendorStats.entries()]
    .map(([vendorId, stats]) => (stats.billCount === 1 ? byVendor.get(vendorId)[0].amount : null))
    .filter((amount) => amount !== null);
  const baselineFirstAmount = firstBillAmounts.length
    ? firstBillAmounts.reduce((sum, amount) => sum + amount, 0) / firstBillAmounts.length
    : 0;

  const flagged = [];
  cleaned.forEach((bill) => {
    const findings = [
      scoreBankChangeProximity(bill, bankChanges, options.bankChange),
      scoreNearThreshold(bill, thresholds, options.nearThreshold),
      scoreNewVendorLargeFirst(bill, vendorStats, baselineFirstAmount, options.newVendor),
      scoreSplitInvoices(bill, byVendor, thresholds, options.splitInvoices),
      scoreSequentialOrRoundNumbers(bill, byVendor, options.sequentialNumbers),
    ].filter(Boolean);
    if (findings.length === 0) return;
    findings.sort((x, y) => y.score - x.score);
    const top = findings[0];
    flagged.push({
      id: bill.id,
      vendorId: bill.vendorId,
      vendorName: bill.vendorName,
      invoiceNumber: bill.invoiceNumber,
      amount: round2(bill.amount),
      date: bill.date,
      score: top.score,
      rules: findings.map((f) => f.rule),
      reasons: findings.map((f) => f.reason),
    });
  });

  flagged.sort((x, y) => y.score - x.score || x.id.localeCompare(y.id));
  return { checked: cleaned.length, skipped, flagged };
}

// ---------- rule (f): vendor address matches an employee's address ----------

// Pure comparison; the route loads vendor and employee addresses (the employee side only through the
// owner/admin-only security-definer RPC) and calls this to decide whether two addresses are the same place.
function normaliseAddress(value) {
  return (value === null || value === undefined ? '' : String(value))
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

function addressesMatch(addressA, addressB) {
  const a = normaliseAddress(addressA);
  const b = normaliseAddress(addressB);
  return a.length >= 6 && a === b;
}

module.exports = {
  REASON_TEXT,
  cleanBill,
  scoreBankChangeProximity,
  scoreNearThreshold,
  scoreNewVendorLargeFirst,
  scoreSplitInvoices,
  scoreSequentialOrRoundNumbers,
  scanBills,
  normaliseAddress,
  addressesMatch,
};
