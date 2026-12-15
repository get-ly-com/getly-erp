// Segment reporting maths (ASC 280 / IFRS 8 style). Pure functions, no database.
// The by-segment revenue/expense/profit/assets numbers and the per-segment 10% significance
// tests (by_revenue / by_profit / by_assets) are computed in SQL by accounting.segment_report();
// this module takes that result and applies the one rule SQL does not: segments that do not
// clear any of the three 10% tests must still be reported, folded into a single
// "All other segments" reconciling line, so the report foots back to the company total.

const MAX_NAME = 80;

const invalid = (message) => Object.assign(new Error(message), { status: 400 });

function validateSegmentName(name) {
  const trimmed = typeof name === 'string' ? name.trim() : '';
  if (!trimmed || trimmed.length > MAX_NAME) throw invalid(`Enter a segment name (up to ${MAX_NAME} characters)`);
  return trimmed;
}

function validateCostCenterIds(ids, UUID) {
  if (ids === undefined || ids === null) return [];
  if (!Array.isArray(ids)) throw invalid('cost_center_ids must be a list');
  const seen = new Set();
  const out = [];
  for (const id of ids) {
    if (!UUID.test(String(id || ''))) throw invalid('Invalid cost centre id');
    if (seen.has(id)) continue;
    seen.add(id);
    out.push(id);
  }
  return out;
}

const num = (value) => {
  const n = Number(value);
  return Number.isFinite(n) ? n : 0;
};

const round2 = (value) => Math.round(value * 100) / 100;

// Folds every segment that is not individually reportable (fails all three 10% tests) into one
// "All other segments" line, per ASC 280 §280-10-50-15 / IFRS 8.16. Reportable segments are kept
// as-is and sorted by revenue descending, largest first.
function aggregateOtherSegments(report) {
  if (!report || typeof report !== 'object') throw invalid('No report to aggregate');
  const all = Array.isArray(report.segments) ? report.segments : [];
  const reportable = all.filter((segment) => segment.reportable);
  const other = all.filter((segment) => !segment.reportable);

  const otherTotals = other.reduce((totals, segment) => ({
    revenue: totals.revenue + num(segment.revenue),
    expenses: totals.expenses + num(segment.expenses),
    profit: totals.profit + num(segment.profit),
    assets: totals.assets + num(segment.assets),
  }), { revenue: 0, expenses: 0, profit: 0, assets: 0 });

  const otherLine = other.length === 0 ? null : {
    name: 'All other segments',
    count: other.length,
    segment_ids: other.map((segment) => segment.id),
    revenue: round2(otherTotals.revenue),
    expenses: round2(otherTotals.expenses),
    profit: round2(otherTotals.profit),
    assets: round2(otherTotals.assets),
  };

  // report.total already sums revenue/expenses across every segment_cost_centers group,
  // including the unallocated (no-segment) one, so reportable + other + unallocated must equal
  // it exactly; this is a regression check on the SQL's own grouping, not a new computation.
  const unallocated = report.unallocated || { revenue: 0, expenses: 0, profit: 0, assets: 0 };
  const reconciledRevenue = round2(reportable.reduce((sum, s) => sum + num(s.revenue), 0) + otherTotals.revenue + num(unallocated.revenue));
  const reconciledProfit = round2(reportable.reduce((sum, s) => sum + num(s.profit), 0) + otherTotals.profit + num(unallocated.profit));
  const total = report.total || {};
  const totalProfit = num(total.revenue) - num(total.expenses);
  const footsToTotal = (total.revenue === undefined)
    ? null
    : Math.abs(reconciledRevenue - num(total.revenue)) < 0.01
      && Math.abs(reconciledProfit - totalProfit) < 0.01;

  return {
    ...report,
    segments: reportable.sort((a, b) => num(b.revenue) - num(a.revenue)),
    other_segments: otherLine,
    foots_to_total: footsToTotal,
  };
}

module.exports = { validateSegmentName, validateCostCenterIds, aggregateOtherSegments };
