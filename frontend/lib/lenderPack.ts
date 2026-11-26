import type { XCell, XSheet } from '@/lib/xlsxWrite';

// Lender pack: shared helpers for the page, the shared link and the Excel workbook.
// The numbers all come from accounting.lender_pack_build (migration 1060), which calls the same
// report functions as the rest of Accounting, so the pack ties to the P&L, balance sheet,
// cash flow and ageing reports.

export type Line = { code: string; name: string; amount: number };
export type Check = { key: string; area: string; title: string; status: 'ok' | 'warn' | 'block'; finding: string; fix: string; link: string; count: number | null; amount: number | null; examples: any[] | null };
export type Checks = { blocks: number; warns: number; book_score: number; checked_at: string; items: Check[] };
export type Ratio = { key: string; label: string; unit: 'x' | '%' | 'days'; value: number | null; formula: string; benchmark: string; status: 'good' | 'watch' | 'weak' | 'na'; reading: string };

// What lenders ask for (from SBA 7(a), SBP SME regulations, Meezan, Bank of Maharashtra, SBI,
// Emirates NBD, Saudi Kafalah banks, KCB and Equity Kenya, British Business Bank). "in" = in this pack.
export const LENDER_ASKS: { item: string; asked: string; inPack: boolean }[] = [
  { item: 'Profit and loss and balance sheet, 2 to 3 years', asked: 'Almost every bank (SBI, Meezan, Saudi Kafalah banks, Emirates NBD, HSBC)', inPack: true },
  { item: 'Recent management accounts (no older than 60 to 180 days)', asked: 'US SBA lenders, UK banks', inPack: true },
  { item: 'Cash flow statement', asked: 'Most banks; basis of debt service coverage', inPack: true },
  { item: 'Bank statements, 6 to 12 months', asked: 'Meezan, Emirates NBD, KCB, Indian banks', inPack: true },
  { item: 'Aged receivables (and stock)', asked: 'Meezan, Indian working-capital (CMA) assessments', inPack: true },
  { item: 'Existing loans and repayments', asked: 'SBA debt schedule, Bank of Maharashtra', inPack: true },
  { item: 'VAT / GST returns and tax filing status', asked: 'Bank of Maharashtra (GST), Saudi banks (ZATCA), SBA (tax returns)', inPack: true },
  { item: 'Debt service coverage and other ratios', asked: 'SBA minimum 1.15x; most banks 1.25 to 1.5x', inPack: true },
  { item: 'Audited accounts (where required)', asked: 'Medium-size firms in Pakistan, India, Saudi Arabia', inPack: false },
  { item: 'Projections for the loan term', asked: 'SBA (3 years), Indian banks (CMA), Meezan', inPack: false },
  { item: 'Credit bureau report (e-CIB, SIMAH, AECB, CRB)', asked: 'The bank pulls it with your consent', inPack: false },
  { item: 'Owner net worth and guarantor statements', asked: 'SBA Form 413, Meezan, Indian banks', inPack: false }
];

export const money = (n: unknown, cur?: string, digits = 0) => {
  const v = Number(n || 0);
  try { return v.toLocaleString(undefined, { style: 'currency', currency: cur || 'USD', maximumFractionDigits: digits, minimumFractionDigits: digits }); }
  catch { return v.toLocaleString(undefined, { maximumFractionDigits: digits }); }
};
export const num = (n: unknown, digits = 0) => Number(n || 0).toLocaleString(undefined, { maximumFractionDigits: digits, minimumFractionDigits: digits });
export const monthLabel = (d: string) => new Date(`${String(d).slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: 'numeric' });
export const dayLabel = (d?: string | null) => (d ? new Date(`${String(d).slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : '—');
export const ratioValue = (r: Ratio) => (r.value == null ? '—' : r.unit === '%' ? `${num(r.value, 1)}%` : r.unit === 'days' ? `${num(r.value)} days` : `${num(r.value, 2)}×`);
export const RATIO_TONE: Record<Ratio['status'], string> = { good: 'Healthy', watch: 'Watch', weak: 'Weak', na: 'Not applicable' };

// Rows of every account seen in any of the periods, so the yearly columns line up
export function mergeLines(periods: Line[][]): { code: string; name: string; values: number[] }[] {
  const map = new Map<string, { code: string; name: string; values: number[] }>();
  periods.forEach((lines, i) => (lines || []).forEach((l) => {
    const row = map.get(l.code) || { code: l.code, name: l.name, values: periods.map(() => 0) };
    row.values[i] = Number(l.amount || 0);
    map.set(l.code, row);
  }));
  return Array.from(map.values()).sort((a, b) => a.code.localeCompare(b.code));
}

const b = (v: string | number | null | undefined, extra: Partial<{ money: boolean; pct: boolean }> = {}): XCell => ({ v, bold: true, ...extra });
const n2 = (v: unknown): XCell => (v === null || v === undefined || v === '' ? null : Number(v));

export function lenderWorkbook(d: any, checks: Checks | null): XSheet[] {
  const cur = d.currency;
  const years: any[] = d.pl_years || [];
  const sheets: XSheet[] = [];

  // Summary
  const summary: XCell[][] = [
    [b(`${d.company} — Lender pack`)],
    [`Period: ${dayLabel(d.from)} to ${dayLabel(d.as_of)} (${d.months} months) · Amounts in ${cur} · Prepared ${dayLabel(d.generated_at)} from the company's books in Get-ly`],
    [],
    [b('Last 12 months'), b(cur)],
    ['Revenue', n2(d.ttm?.revenue)], ['Gross profit', n2(d.ttm?.gross_profit)], ['Net profit', n2(d.ttm?.net_income)],
    ['EBITDA', n2(d.ttm?.ebitda)], ['Interest paid', n2(d.ttm?.interest)], ['Loan principal repaid', n2(d.ttm?.principal_repaid)],
    ['Cash at period end', n2(d.bank?.months?.[d.bank.months.length - 1]?.closing)], ['Borrowing at period end', n2(d.ttm?.debt)],
    [],
    [b('Ratio'), b('Value'), b('Reading'), b('Formula'), b('What lenders look for')],
    ...(d.ratios || []).map((r: Ratio) => [r.label, r.value == null ? '—' : { v: Number(r.value), money: false, pct: r.unit === '%' }, RATIO_TONE[r.status], r.formula, r.benchmark]),
  ];
  if (checks) {
    summary.push([], [b('Data checks'), b('Result'), b('Finding'), b('What to fix')]);
    checks.items.forEach((c) => summary.push([c.title, c.status === 'ok' ? 'OK' : c.status === 'block' ? 'Must fix' : 'Review', c.finding, c.status === 'ok' ? '' : c.fix]));
  }
  sheets.push({ name: 'Summary', rows: summary, widths: [34, 16, 16, 48, 60] });

  // Monthly P&L
  const pm: any[] = d.pl_monthly || [];
  const mRows: XCell[][] = [
    [b('Profit and loss by month'), ...pm.map((m) => b(monthLabel(m.month)))],
    ['Revenue', ...pm.map((m) => n2(m.revenue))],
    ['Cost of sales', ...pm.map((m) => n2(m.cost_of_sales))],
    [b('Gross profit'), ...pm.map((m) => ({ v: Number(m.gross_profit || 0), bold: true }))],
    ['Operating expenses', ...pm.map((m) => n2(m.operating_expenses))],
    [b('Net profit'), ...pm.map((m) => ({ v: Number(m.net_income || 0), bold: true }))],
    [],
    [b('Balance sheet at month end')],
    ['Total assets', ...pm.map((m) => n2(m.total_assets))],
    ['Total liabilities', ...pm.map((m) => n2(m.total_liabilities))],
    ['Equity', ...pm.map((m) => n2(m.total_equity))],
    ['Cash and bank', ...pm.map((m) => n2(m.cash))]
  ];
  sheets.push({ name: 'P&L by month', rows: mRows, widths: [28, ...pm.map(() => 13)], freezeRows: 1 });

  // Yearly P&L
  const rev = mergeLines(years.map((y) => y.pl?.revenue || []));
  const exp = mergeLines(years.map((y) => y.pl?.expenses || []));
  const yRows: XCell[][] = [
    [b('Profit and loss'), b('Code'), ...years.map((y) => b(y.label))],
    [b('Revenue')], ...rev.map((r) => [r.name, r.code, ...r.values]),
    [b('Total revenue'), null, ...years.map((y) => b(Number(y.pl?.total_revenue || 0), { money: true }))],
    [b('Expenses')], ...exp.map((r) => [r.name, r.code, ...r.values]),
    [b('Total expenses'), null, ...years.map((y) => b(Number(y.pl?.total_expenses || 0), { money: true }))],
    ['Gross profit', null, ...years.map((y) => n2(y.pl?.gross_profit))],
    [b('Net profit'), null, ...years.map((y) => b(Number(y.pl?.net_income || 0), { money: true }))]
  ];
  sheets.push({ name: 'P&L by year', rows: yRows, widths: [36, 8, ...years.map(() => 20)], freezeRows: 1 });

  // Balance sheets
  const bss: any[] = d.balance_sheets || [];
  const bRows: XCell[][] = [[b('Balance sheet'), b('Code'), ...bss.map((s) => b(s.label))]];
  ([['Assets', 'assets', 'total_assets'], ['Liabilities', 'liabilities', 'total_liabilities'], ['Equity', 'equity', null]] as const).forEach(([title, key, total]) => {
    bRows.push([b(title)]);
    mergeLines(bss.map((s) => s.bs?.[key] || [])).forEach((r) => bRows.push([r.name, r.code, ...r.values]));
    if (key === 'equity') bRows.push(['Retained earnings and current result', null, ...bss.map((s) => n2(s.bs?.earnings))]);
    bRows.push([b(`Total ${title.toLowerCase()}`), null, ...bss.map((s) => b(Number(total ? s.bs?.[total] : s.bs?.total_equity) || 0, { money: true }))]);
  });
  sheets.push({ name: 'Balance sheet', rows: bRows, widths: [36, 8, ...bss.map(() => 18)], freezeRows: 1 });

  // Cash flow
  const cfs: any[] = d.cash_flows || [];
  const cfLines: any[] = cfs[0]?.cf?.lines || [];
  const cRows: XCell[][] = [[b('Cash flow statement'), ...cfs.map((c) => b(c.label))]];
  ['operating', 'investing', 'financing'].forEach((sec) => {
    cRows.push([b(sec[0].toUpperCase() + sec.slice(1) + ' activities')]);
    cfLines.filter((l) => l.section === sec).forEach((l) => {
      const vals = cfs.map((c) => Number((c.cf?.lines || []).find((x: any) => x.key === l.key)?.amount || 0));
      if (vals.some((v) => v !== 0)) cRows.push([l.label, ...vals]);
    });
    cRows.push([b(`Net cash from ${sec} activities`), ...cfs.map((c) => b(Number(c.cf?.[sec] || 0), { money: true }))]);
  });
  cRows.push([b('Net change in cash'), ...cfs.map((c) => b(Number(c.cf?.net_change || 0), { money: true }))],
    ['Opening cash', ...cfs.map((c) => n2(c.cf?.opening_cash))], [b('Closing cash'), ...cfs.map((c) => b(Number(c.cf?.closing_cash || 0), { money: true }))]);
  sheets.push({ name: 'Cash flow', rows: cRows, widths: [46, ...cfs.map(() => 20)], freezeRows: 1 });

  // Ageing
  const aged = (title: string, a: any): XSheet => ({
    name: title,
    rows: [
      [b(`${title} at ${dayLabel(a?.as_of)}`), b('Not due'), b('1-30 days'), b('31-60 days'), b('61-90 days'), b('Over 90 days'), b('Total')],
      ...(a?.rows || []).map((r: any) => [r.name, n2(r.not_due), n2(r.days_1_30), n2(r.days_31_60), n2(r.days_61_90), n2(r.days_over_90), n2(r.total)]),
      [b('Total'), ...['not_due', 'days_1_30', 'days_31_60', 'days_61_90', 'days_over_90', 'total'].map((k) => b(Number(a?.totals?.[k] || 0), { money: true }))]
    ],
    widths: [34, 14, 14, 14, 14, 14, 16], freezeRows: 1
  });
  sheets.push(aged('Aged receivables', d.receivables), aged('Aged payables', d.payables));

  // Concentration
  const conc: XCell[][] = [];
  ([['Top customers, last 12 months', d.customers], ['Top suppliers, last 12 months', d.suppliers]] as const).forEach(([t, c]) => {
    conc.push([b(t), b(cur), b('Share %')], ...(c?.rows || []).map((r: any) => [r.name, n2(r.amount), { v: Number(r.pct || 0), money: false, pct: true }]),
      ['Total', n2(c?.total), null], ['Largest one', null, c?.top1_pct == null ? null : { v: Number(c.top1_pct), money: false, pct: true }],
      ['Largest five', null, c?.top5_pct == null ? null : { v: Number(c.top5_pct), money: false, pct: true }], []);
  });
  sheets.push({ name: 'Concentration', rows: conc, widths: [40, 18, 12] });

  // Bank
  const bk = d.bank || {};
  sheets.push({ name: 'Bank', rows: [
    [b('Bank and cash accounts'), b('Balance'), b('Bank feed'), b('Statement lines (12m)'), b('Last reconciled')],
    ...(bk.accounts || []).map((a: any) => [`${a.code} ${a.name}`, n2(a.balance), a.feed || '', { v: Number(a.statement_lines || 0), money: false }, a.last_reconciled ? dayLabel(a.last_reconciled) : 'Never']),
    [],
    [b('Monthly activity'), b('Money in'), b('Money out'), b('Month-end balance'), b('Lines'), b('Unmatched'), b('Source')],
    ...(bk.months || []).map((m: any) => [monthLabel(m.month), n2(m.inflow), n2(m.outflow), n2(m.closing), { v: Number(m.lines || 0), money: false }, { v: Number(m.unmatched || 0), money: false }, m.source === 'bank' ? 'Bank statement' : 'Ledger']),
    [b('12 months'), b(Number(bk.inflow_12m || 0), { money: true }), b(Number(bk.outflow_12m || 0), { money: true })],
    ['Average month-end balance', null, null, n2(bk.average_balance)], ['Lowest month-end balance', null, null, n2(bk.lowest_balance)]
  ], widths: [30, 16, 16, 18, 10, 12, 16] });

  // Debt, tax, people
  const t = d.tax || {};
  const p = d.payroll || {};
  sheets.push({ name: 'Debt tax people', rows: [
    [b('Borrowing'), b('Balance'), b('Repaid, 12 months'), b('Borrowed, 12 months')],
    ...(d.debt?.accounts || []).map((a: any) => [`${a.code} ${a.name}`, n2(a.balance), n2(a.repaid_12m), n2(a.borrowed_12m)]),
    [b('Total'), b(Number(d.debt?.total || 0), { money: true }), b(Number(d.debt?.repaid_12m || 0), { money: true }), b(Number(d.debt?.borrowed_12m || 0), { money: true })],
    ['Interest paid, 12 months', n2(d.debt?.interest_12m)],
    [],
    [b('Tax returns'), b('From'), b('To'), b('Status'), b('Filed on'), b('Reference')],
    ...(t.returns || []).map((r: any) => [r.layout || 'VAT', dayLabel(r.from), dayLabel(r.to), r.status, r.filed_on ? dayLabel(r.filed_on) : '', r.reference || '']),
    ['Tax owed at period end', n2(t.tax_owed)],
    [b('E-invoicing')], ...(t.einvoicing?.schemes || []).map((s: any) => [s.scheme, s.environment, s.status]),
    ...Object.entries(t.einvoicing?.documents_12m || {}).map(([k, v]) => [`Documents ${k}, 12 months`, { v: Number(v), money: false }]),
    [],
    [b('People')], ['Headcount at period end', { v: Number(p.headcount || 0), money: false }], ['Headcount a year earlier', { v: Number(p.headcount_year_ago || 0), money: false }],
    ['Pay runs, 12 months', { v: Number(p.pay_runs_12m || 0), money: false }], ['Gross pay, 12 months', n2(p.gross_12m)], ['Employer costs, 12 months', n2(p.employer_costs_12m)]
  ], widths: [34, 18, 18, 18, 14, 18] });

  return sheets;
}
