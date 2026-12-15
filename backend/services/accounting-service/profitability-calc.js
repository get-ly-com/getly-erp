// Profitability analysis: joins revenue (from invoices) with allocated cost (from ABC costing's
// cost objects) by a shared key - a customer name or an item description - and works out the
// margin. Pure functions only; the database layer lives in ./profitability.js.

const CENTS = 100;
const round2 = (value) => Math.round(value * CENTS) / CENTS;

// A stable join key: trimmed and case-folded, so "Acme Ltd" and "acme ltd " match the one row.
const normalizeKey = (value) => String(value || '').trim().toLowerCase();

// revenueRows / overheadRows: [{ key, label, amount }], already summed by caller.
// Produces one row per distinct key present on either side (a full outer join), ranked by profit.
function computeProfitability(revenueRows, overheadRows) {
  const rows = new Map();

  const upsert = (key, label) => {
    if (!rows.has(key)) rows.set(key, { key, label, revenue: 0, cost: 0 });
    const row = rows.get(key);
    if (!row.label && label) row.label = label;
    return row;
  };

  for (const entry of revenueRows || []) {
    const key = normalizeKey(entry.key);
    if (!key) continue;
    const row = upsert(key, entry.label);
    row.revenue = round2(row.revenue + (Number(entry.amount) || 0));
  }

  for (const entry of overheadRows || []) {
    const key = normalizeKey(entry.key);
    if (!key) continue;
    const row = upsert(key, entry.label);
    row.cost = round2(row.cost + (Number(entry.amount) || 0));
  }

  const result = [...rows.values()]
    .map((row) => {
      const profit = round2(row.revenue - row.cost);
      const marginPct = row.revenue > 0 ? round2((profit / row.revenue) * 100) : null;
      return { ...row, label: row.label || row.key, profit, marginPct };
    })
    .sort((a, b) => b.profit - a.profit);

  const totals = result.reduce(
    (sum, row) => ({ revenue: round2(sum.revenue + row.revenue), cost: round2(sum.cost + row.cost) }),
    { revenue: 0, cost: 0 },
  );
  const totalProfit = round2(totals.revenue - totals.cost);
  const totalMarginPct = totals.revenue > 0 ? round2((totalProfit / totals.revenue) * 100) : null;

  return {
    rows: result,
    totals: { ...totals, profit: totalProfit, marginPct: totalMarginPct },
  };
}

module.exports = { computeProfitability, normalizeKey, round2 };
