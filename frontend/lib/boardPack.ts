// Board pack: shared types and the rule-based commentary used when Claude is not connected.

export type Commentary = {
  headline: string; summary: string; pl: string; balance_sheet: string; cash: string;
  variances: { item: string; comment: string }[]; risks: string[]; actions: string[];
};

const fmt = (n: unknown, cur?: string) => {
  const v = Number(n || 0);
  try { return v.toLocaleString('en', { style: 'currency', currency: cur || 'USD', maximumFractionDigits: 0 }); }
  catch { return Math.round(v).toLocaleString('en'); }
};
const pct = (n: unknown) => (n == null ? 'n/a' : `${Number(n).toFixed(1)}%`);

export function ruleCommentary(d: any): Commentary {
  const k = d.kpis || {};
  const cur = d.currency;
  const growth = k.revenue_growth_pct;
  const rows: { item: string; v: number; b: number; a: number; dept?: boolean }[] = [
    ...((d.budget?.accounts || []).map((x: any) => ({ item: `${x.code} ${x.name}`, v: Number(x.variance_month), b: Number(x.budget_month), a: Number(x.actual_month) }))),
    ...((d.budget?.departments || []).map((x: any) => ({ item: `${x.name} (department)`, v: Number(x.variance_month), b: Number(x.budget_month), a: Number(x.actual_month), dept: true })))
  ].filter((r) => r.v !== 0).sort((a, b) => Math.abs(b.v) - Math.abs(a.v)).slice(0, 6);
  const low = k.forecast_low;
  const risks: string[] = [];
  if (low && Number(low.closing) < 0) risks.push(`The 13-week forecast goes negative, lowest ${fmt(low.closing, cur)} in the week of ${low.start}.`);
  if (k.dso_days != null && k.dso_days > 45) risks.push(`Customers take about ${k.dso_days} days to pay; ${fmt(k.receivables, cur)} is outstanding.`);
  if (Number(k.net_income) < 0) risks.push('The month made a loss.');
  if (k.budget_variance_ytd != null && Number(k.budget_variance_ytd) < 0) risks.push(`Year to date the result is ${fmt(-k.budget_variance_ytd, cur)} behind budget.`);
  const actions: string[] = [];
  if (low && Number(low.closing) < 0) actions.push('Open the cash cockpit and plan collections, bill timing or a credit line before the low point.');
  if (k.dso_days != null && k.dso_days > 45) actions.push('Chase the largest overdue invoices this week.');
  if (rows.some((r) => r.v < 0)) actions.push(`Ask the owner of ${rows.find((r) => r.v < 0)!.item} to explain the overspend or shortfall.`);
  if (!d.budget) actions.push('Set a budget for this year so the pack can show budget vs actual.');
  return {
    headline: `${d.company || 'The company'} made ${fmt(k.net_income, cur)} on revenue of ${fmt(k.revenue, cur)} this month.`,
    summary: `Revenue was ${fmt(k.revenue, cur)}${growth != null ? `, ${growth >= 0 ? 'up' : 'down'} ${Math.abs(growth).toFixed(1)}% on last month` : ''}. ` +
      `Gross margin was ${pct(k.gross_margin_pct)} and net margin ${pct(k.net_margin_pct)}. ` +
      `Cash closed at ${fmt(k.cash, cur)}. Year-to-date profit is ${fmt(k.net_income_ytd, cur)}.`,
    pl: `Gross profit ${fmt(k.gross_profit, cur)}, net result ${fmt(k.net_income, cur)}` +
      (k.budget_variance_month != null ? `, ${fmt(Math.abs(k.budget_variance_month), cur)} ${k.budget_variance_month >= 0 ? 'better' : 'worse'} than budget for the month.` : '.'),
    balance_sheet: `Total assets ${fmt(d.balance_sheet?.total_assets, cur)}, liabilities ${fmt(d.balance_sheet?.total_liabilities, cur)}. Receivables ${fmt(k.receivables, cur)}, payables ${fmt(k.payables, cur)}.`,
    cash: `Operating cash flow was ${fmt(k.operating_cash_flow, cur)}; cash moved from ${fmt(d.cash_flow?.opening_cash, cur)} to ${fmt(d.cash_flow?.closing_cash, cur)}.` +
      (low ? ` Over the next 13 weeks the lowest forecast balance is ${fmt(low.closing, cur)} (week of ${low.start}).` : ''),
    variances: rows.map((r) => ({
      item: r.item,
      comment: `Actual ${fmt(r.a, cur)} vs budget ${fmt(r.b, cur)}: ${fmt(Math.abs(r.v), cur)} ${r.v >= 0 ? 'favourable' : 'adverse'}.`
    })),
    risks, actions
  };
}
